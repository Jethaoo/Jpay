import { json, readJson, RequestError, supabaseHeaders, UUID } from './protocol.mjs'
import { groupBalance, routeRecords } from './records.mjs'
import { saveExpense, settle } from './expense-mutations.mjs'
import { drainFiles, routeFiles, signFile } from './files.mjs'

async function authenticate(request, env) {
  const token = /^Bearer ([^\s]+)$/i.exec(request.headers.get('Authorization') ?? '')?.[1]
  if (!token) throw new RequestError(401, 'Authentication required')
  const response = await fetch(new URL('/auth/v1/user', env.SUPABASE_URL), {
    headers: supabaseHeaders(env, token),
    redirect: 'manual',
  })
  if (response.status === 401 || response.status === 403) throw new RequestError(401, 'Invalid session')
  if (!response.ok) throw new RequestError(502, 'Authentication unavailable')
  const { id, is_anonymous } = await response.json()
  if (!UUID.test(id) || is_anonymous) throw new RequestError(401, 'Invalid session')
  return { id, token }
}

export default {
  async fetch(request, env, ctx) {
    try {
      const [root, resource, id, action, childId, ...rest] = new URL(request.url).pathname.slice(1).split('/')
      const named = (resource === 'profile' && id === 'picture') || (resource === 'proofs' && id === 'cleanup')
      if (root !== 'v1' || !resource || (id !== undefined && !UUID.test(id) && !named) ||
          (childId !== undefined && !UUID.test(childId)) || rest.length) {
        throw new RequestError(404, 'Route not found')
      }
      const user = await authenticate(request, env)
      if (request.method === 'GET' && resource === 'profile' && id === undefined) {
        ctx?.waitUntil(drainFiles(env, user).catch(() => {}))
      }
      const file = await routeFiles(request, env, user, resource, id, action, childId)
      if (file) return file
      if (childId === undefined) {
        const record = await routeRecords(request, env, user, resource, id, action)
        if (record) return record
      }
      if (request.method === 'GET' && resource === 'groups' && id && action === undefined) {
        const group = await env.DB.prepare(`SELECT g.id,g.name,${groupBalance} AS outstanding_cents FROM groups g
          WHERE g.id=? AND g.owner_id=?`).bind(id,user.id).first()
        if (!group) throw new RequestError(404, 'Group not found')
        return json(group)
      }
      if (request.method === 'GET' && resource === 'attachments' && action === 'link' && childId === undefined) {
        const row = await env.DB.prepare(`SELECT a.storage_path FROM expense_attachments a
          JOIN expenses e ON e.id=a.expense_id JOIN groups g ON g.id=e.group_id
          WHERE a.id=? AND g.owner_id=?`).bind(id,user.id).first()
        if (!row) throw new RequestError(404, 'Receipt not found')
        return signFile(env,user,'expense-proofs',row.storage_path,900)
      }
      if (request.method === 'POST' && action === 'settle' && childId === undefined) {
        if (resource === 'shares') return await settle(env.DB,user.id,id,null)
        if (resource === 'groups') {
          const body = await readJson(request)
          if (typeof body.friendName !== 'string') throw new RequestError(400, 'Friend name required')
          return await settle(env.DB,user.id,id,body.friendName)
        }
      }
      const updating = request.method === 'PUT' && resource === 'expenses' && id && action === undefined
      const creating = request.method === 'POST' && resource === 'groups' && action === 'expenses' && UUID.test(childId)
      if (updating || creating) {
        return await saveExpense(env.DB,user.id,creating ? id : null,creating ? childId : id,await readJson(request),updating)
      }
      throw new RequestError(404, 'Route not found')
    } catch (error) {
      if (error instanceof RequestError) return json({ error: error.message }, error.status)
      if (error instanceof RangeError || error instanceof SyntaxError) return json({ error: 'Invalid input' }, 400)
      if (/constraint failed/i.test(String(error))) return json({ error: 'Record conflicts with existing data' }, 409)
      return json({ error: 'Staging service unavailable' }, 502)
    }
  },
}
