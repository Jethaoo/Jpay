import { chargeCents, decimalUnits, MAX_CENTS } from './money.mjs'
import { json, now, OTHER, RequestError, text, utc, UUID } from './protocol.mjs'

function draftFields(body, owner, expenseId, updating) {
  const title = text(body.title, 160, 'expense title', { required: true })
  const category = body.categoryId ?? OTHER
  if (!UUID.test(category) || !Array.isArray(body.shares) || body.shares.length < 1 ||
      (updating && (!Number.isSafeInteger(body.revision) || body.revision < 1))) {
    throw new RequestError(400, 'Invalid expense draft')
  }
  const tax = decimalUnits(body.taxPercent ?? '0', 4, 99_999_999)
  const service = decimalUnits(body.servicePercent ?? '0', 4, 99_999_999)
  const ids = new Set()
  const shares = body.shares.map(share => {
    if (!share || !UUID.test(share.id) || (share.friendId != null && !UUID.test(share.friendId)) || ids.has(share.id)) {
      throw new RequestError(400, 'Invalid share')
    }
    ids.add(share.id)
    const friendName = share.friendId == null
      ? text(share.friendName, 80, 'friend name', { required: true }) : ''
    const base = decimalUnits(share.baseAmount, 2)
    return {
      id: share.id, friend_id: share.friendId ?? null, friend_key: friendName.toLowerCase(),
      friend_name: friendName, new_friend_id: crypto.randomUUID(),
      description: text(share.description ?? '', 4096, 'share description'),
      base, tax: chargeCents(base, tax), service: chargeCents(base, service),
    }
  })
  const total = shares.reduce((sum, share) => sum + share.base + share.tax + share.service, 0)
  if (shares.some(share => share.base === 0) || total > MAX_CENTS) throw new RequestError(400, 'Invalid share amounts')
  const location = body.location ?? {}
  const { latitude = null, longitude = null } = location
  if ((latitude !== null || longitude !== null) &&
      (!Number.isFinite(latitude) || !Number.isFinite(longitude) || Math.abs(latitude) > 90 || Math.abs(longitude) > 180)) {
    throw new RequestError(400, 'Invalid map coordinates')
  }
  const receipt = body.receiptTotal == null ? null : decimalUnits(body.receiptTotal, 2)
  if (receipt === 0) throw new RequestError(400, 'Receipt total must be positive')
  const proofMimes = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp' }
  const proofs = body.attachments ?? []
  if (!Array.isArray(proofs) || proofs.length > 5) throw new RequestError(400, 'At most five proof images are allowed')
  const proofIds = new Set()
  const attachments = proofs.map((proof, index) => {
    const extension = proofMimes[proof?.mime_type]
    const stem = `${owner}/${expenseId}/${proof?.id}.`
    const pathParts = typeof proof?.storage_path === 'string' && proof.storage_path.startsWith(stem)
      ? proof.storage_path.slice(stem.length).split('.') : []
    const canonicalPath = (pathParts.length === 1 || (pathParts.length === 2 && UUID.test(pathParts[0]))) &&
      (pathParts.at(-1) === extension || (extension === 'jpg' && pathParts.at(-1) === 'jpeg'))
    if (!extension || !UUID.test(proof.id) || proofIds.has(proof.id) || !canonicalPath ||
        !Number.isInteger(proof.size_bytes) || proof.size_bytes < 1 || proof.size_bytes > 10_485_760 ||
        !['not_scanned', 'reviewed', 'failed', 'processing'].includes(proof.ocr_status) ||
        !proof.extracted_data || typeof proof.extracted_data !== 'object' || Array.isArray(proof.extracted_data)) {
      throw new RequestError(400, 'Invalid receipt attachment')
    }
    proofIds.add(proof.id)
    return {
      id: proof.id, storage_path: proof.storage_path, mime_type: proof.mime_type, size_bytes: proof.size_bytes,
      original_filename: text(proof.original_filename, 255, 'file name', { required: true }),
      sort_order: index, ocr_status: proof.ocr_status, ocr_text: text(proof.ocr_text ?? '', 65_536, 'receipt OCR'),
      extracted_data: JSON.stringify(proof.extracted_data),
    }
  })
  return {
    values: [title, tax, service, utc(body.expenseDate, 'expense date'),
      text(body.merchant ?? '', 120, 'merchant'), text(body.notes ?? '', 2000, 'notes'),
      category, receipt, text(location.label ?? '', 512, 'location label'), text(location.address ?? '', 1024, 'address'),
      latitude, longitude, location.osm_type == null ? null : text(location.osm_type, 30, 'OSM type'),
      location.osm_id == null ? null : text(location.osm_id, 80, 'OSM ID')],
    shares: JSON.stringify(shares), attachments: JSON.stringify(attachments),
  }
}

