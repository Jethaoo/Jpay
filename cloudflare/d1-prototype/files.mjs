import { json, readJson, RequestError, supabaseHeaders, UUID } from './protocol.mjs'

const PROOFS = 'expense-proofs'
const AVATARS = 'profile-pictures'
const imageTypes = new Map([['image/jpeg','jpg'], ['image/png','png'], ['image/webp','webp']])
const maxBytes = 10 * 1024 * 1024
const after = ms => new Date(Date.now()+ms).toISOString()
const STORAGE_REST = '/storage/v1/'

function objectUrl(env, operation, bucket, path = '') {
  const encoded = path.split('/').map(encodeURIComponent).join('/')
  return new URL(`${STORAGE_REST}${operation}/${bucket}${path ? '/' + encoded : ''}`, env.SUPABASE_URL)
}

export async function signFile(env, user, bucket, path, expiresIn) {
  const parts = path?.split('/') ?? []
  if (parts[0] !== user.id || parts.some(part => !part || part === '.' || part === '..')) {
    throw new RequestError(404, 'File not found')
  }
  const response = await fetch(objectUrl(env, 'object/sign', bucket, path), {
    method: 'POST',
    headers: supabaseHeaders(env, user.token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify({ expiresIn }),
    redirect: 'manual',
  })
  if (!response.ok) throw new RequestError(502, 'File unavailable')
  const { signedURL } = await response.json()
  if (typeof signedURL !== 'string' || !signedURL.startsWith(`/object/sign/${bucket}/`)) {
    throw new RequestError(502, 'File unavailable')
  }
  return json({ url: new URL(STORAGE_REST + signedURL.slice(1), env.SUPABASE_URL).href })
}

async function upload(request, env, user, bucket, path) {
  const length = Number(request.headers.get('Content-Length'))
  if (!Number.isSafeInteger(length) || length < 1 || length > maxBytes) {
    throw new RequestError(413, 'File must be between 1 byte and 10 MiB')
  }
  if (!request.body) throw new RequestError(400, 'Missing file')
  // Register the unlinked object before writing Storage, including when the response is lost.
  const reservation = await env.DB.prepare(`INSERT INTO storage_cleanup(bucket,path,owner_id,eligible_at)
    VALUES (?,?,?,?) ON CONFLICT DO NOTHING`).bind(bucket,path,user.id,after(24*3_600_000)).run()
  if (!reservation.meta.changes) throw new RequestError(409, 'File upload is already registered')
  const bytes = await request.arrayBuffer()
  if (bytes.byteLength !== length) throw new RequestError(400, 'File size changed')
  const response = await fetch(objectUrl(env, 'object', bucket, path), {
    method: 'POST',
    headers: supabaseHeaders(env, user.token, { 'Content-Type': request.headers.get('Content-Type'),
      'x-upsert': 'false', 'Cache-Control': '3600' }),
    body: bytes,
    redirect: 'manual',
  })
  if (!response.ok) throw new RequestError(502, 'File upload failed')
  return json({ path }, 201)
}

export async function routeFiles(request, env, user, resource, id, action, childId) {
  const method = request.method
  if (method === 'POST' && resource === 'proofs' && action === 'upload' && UUID.test(childId)) {
    const mime = request.headers.get('Content-Type')
    const extension = imageTypes.get(mime)
    if (!extension) throw new RequestError(415, 'Unsupported proof image')
    const existing = await env.DB.prepare(`SELECT g.owner_id FROM expenses e JOIN groups g ON g.id=e.group_id
      WHERE e.id=?`).bind(id).first()
    if (existing && existing.owner_id !== user.id) throw new RequestError(404, 'Expense not found')
    return upload(request, env, user, PROOFS, `${user.id}/${id}/${childId}.${crypto.randomUUID()}.${extension}`)
  }
  if (method === 'POST' && resource === 'avatars' && action === 'upload' && id !== undefined && childId === undefined) {
    if (request.headers.get('Content-Type') !== 'image/jpeg') throw new RequestError(415, 'Unsupported profile image')
    return upload(request, env, user, AVATARS, `${user.id}/avatars/${id}.jpg`)
  }
  if (method === 'GET' && resource === 'profile' && id === 'picture' && action === undefined) {
    const profile = await env.DB.prepare('SELECT photo_path FROM profiles WHERE id=?').bind(user.id).first()
    return profile?.photo_path ? signFile(env,user,AVATARS,profile.photo_path,3600) : json({ url: null })
  }
  if (method === 'POST' && resource === 'proofs' && id === 'cleanup' && action === undefined) {
    const paths = (await readJson(request)).paths
    if (!Array.isArray(paths) || paths.length > 5 || paths.some(path => typeof path !== 'string')) {
      throw new RequestError(400, 'Invalid file cleanup request')
    }
    const statements = paths.filter(path => path.startsWith(`${user.id}/`)).map(path =>
      env.DB.prepare(`UPDATE storage_cleanup SET eligible_at=MIN(eligible_at,?)
        WHERE bucket='expense-proofs' AND path=? AND owner_id=?
        AND NOT EXISTS(SELECT 1 FROM expense_attachments WHERE storage_path=?)`)
        .bind(after(48*3_600_000),path,user.id,path))
    if (statements.length) await env.DB.batch(statements)
    return json({ queued: true })
  }
  return null
}

export async function drainFiles(env, user) {
  // Enable only after the rollback window. The owner session still scopes Storage deletes.
  if (env.STORAGE_CLEANUP_ENABLED !== 'true') return
  const cutoff = after(0)
  const lease = after(120_000)
  const candidates = await env.DB.prepare(`UPDATE storage_cleanup SET lease_until=? WHERE (bucket,path) IN (
    SELECT bucket,path FROM storage_cleanup q WHERE owner_id=? AND eligible_at<=?
    AND (lease_until IS NULL OR lease_until<=?)
    AND NOT EXISTS(SELECT 1 FROM expense_attachments WHERE q.bucket='expense-proofs' AND storage_path=q.path)
    AND NOT EXISTS(SELECT 1 FROM profiles WHERE q.bucket='profile-pictures' AND photo_path=q.path)
    ORDER BY eligible_at LIMIT 5
  ) RETURNING bucket,path`).bind(lease,user.id,cutoff,cutoff).all()
  for (const { bucket, path } of candidates.results) {
    const response = await fetch(objectUrl(env,'object',bucket), {
      method: 'DELETE', redirect: 'manual',
      headers: supabaseHeaders(env,user.token,{ 'Content-Type': 'application/json' }),
      body: JSON.stringify({ prefixes: [path] }),
    })
    if (response.ok || response.status === 404) {
      await env.DB.prepare('DELETE FROM storage_cleanup WHERE bucket=? AND path=? AND lease_until=?')
        .bind(bucket,path,lease).run()
    }
  }
}
