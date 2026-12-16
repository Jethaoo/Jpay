import { chargeCents, decimalUnits, MAX_CENTS } from './money.mjs'

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/
const OTHER = '10000000-0000-4000-8000-000000000009'
const json = (body, status = 200) => Response.json(body, { status, headers: { 'Cache-Control': 'no-store' } })

class RequestError extends Error {
  constructor(status, message) {
    super(message)
    this.status = status
  }
}

function supabaseHeaders(env, token, extra = {}) {
  return { apikey: env.SUPABASE_PUBLISHABLE_KEY, Authorization: `Bearer ${token}`, ...extra }
}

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

async function getGroup(db, owner, groupId) {
  const group = await db.prepare(`
    SELECT g.id, g.name, COALESCE(SUM(CASE WHEN s.paid = 0
      THEN s.base_cents + s.tax_cents + s.service_cents END), 0) AS outstanding_cents
    FROM groups g LEFT JOIN expenses e ON e.group_id = g.id
    LEFT JOIN expense_shares s ON s.expense_id = e.id
    WHERE g.id = ? AND g.owner_id = ? GROUP BY g.id
  `).bind(groupId, owner).first()
  if (!group) throw new RequestError(404, 'Group not found')
  return json(group)
}

function expenseDraft(body, updating) {
  if (!body || typeof body !== 'object' || typeof body.title !== 'string' ||
      !body.title.trim() || [...body.title.trim()].length > 160 ||
      !Array.isArray(body.shares) || body.shares.length < 1 || body.shares.length > 100 ||
      (updating && (!Number.isSafeInteger(body.revision) || body.revision < 1))) {
    throw new RequestError(400, 'Invalid expense draft')
  }
  const taxRate = body.taxPercent ?? '0'
  const serviceRate = body.servicePercent ?? '0'
  if (![taxRate, serviceRate].every(rate => typeof rate === 'string' && /^\d+(?:\.\d{1,4})?$/.test(rate))) {
    throw new RequestError(400, 'Charge rates permit up to four decimal places')
  }
  const tax = decimalUnits(taxRate, 4, 99_999_999)
  const service = decimalUnits(serviceRate, 4, 99_999_999)
  const ids = new Set()
  const shares = body.shares.map(share => {
    if (!share || !UUID.test(share.id) || !UUID.test(share.friendId) || ids.has(share.id) ||
        (share.description != null && typeof share.description !== 'string')) {
      throw new RequestError(400, 'Invalid share')
    }
    ids.add(share.id)
    const base = decimalUnits(share.baseAmount, 2)
    const taxCents = chargeCents(base, tax)
    const serviceCents = chargeCents(base, service)
    return { id: share.id, friend_id: share.friendId, description: share.description?.trim() ?? '',
      base, tax: taxCents, service: serviceCents }
  })
  const total = shares.reduce((sum, share) => sum + share.base + share.tax + share.service, 0)
  if (shares.some(share => share.base === 0) || total > MAX_CENTS) {
    throw new RequestError(400, 'Invalid share amounts')
  }
  return { title: body.title.trim(), revision: body.revision, tax, service, shares }
}

async function saveExpense(db, owner, groupId, expenseId, draft, updating) {
  const now = new Date().toISOString().replace('Z', '000Z')
  const mutation = crypto.randomUUID()
  const shares = JSON.stringify(draft.shares)
  const ownedMutation = 'SELECT id FROM expenses WHERE id = ? AND mutation_token = ?'
  const write = updating
    ? db.prepare(`UPDATE expenses SET title = ?, tax_percent_units = ?, service_percent_units = ?,
        updated_at = ?, revision = revision + 1, mutation_token = ?
        WHERE id = ? AND revision = ? AND group_id IN (SELECT id FROM groups WHERE owner_id = ?)`)
      .bind(draft.title, draft.tax, draft.service, now, mutation, expenseId, draft.revision, owner)
    : db.prepare(`INSERT INTO expenses (id, group_id, title, tax_percent_units, service_percent_units,
        expense_date, category_id, category_name, created_at, updated_at, mutation_token)
        SELECT ?, id, ?, ?, ?, ?, ?, 'Other', ?, ?, ? FROM groups WHERE id = ? AND owner_id = ?
        ON CONFLICT(id) DO NOTHING`)
      .bind(expenseId, draft.title, draft.tax, draft.service, now, OTHER, now, now, mutation, groupId, owner)

  const statements = [write]
  if (updating) {
    statements.push(db.prepare(`UPDATE expense_shares SET source_index = source_index +
      (SELECT MAX(source_index) + 1 FROM expense_shares WHERE expense_id = ?)
      WHERE expense_id IN (${ownedMutation})`).bind(expenseId, expenseId, mutation))
  }
  statements.push(db.prepare(`
    INSERT INTO expense_shares (id, expense_id, source_index, friend_id, friend_name,
      description, base_cents, tax_cents, service_cents, created_at, updated_at)
    SELECT item.value->>'id', e.id, CAST(item.key AS INTEGER), item.value->>'friend_id',
      (SELECT name FROM group_friends WHERE id = item.value->>'friend_id' AND group_id = e.group_id),
      item.value->>'description', item.value->>'base', item.value->>'tax', item.value->>'service', ?, ?
    FROM expenses e, json_each(?) item WHERE e.id = ? AND e.mutation_token = ?
    ON CONFLICT(id) DO UPDATE SET
      expense_id = CASE WHEN expense_shares.expense_id = excluded.expense_id AND ? = 1
        THEN excluded.expense_id END,
      source_index = excluded.source_index, friend_id = excluded.friend_id,
      friend_name = excluded.friend_name, description = excluded.description,
      base_cents = excluded.base_cents, tax_cents = excluded.tax_cents,
      service_cents = excluded.service_cents, updated_at = excluded.updated_at
  `).bind(now, now, shares, expenseId, mutation, Number(updating)))
  if (updating) {
    statements.push(db.prepare(`DELETE FROM expense_shares WHERE expense_id IN (${ownedMutation})
      AND id NOT IN (SELECT value->>'id' FROM json_each(?))`).bind(expenseId, mutation, shares))
  }
  statements.push(db.prepare(`UPDATE expenses SET mutation_token = NULL
    WHERE id = ? AND mutation_token = ?`).bind(expenseId, mutation))

  let result
  try {
    result = await db.batch(statements)
  } catch (error) {
    if (/constraint failed/i.test(String(error))) throw new RequestError(409, 'Expense references conflict')
    throw error
  }
  if (!result[0].meta.changes) {
    const owned = updating
      ? await db.prepare(`SELECT e.id FROM expenses e JOIN groups g ON g.id=e.group_id
          WHERE e.id=? AND g.owner_id=?`).bind(expenseId, owner).first()
      : await db.prepare('SELECT id FROM groups WHERE id=? AND owner_id=?').bind(groupId, owner).first()
    if (!owned) throw new RequestError(404, 'Record not found')
    throw new RequestError(409, 'Expense already exists or its revision changed')
  }
  return json({ id: expenseId, revision: updating ? draft.revision + 1 : 1 }, updating ? 200 : 201)
}

