import { decimalUnits } from './money.mjs'

const schema = {
  profiles: 'id firebase_uid display_name photo_path',
  groups: 'id firebase_id owner_id name',
  group_friends: 'id firebase_id group_id name normalized_name',
  expense_categories: 'id owner_id name normalized_name icon_name is_active',
  expenses: 'id firebase_id group_id title tax_percent_units service_percent_units expense_date merchant notes category_id category_name receipt_total_cents location_label location_address latitude longitude osm_type osm_id',
  expense_shares: 'id expense_id source_index friend_id friend_name description base_cents tax_cents service_cents paid paid_at',
  expense_attachments: 'id expense_id storage_path original_filename mime_type size_bytes sort_order ocr_status ocr_text extracted_data',
}

const moneyFields = {
  tax_percent_units: ['tax_percent', 4],
  service_percent_units: ['service_percent', 4],
  receipt_total_cents: ['receipt_total', 2],
  base_cents: ['base_amount', 2],
  tax_cents: ['tax_amount', 2],
  service_cents: ['service_amount', 2],
}

const timestamps = new Set(['created_at', 'updated_at', 'expense_date', 'paid_at'])

function normalize(column, row) {
  if (column in moneyFields) {
    const [source, places] = moneyFields[column]
    return row[source] === null && column === 'receipt_total_cents'
      ? null : decimalUnits(row[source], places)
  }
  const value = row[column]
  if (value === null) return null
  if (timestamps.has(column)) return value
  if (column === 'paid' || column === 'is_active') return Number(value)
  if (column === 'extracted_data') return JSON.stringify(value)
  return value
}

export async function readPostgresSnapshot(pg) {
  const snapshot = {}
  for (const [table, columnList] of Object.entries(schema)) {
    const columns = [...columnList.split(' '), 'created_at', 'updated_at']
      .map(column => moneyFields[column]?.[0] ?? column)
    const derived = {
      groups: ['total_owed'],
      expenses: ['base_total', 'tax_amount', 'service_amount', 'total_with_charges', 'attachment_count'],
      expense_shares: ['amount'],
    }
    const projection = [...columns, ...(derived[table] ?? [])].map(column =>
      timestamps.has(column)
        ? `to_char(${column} AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS ${column}`
        : column)
    snapshot[table] = (await pg.query(`SELECT ${projection.join(', ')} FROM public.${table} ORDER BY id`)).rows
  }
  return snapshot
}

export async function importSnapshot(db, snapshot) {
  const statements = []
  for (const [table, columnList] of Object.entries(schema)) {
    const columns = [...columnList.split(' '), 'created_at', 'updated_at']
    if (!Array.isArray(snapshot[table])) throw new Error(`Snapshot is missing ${table}`)
    const sql = `INSERT INTO ${table} (${columns.join(', ')})
      VALUES (${columns.map(() => '?').join(', ')}) ON CONFLICT(id) DO NOTHING`
    for (const row of snapshot[table]) {
      statements.push(db.prepare(sql).bind(...columns.map(column => normalize(column, row))))
    }
  }
  if (statements.length) await db.batch(statements)
  return reconcile(db, snapshot)
}

const zeroTotals = () => ({ base: 0, tax: 0, service: 0, total: 0, unpaid: 0 })
const cents = value => decimalUnits(value, 2)
const tally = (counts, id) => counts.set(id, (counts.get(id) ?? 0) + 1)

export async function reconcile(db, snapshot) {
  const counts = {}
  const mismatches = []
  const totalsByExpense = new Map()
  const owedByGroup = new Map()
  const attachmentCounts = new Map()
  const result = await db.batch(Object.entries(schema).map(([table, columnList]) =>
    db.prepare(`SELECT ${columnList.replaceAll(' ', ', ')}, created_at, updated_at FROM ${table} ORDER BY id`)))
  const actual = Object.fromEntries(Object.keys(schema).map((table, index) => [table, result[index].results]))
  for (const [table, list] of Object.entries(actual)) {
    counts[table] = list.length
    const expected = new Map(snapshot[table].map(row => [row.id, row]))
    if (list.length !== expected.size || expected.size !== snapshot[table].length) mismatches.push(`${table}: counts or duplicate IDs`)
    for (const row of list) {
      const source = expected.get(row.id)
      if (!source || Object.keys(row).some(column => normalize(column, source) !== row[column])) {
        mismatches.push(`${table}: row mismatch`)
      }
    }
  }
  for (const share of actual.expense_shares) {
    const totals = totalsByExpense.get(share.expense_id) ?? zeroTotals()
    const amount = share.base_cents + share.tax_cents + share.service_cents
    totals.base += share.base_cents
    totals.tax += share.tax_cents
    totals.service += share.service_cents
    totals.total += amount
    if (!share.paid) totals.unpaid += amount
    totalsByExpense.set(share.expense_id, totals)
  }
  for (const row of actual.expense_attachments) tally(attachmentCounts, row.expense_id)
  for (const expense of snapshot.expenses) {
    const total = totalsByExpense.get(expense.id) ?? zeroTotals()
    if (total.base !== cents(expense.base_total) || total.tax !== cents(expense.tax_amount) ||
        total.service !== cents(expense.service_amount) || total.total !== cents(expense.total_with_charges) ||
        (attachmentCounts.get(expense.id) ?? 0) !== expense.attachment_count) {
      mismatches.push('expenses: aggregate mismatch')
    }
    owedByGroup.set(expense.group_id, (owedByGroup.get(expense.group_id) ?? 0) + total.unpaid)
  }
  for (const group of snapshot.groups) {
    if ((owedByGroup.get(group.id) ?? 0) !== cents(group.total_owed)) mismatches.push('groups: outstanding balance mismatch')
  }
  const shareAmounts = new Map(snapshot.expense_shares.map(row => [row.id, cents(row.amount)]))
  for (const share of actual.expense_shares) {
    if (share.base_cents + share.tax_cents + share.service_cents !== shareAmounts.get(share.id)) {
      mismatches.push('expense_shares: amount mismatch')
    }
  }
  return { counts, mismatches }
}
