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
  await db.exec((await load('./phase-two.sql')).replaceAll('\n', ' '))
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

test('full API scopes group data, reconciles receipt writes, and handles expense retries', async t => {
  const pg = await referenceDatabase()
  t.after(() => pg.close())
  const storageObjects = new Map()
  const mf = new Miniflare({
    modules: true, scriptPath: new URL('./worker.mjs', import.meta.url).pathname,
    compatibilityDate: '2026-07-30', d1Databases: ['DB'],
    bindings: { SUPABASE_URL: 'https://fixture.supabase.test', SUPABASE_PUBLISHABLE_KEY: 'fixture' },
    outboundService: async request => {
      const { pathname } = new URL(request.url)
      const token = request.headers.get('Authorization')
      if (pathname === '/auth/v1/user') {
        if (token === 'Bearer expired') return Response.json({}, { status: 401 })
        return Response.json({ id: token === 'Bearer owner' ? owner : outsider })
      }
      if (request.method === 'POST' && pathname.startsWith('/storage/v1/object/sign/')) {
        const path = pathname.replace('/storage/v1/object/sign/', '')
        if (storageObjects.has(path)) return Response.json({ signedURL: `/object/sign/${path}?token=fixture` })
      } else if (request.method === 'POST' && pathname.startsWith('/storage/v1/object/')) {
        const path = pathname.replace('/storage/v1/object/', '')
        if (!storageObjects.has(path)) {
          storageObjects.set(path, Buffer.from(await request.arrayBuffer()))
          return Response.json({}, { status: 200 })
        }
      }
      return Response.json({}, { status: 404 })
    },
  })
  t.after(() => mf.dispose())
  const db = await mf.getD1Database('DB')
  for (const file of ['./schema.sql', './phase-two.sql']) await db.exec((await load(file)).replaceAll('\n',' '))
  await importSnapshot(db, await readPostgresSnapshot(pg))
  async function call(path, { method = 'GET', user = 'owner', body, binary } = {}) {
    const headers = { Authorization: `Bearer ${user}` }
    if (binary) Object.assign(headers, { 'Content-Length': binary.length,
      'Content-Type': path.startsWith('avatars') ? 'image/jpeg' : 'image/png' })
    const r = await mf.dispatchFetch(`http://prototype.test/v1/${path}`, {
      method, headers, body: binary ?? (body === undefined ? undefined : JSON.stringify(body)),
    })
    return [r.status, await r.json()]
  }
  const post = (path, body, user) => call(path, { method: 'POST', user, body })
  const put = (path, body) => call(path, { method: 'PUT', body })
  const patch = (path, body) => call(path, { method: 'PATCH', body })
  const newGroup = uuid(91)
  const newExpense = uuid(92)
  const proof = uuid(93)
  const share = uuid(94)
  const customCategory = uuid(95)
  const photo = uuid(96)
  const createRoute = `groups/${newGroup}/expenses/${newExpense}`
  assert.equal((await call('groups', { user: 'expired' }))[0], 401)
  assert.equal((await call('groups'))[1].length, 1)
  assert.equal((await put(`groups/${newGroup}`, { name: 'New group' }))[0], 201)
  assert.equal((await patch(`groups/${newGroup}`, { name: 'Renamed' }))[0], 200)
  assert.equal((await post('categories', { id: customCategory, name: 'ÉPicerie' }))[0], 201)
  assert(!(await call('categories', { user: 'outsider' }))[1].some(row => row.id === customCategory))
  const [friendStatus, newFriend] = await post(`groups/${newGroup}/friends`, { id: uuid(97), name: 'Émilie' })
  assert.equal(friendStatus, 201)
  assert.equal((await call(`groups/${newGroup}/friends`, { user: 'outsider' }))[1].length, 0)
  const [uploadStatus, file] = await call(`proofs/${newExpense}/upload/${proof}`, {
    method: 'POST', binary: Buffer.from('fixture'),
  })
  assert.equal(uploadStatus, 201)
  assert.equal(storageObjects.get(`expense-proofs/${file.path}`).toString(), 'fixture')
  const request = {
    requestId: uuid(98), title: 'Dinner', categoryId: customCategory, merchant: 'CAFÉ',
    location: { label: 'Pavilion', address: 'Kuala Lumpur', latitude: 3.1, longitude: 101.7 },
    taxPercent: '6.0000', servicePercent: '10.0000',
    shares: [{ id: share, friendId: newFriend.id, description: '晚餐', baseAmount: '10.05' }],
    attachments: [{ id: proof, storage_path: file.path, original_filename: 'proof.png',
      mime_type: 'image/png', size_bytes: 7, ocr_status: 'reviewed', ocr_text: '收据 店铺', extracted_data: { merchant: 'CAFÉ' } }],
  }
  const [createStatus, created] = await post(createRoute, request)
  assert.equal(createStatus, 201)
  assert.deepEqual(await post(createRoute, request), [201, created])
  assert.equal((await post(createRoute, { ...request, title: 'Conflicting retry' }))[0], 409)
  const search = await post(`groups/${newGroup}/search`, { text: '收据', merchant: 'café', location: 'Kuala', hasProof: true,
    categoryId: customCategory })
  assert.equal(search[1][0].location_label, 'Pavilion')
  assert.equal(search[1][0].attachment_count, 1)
  assert.equal((await call(`groups/${newGroup}/shares`))[1].length, 1)
  assert.equal((await call(`groups/${newGroup}/shares`, { user: 'outsider' }))[1].length, 0)
  assert.equal((await call(`attachments/${proof}/link`))[0], 200)
  assert.equal((await call(`attachments/${proof}/link`, { user: 'outsider' }))[0], 404)
  assert.equal((await call(`proofs/${newExpense}/upload/${uuid(100)}`, {
    user: 'outsider', method: 'POST', binary: Buffer.from('fixture'),
  }))[0], 404)
  const edit = { ...request, requestId: uuid(99), revision: 1, title: 'Edited',
    shares: [{ ...request.shares[0], baseAmount: '18.05' }] }
  const [edited, settled] = await Promise.all([
    put(`expenses/${newExpense}`, edit),
    post(`groups/${newGroup}/settle`, { friendName: 'émilie' }),
  ])
  assert.equal(edited[0], 200)
  assert.equal(settled[0], 200)
  assert.deepEqual(await put(`expenses/${newExpense}`, edit), edited)
  const shares = (await call(`expenses/${newExpense}/shares`))[1]
  assert.equal(shares[0].paid, true)
  assert.equal(shares[0].base_amount, 18.05)
  const missingPath = `${owner}/${newExpense}/${uuid(101)}.png`
  assert.equal((await put(`expenses/${newExpense}`, { ...edit, requestId: uuid(102), revision: 2,
    attachments: [{...request.attachments[0], id: uuid(101), storage_path: missingPath}] }))[0], 409)
  assert.equal((await call(`attachments/${proof}/link`))[0], 200)
  assert.equal((await call(`expenses/${newExpense}`))[1].revision, 2)
  const [avatarStatus, avatar] = await call(`avatars/${photo}/upload`, { method: 'POST', binary: Buffer.from('fixture') })
  assert.equal(avatarStatus, 201)
  assert.equal((await patch('profile', { displayName: 'New name', photoPath: avatar.path }))[0], 200)
  assert.equal((await call('profile'))[1].photo_path, avatar.path)
  assert.equal((await call('profile/picture'))[0], 200)
  assert.deepEqual(await call(`expenses/${newExpense}`, { method: 'DELETE', user: 'outsider' }), [200, { deleted: false }])
  assert.equal((await call(`groups/${newGroup}`, { method: 'DELETE' }))[0], 200)
  assert.equal((await call(`attachments/${proof}/link`))[0], 404)
  assert.equal(await db.prepare('SELECT owner_id FROM storage_cleanup WHERE path=?').bind(file.path).first('owner_id'), owner)
  assert(storageObjects.has(`expense-proofs/${file.path}`))
})
