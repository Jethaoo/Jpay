import { json, now, readJson, RequestError, text, utc, UUID } from './protocol.mjs'

export const groupBalance = `
  COALESCE((SELECT SUM(s.base_cents + s.tax_cents + s.service_cents)
    FROM expenses e JOIN expense_shares s ON s.expense_id=e.id
    WHERE e.group_id=g.id AND s.paid=0), 0)
`

const expenseColumns = `
  e.*, e.tax_percent_units / 10000.0 AS tax_percent, e.service_percent_units / 10000.0 AS service_percent,
  e.receipt_total_cents / 100.0 AS receipt_total,
  COALESCE((SELECT SUM(base_cents) FROM expense_shares WHERE expense_id=e.id),0) / 100.0 AS base_total,
  COALESCE((SELECT SUM(tax_cents) FROM expense_shares WHERE expense_id=e.id),0) / 100.0 AS tax_amount,
  COALESCE((SELECT SUM(service_cents) FROM expense_shares WHERE expense_id=e.id),0) / 100.0 AS service_amount,
  COALESCE((SELECT SUM(base_cents+tax_cents+service_cents) FROM expense_shares WHERE expense_id=e.id),0)
    / 100.0 AS total_with_charges,
  (SELECT COUNT(*) FROM expense_attachments WHERE expense_id=e.id) AS attachment_count
`
const shareColumns = `
  s.id,s.expense_id,s.friend_id,s.friend_name,s.description,s.paid,s.paid_at,
  s.base_cents / 100.0 AS base_amount,s.tax_cents / 100.0 AS tax_amount,
  s.service_cents / 100.0 AS service_amount,(s.base_cents+s.tax_cents+s.service_cents) / 100.0 AS amount
`
const cleanupAfter = () => new Date(Date.now() + 2 * 86_400_000).toISOString()

async function rows(db, sql, ...args) {
  return (await db.prepare(sql).bind(...args).all()).results
}
async function groupExists(db, owner, id) {
  const row = await db.prepare('SELECT id FROM groups WHERE id=? AND owner_id=?').bind(id, owner).first()
  if (!row) throw new RequestError(404, 'Group not found')
}

export async function search(db, owner, group, query) {
  await groupExists(db, owner, group)
  const from = utc(query.fromDate, 'start date')
  const to = utc(query.toDate, 'end date')
  const category = query.categoryId ?? null
  const proof = query.hasProof ?? null
  if ((category !== null && !UUID.test(category)) || (proof !== null && typeof proof !== 'boolean')) {
    throw new RequestError(400, 'Invalid search filter')
  }
  const term = text(query.text ?? '', 300, 'search text').toLowerCase()
  const merchant = text(query.merchant ?? '', 120, 'merchant filter').toLowerCase()
  const location = text(query.location ?? '', 200, 'location filter').toLowerCase()
  const limit = Math.min(500, Math.max(1, Number.isSafeInteger(query.limit) ? query.limit : 100))
  let skip = Math.max(0, Number.isSafeInteger(query.offset) ? query.offset : 0)
  const result = []
  let afterDate = null
  let afterId = ''
  while (result.length < limit) {
    const page = await rows(db, `SELECT ${expenseColumns},
      CASE WHEN ?='' THEN '[]' ELSE (SELECT json_group_array(friend_name || ' ' || description)
        FROM expense_shares WHERE expense_id=e.id) END AS share_search,
      CASE WHEN ?='' THEN '[]' ELSE (SELECT json_group_array(ocr_text || ' ' || extracted_data)
        FROM expense_attachments WHERE expense_id=e.id) END AS proof_search
      FROM expenses e JOIN groups g ON g.id=e.group_id WHERE g.id=? AND g.owner_id=?
      AND (? IS NULL OR e.category_id=?) AND (? IS NULL OR e.expense_date>=?)
      AND (? IS NULL OR e.expense_date<=?) AND (? IS NULL OR
        (EXISTS (SELECT id FROM expense_attachments WHERE expense_id=e.id))=?)
      AND (? IS NULL OR e.expense_date<? OR (e.expense_date=? AND e.id>?))
      ORDER BY e.expense_date DESC,e.id LIMIT 50`,
    term, term, group, owner, category, category, from, from, to, to,
    proof === null ? null : Number(proof), Number(proof), afterDate, afterDate, afterDate, afterId)
    for (const { share_search: shares, proof_search: proofs, mutation_token: _, ...expense } of page) {
      const place = `${expense.location_label} ${expense.location_address}`
      if (!expense.merchant.toLowerCase().includes(merchant) || !place.toLowerCase().includes(location)) continue
      if (term && ![`${expense.title} ${expense.merchant} ${expense.notes} ${place}`,
        ...JSON.parse(shares), ...JSON.parse(proofs)].some(value => value.toLowerCase().includes(term))) continue
      if (skip > 0) {
        skip--
        continue
      }
      result.push(expense)
      if (result.length === limit) break
    }
    if (page.length < 50) break
    afterDate = page.at(-1).expense_date
    afterId = page.at(-1).id
  }
  return json(result)
}