export async function saveExpense(db, owner, groupId, expenseId, body, updating) {
  const draft = draftFields(body, owner, expenseId, updating)
  const timestamp = now()
  const token = crypto.randomUUID()
  const requestId = body.requestId ?? null
  if (requestId !== null && !UUID.test(requestId)) throw new RequestError(400, 'Invalid mutation ID')
  const operation = `${updating ? 'edit' : 'create'}:${expenseId}`
  const fingerprint = Array.from(new Uint8Array(await crypto.subtle.digest(
    'SHA-256', new TextEncoder().encode(JSON.stringify([groupId, body])),
  ))).map(byte => byte.toString(16).padStart(2, '0')).join('')
  const response = { id: expenseId, revision: updating ? body.revision + 1 : 1 }
  const input = `WITH input(title,tax,service,expense_date,merchant,notes,category,receipt,label,address,lat,lon,osm_type,osm_id)
    AS (VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?))`
  const noReplay = 'NOT EXISTS (SELECT 1 FROM mutation_receipts WHERE id=? AND owner_id=?)'
  const write = updating
    ? db.prepare(`${input} UPDATE expenses SET title=input.title,tax_percent_units=input.tax,
        service_percent_units=input.service,expense_date=COALESCE(input.expense_date,expenses.expense_date),
        merchant=input.merchant,notes=input.notes,category_id=c.id,category_name=c.name,
        receipt_total_cents=input.receipt,location_label=input.label,location_address=input.address,
        latitude=input.lat,longitude=input.lon,osm_type=input.osm_type,osm_id=input.osm_id,
        updated_at=?,revision=revision+1,mutation_token=?
        FROM input JOIN expense_categories c ON c.id=input.category AND c.is_active=1
          AND (c.owner_id IS NULL OR c.owner_id=?)
        WHERE expenses.id=? AND revision=? AND group_id IN (SELECT id FROM groups WHERE owner_id=?) AND ${noReplay}`)
      .bind(...draft.values, timestamp, token, owner, expenseId, body.revision, owner, requestId, owner)
    : db.prepare(`${input} INSERT INTO expenses (id,group_id,title,tax_percent_units,service_percent_units,
        expense_date,merchant,notes,category_id,category_name,receipt_total_cents,location_label,location_address,
        latitude,longitude,osm_type,osm_id,created_at,updated_at,mutation_token)
        SELECT ?,g.id,title,tax,service,COALESCE(expense_date,?),merchant,notes,c.id,c.name,receipt,label,address,
          lat,lon,input.osm_type,input.osm_id,?,?,? FROM input JOIN groups g ON g.id=? AND g.owner_id=?
        JOIN expense_categories c ON c.id=input.category AND c.is_active=1 AND (c.owner_id IS NULL OR c.owner_id=?)
        WHERE ${noReplay} ON CONFLICT(id) DO NOTHING`)
      .bind(...draft.values, expenseId, timestamp, timestamp, timestamp, token, groupId, owner, owner, requestId, owner)

  const guard = 'SELECT id FROM expenses WHERE id=? AND mutation_token=?'
  const statements = [write, db.prepare(`
    INSERT INTO group_friends(id,group_id,name,normalized_name,created_at,updated_at)
    SELECT item.value->>'new_friend_id',e.group_id,item.value->>'friend_name',item.value->>'friend_key',?,?
    FROM expenses e,json_each(?) item WHERE e.id=? AND e.mutation_token=? AND item.value->>'friend_id' IS NULL
    ON CONFLICT(group_id,normalized_name) DO NOTHING
  `).bind(timestamp, timestamp, draft.shares, expenseId, token)]
  if (updating) {
    statements.push(db.prepare(`
      UPDATE expense_shares SET source_index=source_index+
        (SELECT MAX(source_index)+1 FROM expense_shares WHERE expense_id=?)
      WHERE expense_id IN (${guard})
    `).bind(expenseId, expenseId, token))
  }
  statements.push(db.prepare(`
    INSERT INTO expense_shares (id,expense_id,source_index,friend_id,friend_name,description,base_cents,
      tax_cents,service_cents,created_at,updated_at)
    SELECT item.value->>'id',e.id,CAST(item.key AS INTEGER),f.id,f.name,
      item.value->>'description',item.value->>'base',item.value->>'tax',item.value->>'service',?,?
    FROM expenses e,json_each(?) item LEFT JOIN group_friends f ON f.group_id=e.group_id
      AND CASE WHEN item.value->>'friend_id' IS NOT NULL THEN f.id=item.value->>'friend_id'
        ELSE f.normalized_name=item.value->>'friend_key' END
    WHERE e.id=? AND e.mutation_token=?
    ON CONFLICT(id) DO UPDATE SET
      expense_id=CASE WHEN expense_shares.expense_id=excluded.expense_id AND ?=1 THEN excluded.expense_id END,
      source_index=excluded.source_index,friend_id=excluded.friend_id,friend_name=excluded.friend_name,
      description=excluded.description,base_cents=excluded.base_cents,tax_cents=excluded.tax_cents,
      service_cents=excluded.service_cents,updated_at=excluded.updated_at
  `).bind(timestamp, timestamp, draft.shares, expenseId, token, Number(updating)))
  if (updating) {
    statements.push(db.prepare(`
      DELETE FROM expense_shares WHERE expense_id IN (${guard})
      AND id NOT IN (SELECT value->>'id' FROM json_each(?))
    `).bind(expenseId, token, draft.shares))
  }
  statements.push(
    // Force the batch to roll back if a new proof was never registered or is being deleted.
    db.prepare(`UPDATE expenses SET title=NULL WHERE id=? AND mutation_token=? AND EXISTS (
      SELECT 1 FROM json_each(?) a WHERE NOT EXISTS (
        SELECT 1 FROM expense_attachments old WHERE old.expense_id=expenses.id
          AND old.storage_path=a.value->>'storage_path'
      ) AND NOT EXISTS (
        SELECT 1 FROM storage_cleanup pending WHERE pending.bucket='expense-proofs'
          AND pending.path=a.value->>'storage_path' AND pending.owner_id=? AND pending.lease_until IS NULL
      )
    )`).bind(expenseId,token,draft.attachments,owner),
    db.prepare(`INSERT INTO storage_cleanup(bucket,path,owner_id,eligible_at)
      SELECT 'expense-proofs',storage_path,?,? FROM expense_attachments WHERE expense_id IN (${guard})
      AND storage_path NOT IN (SELECT value->>'storage_path' FROM json_each(?)) ON CONFLICT DO NOTHING`)
      .bind(owner, new Date(Date.now()+172_800_000).toISOString(), expenseId, token, draft.attachments),
    db.prepare(`DELETE FROM expense_attachments WHERE expense_id IN (${guard})`).bind(expenseId, token),
    db.prepare(`INSERT INTO expense_attachments (id,expense_id,storage_path,original_filename,mime_type,size_bytes,
      sort_order,ocr_status,ocr_text,extracted_data,created_at,updated_at)
      SELECT a.value->>'id',e.id,
        CASE WHEN cleanup.lease_until IS NULL THEN a.value->>'storage_path' END,
        a.value->>'original_filename',a.value->>'mime_type',a.value->>'size_bytes',a.value->>'sort_order',
        a.value->>'ocr_status',a.value->>'ocr_text',a.value->>'extracted_data',?,?
      FROM expenses e,json_each(?) a LEFT JOIN storage_cleanup cleanup
        ON cleanup.bucket='expense-proofs' AND cleanup.path=a.value->>'storage_path'
      WHERE e.id=? AND e.mutation_token=?`).bind(timestamp, timestamp, draft.attachments, expenseId, token),
    db.prepare(`DELETE FROM storage_cleanup WHERE bucket='expense-proofs' AND owner_id=? AND lease_until IS NULL
      AND path IN (SELECT storage_path FROM expense_attachments WHERE expense_id IN (${guard}))`)
      .bind(owner, expenseId, token),
    db.prepare(`INSERT INTO mutation_receipts(owner_id,id,operation,fingerprint,response,created_at)
      SELECT ?,?,?,?,?,? WHERE ? IS NOT NULL AND EXISTS(${guard})`)
      .bind(owner, requestId, operation, fingerprint, JSON.stringify(response), timestamp, requestId, expenseId, token),
    db.prepare('UPDATE expenses SET mutation_token=NULL WHERE id=? AND mutation_token=?').bind(expenseId, token),
  )
  const [result] = await db.batch(statements)
  const status = updating ? 200 : 201
  if (result.meta.changes) return json(response, status)
  if (requestId !== null) {
    const past = await db.prepare('SELECT operation,fingerprint,response FROM mutation_receipts WHERE owner_id=? AND id=?')
      .bind(owner, requestId).first()
    if (past?.operation === operation && past.fingerprint === fingerprint) return json(JSON.parse(past.response), status)
    if (past) throw new RequestError(409, 'Mutation ID was already used')
  }
  const owned = updating
    ? await db.prepare('SELECT e.id FROM expenses e JOIN groups g ON g.id=e.group_id WHERE e.id=? AND g.owner_id=?')
      .bind(expenseId, owner).first()
    : await db.prepare('SELECT id FROM groups WHERE id=? AND owner_id=?').bind(groupId, owner).first()
  if (!owned) throw new RequestError(404, 'Record not found')
  throw new RequestError(409, 'Expense already exists, its revision changed, or its category is unavailable')
}

