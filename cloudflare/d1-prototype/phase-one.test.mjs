import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import { PGlite } from '@electric-sql/pglite'
import { Miniflare } from 'miniflare'
import { importSnapshot, readPostgresSnapshot, reconcile } from './snapshot.mjs'

const uuid = number => `00000000-0000-4000-8000-${String(number).padStart(12, '0')}`
const [owner, outsider, group, friend, expense, receipt, strayGroup, strayFriend, history] =
  Array.from({ length: 9 }, (_, i) => uuid(i + 1))
const category = '10000000-0000-4000-8000-000000000009'
const load = path => readFile(new URL(path, import.meta.url), 'utf8')

async function referenceDatabase() {
  const pg = new PGlite()
  await pg.exec(`
    CREATE ROLE anon;
    CREATE ROLE authenticated;
    CREATE SCHEMA auth;
    CREATE TABLE auth.users (id uuid PRIMARY KEY, raw_user_meta_data jsonb);
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
      $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
    CREATE SCHEMA storage;
    CREATE TABLE storage.buckets (id text PRIMARY KEY, name text, public boolean,
      file_size_limit integer, allowed_mime_types text[]);
    CREATE TABLE storage.objects (bucket_id text, name text);
    CREATE FUNCTION storage.foldername(name text) RETURNS text[] LANGUAGE sql IMMUTABLE AS
      $$ SELECT string_to_array(name, '/') $$;
    CREATE PUBLICATION supabase_realtime;
  `)
  for (const file of ['20260728000000_initial_jpay_schema.sql', '20260728000500_restrict_rpc_execute.sql',
    '20260728002000_expense_proofs_locations.sql']) {
    const migration = await load(`../../supabase/migrations/${file}`)
    await pg.exec(migration.replace('create extension if not exists pgcrypto;', ''))
  }
  await pg.query('INSERT INTO auth.users VALUES ($1, NULL), ($2, NULL)', [owner, outsider])
  await pg.query("INSERT INTO groups (id,owner_id,name) VALUES ($1,$2,'Trip'),($3,$4,'Private')",
    [group, owner, strayGroup, outsider])
  await pg.query("INSERT INTO group_friends (id,group_id,name) VALUES ($1,$2,'Friend'),($3,$4,'Other'),($5,$2,'History')",
    [friend, group, strayFriend, strayGroup, history])
  await pg.query("SELECT set_config('request.jwt.claim.sub', $1, false)", [owner])
  return pg
}

function sqlShares(shares) {
  return JSON.stringify(shares.map(share => ({
    share_id: share.id, friend_id: share.friendId, base_amount: share.baseAmount,
  })))
}

async function pgCreate(pg, id, shares, attachment = []) {
  await pg.query(`SELECT create_expense_record($1,$2,'Dinner','','',$3,NULL,NULL,
    6.2500,10.1250,$4,$5)`, [group, id, category, sqlShares(shares), JSON.stringify(attachment)])
  return (await pg.query('SELECT id FROM expense_shares WHERE expense_id=$1 ORDER BY source_index', [id])).rows
}

async function pgEdit(pg, id, shares) {
  await pg.query(`SELECT update_expense_record($1,'Revised','','',$2,NULL,NULL,
    6.2500,10.1250,$3,'[]',now())`, [id, category, sqlShares(shares)])
}

async function groupTotal(pg) {
  return (await pg.query('SELECT (total_owed * 100)::int AS cents FROM groups WHERE id=$1', [group])).rows[0].cents
}

const fixturePath = `${owner}/${expense}/${receipt}.jpg`

function fakeSupabase() {
  const url = 'https://fixture.supabase.test'
  let signed = 0
  return { url, signCount: () => signed, provider: async request => {
    const token = request.headers.get('Authorization')
    const { pathname } = new URL(request.url)
    if (request.headers.get('apikey') !== 'test-key' ||
        !['Bearer owner-session', 'Bearer outsider-session'].includes(token)) {
      return Response.json({}, { status: 401 })
    }
    if (pathname === '/auth/v1/user') {
      return Response.json({ id: token === 'Bearer owner-session' ? owner : outsider })
    }
    if (request.method === 'POST' && pathname === `/storage/v1/object/sign/expense-proofs/${fixturePath}` &&
        token === 'Bearer owner-session') {
      assert.deepEqual(await request.json(), { expiresIn: 900 })
      signed++
      return Response.json({ signedURL: `/object/sign/expense-proofs/${fixturePath}?token=fixture` })
    }
    if (pathname === `/storage/v1/object/sign/expense-proofs/${fixturePath}` &&
        new URL(request.url).searchParams.get('token') === 'fixture') return new Response('receipt fixture')
    return Response.json({}, { status: 404 })
  } }
}