async function settleShare(db, owner, shareId) {
  const now = new Date().toISOString().replace('Z', '000Z')
  const [share, applied] = await db.batch([
    db.prepare(`SELECT s.id FROM expense_shares s JOIN expenses e ON e.id=s.expense_id
      JOIN groups g ON g.id=e.group_id WHERE s.id=? AND g.owner_id=?`).bind(shareId, owner),
    db.prepare(`UPDATE expense_shares SET paid=1, paid_at=?, updated_at=?
      WHERE id=? AND paid=0 AND expense_id IN
        (SELECT e.id FROM expenses e JOIN groups g ON g.id=e.group_id WHERE g.owner_id=?)`)
      .bind(now, now, shareId, owner),
  ])
  if (!share.results.length) throw new RequestError(404, 'Share not found')
  return json({ applied: applied.meta.changes === 1 })
}

async function receiptLink(env, user, attachmentId) {
  const row = await env.DB.prepare(`SELECT a.storage_path FROM expense_attachments a
    JOIN expenses e ON e.id=a.expense_id JOIN groups g ON g.id=e.group_id
    WHERE a.id=? AND g.owner_id=?`).bind(attachmentId, user.id).first()
  if (!row) throw new RequestError(404, 'Receipt not found')
  const parts = row.storage_path.split('/')
  if (parts[0] !== user.id || parts.some(part => !part || part === '.' || part === '..')) {
    throw new RequestError(404, 'Receipt not found')
  }
  const path = parts.map(encodeURIComponent).join('/')
  const base = new URL('/storage/v1/', env.SUPABASE_URL)
  const response = await fetch(new URL(`object/sign/expense-proofs/${path}`, base), {
    method: 'POST',
    headers: supabaseHeaders(env, user.token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify({ expiresIn: 900 }),
    redirect: 'manual',
  })
  if (!response.ok) throw new RequestError(502, 'Receipt unavailable')
  const { signedURL } = await response.json()
  if (typeof signedURL !== 'string' || !signedURL.startsWith('/object/sign/expense-proofs/')) {
    throw new RequestError(502, 'Receipt unavailable')
  }
  return json({ url: new URL(signedURL.slice(1), base).href })
}

export default {
  async fetch(request, env) {
    try {
      const { pathname } = new URL(request.url)
      const [root, resource, id, action, childId, ...rest] = pathname.slice(1).split('/')
      if (root !== 'v1' || !UUID.test(id) || rest.length) throw new RequestError(404, 'Route not found')
      const user = await authenticate(request, env)
      if (request.method === 'GET' && resource === 'groups' && action === undefined) {
        return await getGroup(env.DB, user.id, id)
      }
      if (request.method === 'GET' && resource === 'attachments' && action === 'link' && childId === undefined) {
        return await receiptLink(env, user, id)
      }
      if (request.method === 'POST' && resource === 'shares' && action === 'settle' && childId === undefined) {
        return await settleShare(env.DB, user.id, id)
      }
      const updating = request.method === 'PUT' && resource === 'expenses' && action === undefined
      const creating = request.method === 'POST' && resource === 'groups' && action === 'expenses' && UUID.test(childId)
      if (updating || creating) {
        const bytes = await request.text()
        if (bytes.length > 65_536) throw new RequestError(413, 'Expense draft is too large')
        const draft = expenseDraft(JSON.parse(bytes), updating)
        return await saveExpense(env.DB, user.id, creating ? id : null, creating ? childId : id, draft, updating)
      }
      throw new RequestError(404, 'Route not found')
    } catch (error) {
      if (error instanceof RequestError) return json({ error: error.message }, error.status)
      if (error instanceof RangeError || error instanceof SyntaxError) return json({ error: 'Invalid expense draft' }, 400)
      return json({ error: 'Prototype service unavailable' }, 502)
    }
  },
}