export async function routeRecords(request, env, user, resource, id, action) {
  const db = env.DB
  const owner = user.id
  const method = request.method
  if (resource === 'profile' && id === undefined) {
    if (!['GET', 'PATCH'].includes(method)) return null
    const timestamp = now()
    if (method === 'GET') {
      await db.prepare(`INSERT INTO profiles(id,created_at,updated_at) VALUES (?,?,?)
        ON CONFLICT(id) DO NOTHING`).bind(owner, timestamp, timestamp).run()
      return json(await db.prepare('SELECT id,display_name,photo_path FROM profiles WHERE id=?').bind(owner).first())
    }
    const body = await readJson(request)
    const name = text(body.displayName, 80, 'display name')
    const path = body.photoPath ?? null
    if (path !== null && (typeof path !== 'string' ||
        !path.startsWith(`${owner}/avatars/`) ||
        !UUID.test(path.slice(owner.length + '/avatars/'.length, -4)) || !path.endsWith('.jpg'))) {
      throw new RequestError(400, 'Invalid profile picture path')
    }
    const statements = []
    if (path !== null) {
      statements.push(db.prepare(`INSERT INTO profiles(id,display_name,photo_path,created_at,updated_at)
        VALUES (?,CASE WHEN EXISTS(SELECT 1 FROM storage_cleanup WHERE bucket='profile-pictures'
          AND path=? AND owner_id=? AND lease_until IS NULL)
          OR EXISTS(SELECT 1 FROM profiles WHERE id=? AND photo_path=?) THEN '' END,NULL,?,?)
        ON CONFLICT(id) DO UPDATE SET display_name=CASE WHEN excluded.display_name IS NOT NULL
          THEN profiles.display_name END`).bind(owner,path,owner,owner,path,timestamp,timestamp))
      statements.push(db.prepare(`INSERT INTO storage_cleanup(bucket,path,owner_id,eligible_at)
        SELECT 'profile-pictures',photo_path,id,? FROM profiles WHERE id=? AND photo_path IS NOT NULL AND photo_path<>?
        ON CONFLICT DO NOTHING`).bind(cleanupAfter(), owner, path))
      statements.push(db.prepare(`DELETE FROM storage_cleanup WHERE bucket='profile-pictures' AND path=?
        AND owner_id=? AND lease_until IS NULL`).bind(path, owner))
    }
    statements.push(db.prepare(`INSERT INTO profiles(id,display_name,photo_path,created_at,updated_at) VALUES (?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET display_name=excluded.display_name,
      photo_path=COALESCE(excluded.photo_path,profiles.photo_path),updated_at=excluded.updated_at`)
      .bind(owner, name, path, timestamp, timestamp))
    await db.batch(statements)
    return json({ updated: true })
  }

  if (resource === 'shares' && id === undefined && method === 'GET') {
    return json((await rows(db, `SELECT ${shareColumns} FROM expense_shares s
      JOIN expenses e ON e.id=s.expense_id JOIN groups g ON g.id=e.group_id
      WHERE g.owner_id=? ORDER BY e.expense_date DESC,s.source_index,s.id`, owner))
      .map(row => ({ ...row, paid: Boolean(row.paid) })))
  }
  if (resource === 'groups' && id === undefined && method === 'GET') {
    return json(await rows(db, `SELECT g.id,g.name,g.created_at,${groupBalance}/100.0 AS total_owed
      FROM groups g WHERE g.owner_id=? ORDER BY g.created_at DESC,g.id`, owner))
  }
  if (resource === 'groups' && id !== undefined && action === undefined && method === 'PUT') {
    const body = await readJson(request)
    const name = text(body.name, 60, 'group name', { required: true })
    const timestamp = now()
    await db.batch([
      db.prepare('INSERT INTO profiles(id,created_at,updated_at) VALUES (?,?,?) ON CONFLICT(id) DO NOTHING')
        .bind(owner, timestamp, timestamp),
      db.prepare(`INSERT INTO groups(id,name,owner_id,created_at,updated_at) VALUES (?,?,?,?,?)
        ON CONFLICT(id) DO NOTHING`).bind(id, name, owner, timestamp, timestamp),
    ])
    await groupExists(db, owner, id)
    return json({ id }, 201)
  }
  if (resource === 'groups' && id !== undefined && action === undefined && method === 'PATCH') {
    const name = text((await readJson(request)).name, 60, 'group name', { required: true })
    const modified = await db.prepare('UPDATE groups SET name=?,updated_at=? WHERE id=? AND owner_id=?')
      .bind(name, now(), id, owner).run()
    if (!modified.meta.changes) throw new RequestError(404, 'Group not found')
    return json({ updated: true })
  }
  if (resource === 'groups' && action === 'friends' && method === 'GET') {
    return json(await rows(db, `SELECT f.id,f.group_id,f.name FROM group_friends f JOIN groups g ON g.id=f.group_id
      WHERE g.id=? AND g.owner_id=? ORDER BY f.normalized_name,f.id`, id, owner))
  }
  if (resource === 'groups' && action === 'friends' && method === 'POST') {
    const body = await readJson(request)
    const name = text(body.name, 80, 'friend name', { required: true })
    if (!UUID.test(body.id)) throw new RequestError(400, 'Invalid friend ID')
    const timestamp = now()
    const row = await db.prepare(`INSERT INTO group_friends(id,group_id,name,normalized_name,created_at,updated_at)
      SELECT ?,id,?,?,?,? FROM groups WHERE id=? AND owner_id=?
      ON CONFLICT(group_id,normalized_name) DO UPDATE SET name=excluded.name,updated_at=excluded.updated_at
      RETURNING id,group_id,name`).bind(body.id, name, name.toLowerCase(), timestamp, timestamp, id, owner).first()
    if (!row) throw new RequestError(404, 'Group not found')
    return json(row, 201)
  }
  if (resource === 'friends' && action === undefined && method === 'DELETE') {
    await db.prepare(`DELETE FROM group_friends WHERE id=? AND group_id IN (SELECT id FROM groups WHERE owner_id=?)`)
      .bind(id, owner).run()
    return json({ deleted: true })
  }
  if (resource === 'groups' && action === 'expenses' && method === 'GET') {
    return json(await rows(db, `SELECT ${expenseColumns}
      FROM expenses e JOIN groups g ON g.id=e.group_id WHERE g.id=? AND g.owner_id=?
      ORDER BY e.expense_date DESC,e.id`, id, owner))
  }
  if (resource === 'expenses' && action === undefined && method === 'GET') {
    const row = await db.prepare(`SELECT ${expenseColumns} FROM expenses e JOIN groups g ON g.id=e.group_id
      WHERE e.id=? AND g.owner_id=?`).bind(id, owner).first()
    if (!row) throw new RequestError(404, 'Expense not found')
    return json(row)
  }
  if (resource === 'groups' && action === 'search' && method === 'POST') {
    return search(db, owner, id, await readJson(request))
  }
  if (action === 'shares' && ['groups','expenses'].includes(resource) && method === 'GET') {
    const predicate = resource === 'groups' ? 'g.id=?' : 'e.id=?'
    return json((await rows(db, `SELECT ${shareColumns} FROM expense_shares s
      JOIN expenses e ON e.id=s.expense_id JOIN groups g ON g.id=e.group_id
      WHERE ${predicate} AND g.owner_id=? ORDER BY e.expense_date DESC,s.source_index,s.id`, id, owner))
      .map(row => ({ ...row, paid: Boolean(row.paid) })))
  }
  if (resource === 'expenses' && action === 'attachments' && method === 'GET') {
    return json((await rows(db, `SELECT a.* FROM expense_attachments a JOIN expenses e ON e.id=a.expense_id
      JOIN groups g ON g.id=e.group_id WHERE e.id=? AND g.owner_id=? ORDER BY a.sort_order`, id, owner))
      .map(row => ({ ...row, extracted_data: JSON.parse(row.extracted_data) })))
  }
  if (resource === 'categories' && id === undefined) {
    const categoryRow = row => ({ ...row, is_active: Boolean(row.is_active) })
    if (method === 'GET') return json((await rows(db, `SELECT id,name,icon_name,is_active,owner_id
      FROM expense_categories WHERE is_active=1 AND (owner_id IS NULL OR owner_id=?)
      ORDER BY normalized_name,id`, owner)).map(categoryRow))
    if (method === 'POST') {
      const body = await readJson(request)
      const name = text(body.name, 40, 'category name', { required: true })
      if (!UUID.test(body.id)) throw new RequestError(400, 'Invalid category ID')
      const timestamp = now()
      const [, result] = await db.batch([
        db.prepare('INSERT INTO profiles(id,created_at,updated_at) VALUES (?,?,?) ON CONFLICT(id) DO NOTHING')
          .bind(owner, timestamp, timestamp),
        db.prepare(`INSERT INTO expense_categories(id,owner_id,name,normalized_name,icon_name,is_active,created_at,updated_at)
          VALUES (?,?,?,?,'category',1,?,?) ON CONFLICT(owner_id,normalized_name) DO UPDATE SET is_active=1
          RETURNING id,name,icon_name,is_active,owner_id`).bind(body.id, owner, name, name.toLowerCase(), timestamp, timestamp),
      ])
      return json(categoryRow(result.results[0]), 201)
    }
  }
  if (method === 'DELETE' && action === undefined && ['groups','expenses'].includes(resource)) {
    const predicate = resource === 'groups' ? 'g.id=?' : 'e.id=?'
    const deleteSql = resource === 'groups'
      ? 'DELETE FROM groups WHERE id=? AND owner_id=?'
      : 'DELETE FROM expenses WHERE id=? AND group_id IN (SELECT id FROM groups WHERE owner_id=?)'
    const [, deleted] = await db.batch([
      db.prepare(`INSERT INTO storage_cleanup(bucket,path,owner_id,eligible_at)
        SELECT 'expense-proofs',a.storage_path,g.owner_id,? FROM expense_attachments a
        JOIN expenses e ON e.id=a.expense_id JOIN groups g ON g.id=e.group_id
        WHERE ${predicate} AND g.owner_id=? ON CONFLICT DO NOTHING`).bind(cleanupAfter(), id, owner),
      db.prepare(deleteSql).bind(id, owner),
    ])
    return json({ deleted: deleted.meta.changes > 0 })
  }

  return null
}