test('rehearsal matches Postgres, preserves paid shares, and isolates users through the Worker', async t => {
  const pg = await referenceDatabase()
  t.after(() => pg.close())
  const storage = fakeSupabase()
  const mf = new Miniflare({
    modules: true, scriptPath: new URL('./worker.mjs', import.meta.url).pathname,
    compatibilityDate: '2026-07-30', d1Databases: ['DB'], outboundService: storage.provider,
    bindings: { SUPABASE_URL: storage.url, SUPABASE_PUBLISHABLE_KEY: 'test-key' },
  })
  t.after(() => mf.dispose())
  const db = await mf.getD1Database('DB')
  await db.exec((await load('./schema.sql')).replaceAll('\n', ' '))
  const historyRows = await pgCreate(pg, uuid(11), [{ friendId: history, baseAmount: '3.04' }])
  await pg.query('SELECT mark_expense_share_paid($1)', [historyRows[0].id])
  await pg.query('DELETE FROM group_friends WHERE id=$1', [history])
  await pgCreate(pg, expense, [{ friendId: friend, baseAmount: '9.99' }], [{
    id: receipt, storage_path: fixturePath, original_filename: 'receipt.jpg', mime_type: 'image/jpeg',
    size_bytes: 100, sort_order: 0, ocr_status: 'reviewed', ocr_text: '收据', extracted_data: { merchant: 'Fixture' },
  }])
  const snapshot = await readPostgresSnapshot(pg)
  const imported = await importSnapshot(db, snapshot)
  assert.deepEqual(imported.mismatches, [])
  assert.deepEqual(await importSnapshot(db, snapshot), imported)

  async function call(path, token, method = 'GET', body) {
    const response = await mf.dispatchFetch(`http://prototype.test/v1/${path}`, {
      method, headers: token ? { Authorization: `Bearer ${token}-session` } : {},
      body: body === undefined ? undefined : JSON.stringify(body),
    })
    return [response.status, await response.json()]
  }
  assert.equal((await call(`groups/${group}`))[0], 401)
  assert.equal((await call(`groups/${group}`, 'invalid'))[0], 401)
  assert.equal((await call(`groups/${group}`, 'outsider'))[0], 404)
  assert.equal((await call(`groups/${strayGroup}`, 'outsider'))[0], 200)
  assert.equal((await call(`attachments/${receipt}/link`, 'outsider'))[0], 404)
  const [linkStatus, { url }] = await call(`attachments/${receipt}/link`, 'owner')
  assert.equal(linkStatus, 200)
  assert.equal(url, `${storage.url}/storage/v1/object/sign/expense-proofs/${fixturePath}?token=fixture`)
  assert.equal(storage.signCount(), 1)
  assert.equal((await call(`groups/${group}`, 'owner'))[1].outstanding_cents, await groupTotal(pg))

  const newExpense = uuid(20)
  const a = { id: uuid(21), friendId: friend, baseAmount: '0.08' }
  const b = { id: uuid(22), friendId: friend, baseAmount: '18.56' }
  const payload = { title: 'Dinner', taxPercent: '6.2500', servicePercent: '10.1250', shares: [a, b] }
  const create = `groups/${group}/expenses/${newExpense}`
  assert.equal((await call(create, 'outsider', 'POST', payload))[0], 404)
  assert.equal((await call(create, 'owner', 'POST', { ...payload, shares: [a, { ...b, friendId: strayFriend }] }))[0], 409)
  assert.deepEqual(await reconcile(db, snapshot), imported)
  assert.deepEqual(await call(create, 'owner', 'POST', payload), [201, { id: newExpense, revision: 1 }])
  assert.equal((await call(create, 'owner', 'POST', payload))[0], 409)
  const [pgA, pgB] = await pgCreate(pg, newExpense, [a, b])
  assert.equal((await call(`groups/${group}`, 'owner'))[1].outstanding_cents, await groupTotal(pg))
  assert.equal((await call(`shares/${a.id}/settle`, 'outsider', 'POST'))[0], 404)
  assert.deepEqual(await call(`shares/${a.id}/settle`, 'owner', 'POST'), [200, { applied: true }])
  assert.deepEqual(await call(`shares/${a.id}/settle`, 'owner', 'POST'), [200, { applied: false }])
  await pg.query('SELECT mark_expense_share_paid($1)', [pgA.id])
  const paidAt = await db.prepare('SELECT paid_at FROM expense_shares WHERE id=?').bind(a.id).first('paid_at')

  const edited = [{ ...b, baseAmount: '25.67' }, { ...a, baseAmount: '0.24' }]
  const edit = { ...payload, title: 'Revised', revision: 1, shares: edited }
  assert.equal((await call(`expenses/${newExpense}`, 'outsider', 'PUT', edit))[0], 404)
  assert.deepEqual(await call(`expenses/${newExpense}`, 'owner', 'PUT', edit), [200, { id: newExpense, revision: 2 }])
  assert.equal((await call(`expenses/${newExpense}`, 'owner', 'PUT', edit))[0], 409)
  await pgEdit(pg, newExpense, [{ ...edited[0], id: pgB.id }, { ...edited[1], id: pgA.id }])
  assert.equal((await call(`groups/${group}`, 'owner'))[1].outstanding_cents, await groupTotal(pg))
  assert.equal(await db.prepare('SELECT paid_at FROM expense_shares WHERE id=?').bind(a.id).first('paid_at'), paidAt)
  const { results: d1Shares } = await db.prepare(`SELECT base_cents,tax_cents,service_cents,paid
    FROM expense_shares WHERE expense_id=? ORDER BY source_index`).bind(newExpense).all()
  const pgShares = (await pg.query(`SELECT (base_amount*100)::int AS base_cents,(tax_amount*100)::int AS tax_cents,
    (service_amount*100)::int AS service_cents,paid::int FROM expense_shares WHERE expense_id=$1
    ORDER BY source_index`, [newExpense])).rows
  assert.deepEqual(d1Shares, pgShares)
})