export async function settle(db, owner, id, friendName) {
  const timestamp = now()
  if (friendName === null) {
    const [share, applied] = await db.batch([
      db.prepare(`SELECT s.id FROM expense_shares s JOIN expenses e ON e.id=s.expense_id
        JOIN groups g ON g.id=e.group_id WHERE s.id=? AND g.owner_id=?`).bind(id, owner),
      db.prepare(`UPDATE expense_shares SET paid=1, paid_at=?, updated_at=?
        WHERE id=? AND paid=0 AND expense_id IN
          (SELECT e.id FROM expenses e JOIN groups g ON g.id=e.group_id WHERE g.owner_id=?)`)
        .bind(timestamp, timestamp, id, owner),
    ])
    if (!share.results.length) throw new RequestError(404, 'Share not found')
    return json({ applied: applied.meta.changes === 1 })
  }
  const name = text(friendName, 80, 'friend name', { required: true }).toLowerCase()
  const group = await db.prepare('SELECT id FROM groups WHERE id=? AND owner_id=?').bind(id, owner).first()
  if (!group) throw new RequestError(404, 'Group not found')
  const candidates = await db.prepare(`SELECT s.id,s.friend_name FROM expense_shares s
    JOIN expenses e ON e.id=s.expense_id JOIN groups g ON g.id=e.group_id
    WHERE s.paid=0 AND g.id=? AND g.owner_id=?`).bind(id,owner).all()
  const shares = candidates.results.filter(row => row.friend_name.trim().toLowerCase() === name).map(row => row.id)
  const result = await db.prepare(`UPDATE expense_shares SET paid=1,paid_at=?,updated_at=?
    WHERE paid=0 AND id IN (SELECT value FROM json_each(?)) AND expense_id IN (
      SELECT e.id FROM expenses e JOIN groups g ON g.id=e.group_id WHERE g.id=? AND g.owner_id=?
    ) RETURNING base_cents+tax_cents+service_cents AS cents`)
    .bind(timestamp,timestamp,JSON.stringify(shares),id,owner).all()
  return json({ amount: result.results.reduce((sum, row) => sum + row.cents, 0) / 100 })
}
