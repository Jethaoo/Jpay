# Jpay D1 Phase 1 prototype

Run the isolated rehearsal from the repository root with Node.js 24.

```sh
npm ci --prefix cloudflare/d1-prototype
npm test --prefix cloudflare/d1-prototype
```

The rehearsal applies Jpay’s PostgreSQL migrations to a local PGlite instance with minimal Auth and Storage fixtures. Miniflare runs the Worker using its D1 binding. The test imports the same seven-table snapshot twice, compares rows and derived totals, and exercises expense creation, editing and share settlement. It also checks account isolation, invalid tokens, a rollback on invalid share references, an edit conflict, duplicate submission and the owner-only receipt signing flow. The Auth and Storage responses in the rehearsal are fixtures.

The Worker requires a D1 binding named `DB` and `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` bindings. It verifies sessions through the configured Supabase Auth service and uses the same user session to request a private receipt link. Configure staging with a separate Auth/Storage test project before validating real sign-in and object access end to end.

| Method | Route | Prototype behavior |
| --- | --- | --- |
| GET | `/v1/groups/{groupId}` | Group name and current unpaid balance in cents |
| POST | `/v1/groups/{groupId}/expenses/{expenseId}` | Create an expense with a client-provided UUID |
| PUT | `/v1/expenses/{expenseId}` | Edit an expense using the returned revision |
| POST | `/v1/shares/{shareId}/settle` | Mark one share paid and report whether it changed |
| GET | `/v1/attachments/{attachmentId}/link` | Get a short-lived link for an owned, imported proof |

Expense drafts use decimal strings for `baseAmount`, `taxPercent`, and `servicePercent`. Each share supplies a UUID and an existing friend UUID in the group. The write endpoints cover the reference money flow using the default category. The prototype's 100-share request cap applies to its API only.

`snapshot.mjs` contains the read, import and reconciliation functions. Use an authorized Postgres connection in a consistent read-only transaction for a later rehearsal with real rows. Point the importer at an empty staging target. It skips duplicate IDs and reports differences against the source, so retrying the same snapshot is safe. Treat a mismatch as a failed import gate. Keep snapshot files and credentials outside this repository.

Flutter wiring, full mutation and search coverage, hosted test identities, and the production freeze and rollback rehearsal belong to later milestones.
