# People & Circles schema + migration design

Phase 1 of the scan-first refactor (see `scan-first-refactor-plan.md`).
This document designs the data layer only; no production D1 changes are
made in phase 1. The migration itself runs in phase 5, after the new
screens exist, with a preview approved by Jpay before anything changes.

## Current schema (verified in production D1, 2026-12-16)

- `groups(id, firebase_id, owner_id, name, created_at, updated_at)`
- `group_friends(id, firebase_id, group_id, name, normalized_name, ...)`
  — friends are scoped to a group; the same person in two groups is two rows.
- `expenses(id, firebase_id, group_id, title, tax_percent_units,
  service_percent_units, expense_date, merchant, notes, category_id,
  category_name, receipt_total_cents, location_*, ..., revision,
  mutation_token)` — ownership is implied through the group.
- `expense_shares(id, expense_id, source_index, friend_id, friend_name,
  description, base_cents, tax_cents, service_cents, paid, paid_at, ...)`
  — money already stored as integer cents; paid is a boolean + timestamp.
- `expense_attachments(...)` with `extracted_data` JSON for receipt scans.
- `profiles`, `expense_categories`, `jpay_accounts`, `jpay_sessions`,
  `mutation_receipts`, `storage_cleanup`.

## Target schema (additive)

```sql
CREATE TABLE people (
  id TEXT PRIMARY KEY,
  owner_id TEXT NOT NULL,
  name TEXT NOT NULL,
  normalized_name TEXT NOT NULL,
  archived_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE UNIQUE INDEX people_owner_name
  ON people(owner_id, normalized_name) WHERE archived_at IS NULL;

CREATE TABLE circles (
  id TEXT PRIMARY KEY,          -- reuses the old group id during migration
  owner_id TEXT NOT NULL,
  name TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE circle_members (
  circle_id TEXT NOT NULL,
  person_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (circle_id, person_id)
);

ALTER TABLE expenses ADD COLUMN owner_id TEXT;
ALTER TABLE expenses ADD COLUMN circle_id TEXT;   -- nullable: one-offs
ALTER TABLE expense_shares ADD COLUMN person_id TEXT;
```

Notes:
- Balances stay derived: a person's balance is the sum of unpaid
  `base_cents + tax_cents + service_cents` over shares with their
  `person_id`. No partial payments (decided 2026-12-16), so `paid` +
  `paid_at` remain sufficient; an optional `paid_note` column can be
  added if settle notes prove useful.
- Item assignments live in the attachment's `extracted_data` JSON
  (`item_assignments: [{item_index, participant_ids}]`, participant ids
  are people ids, plus the sentinel `me` for the owner). No new table.
- `friend_id`/`friend_name` on shares stay during transition as a
  historical record; new writes fill `person_id` + `friend_name`.

## Worker API additions

- `GET/POST /v1/people`, `PATCH /v1/people/:id` (rename/archive),
  `POST /v1/people/merge` (from_id -> into_id, rewrites shares/members).
- `GET /v1/people/:id` — balance, unpaid shares by expense, paid history.
- `POST /v1/people/:id/settle` — settle all or selected expense ids.
- `GET/POST /v1/circles`, `PATCH/DELETE /v1/circles/:id`,
  `PUT /v1/circles/:id/members`.
- `GET /v1/expenses/recent` — cross-circle recent expenses for Home.
- Expense create/update accept `circle_id` + shares with `person_id`;
  group endpoints keep working until the app switch completes.

All endpoints enforce `owner_id = session account` like today.

## Migration (phase 5, preview first)

1. Export/backup the production D1 database.
2. Create the new tables/columns (additive only; old app keeps working).
3. Backfill people: one row per `(owner_id, normalized_name)` across all
   `group_friends`. **Preview the merge list for Jpay's approval first** —
   same normalized name in different groups is assumed to be the same
   person, which must be confirmed, not assumed silently.
4. Circles: copy `groups` rows keeping ids; `circle_members` from
   `group_friends` mapped through the people backfill.
5. Expenses: `owner_id` + `circle_id` from their group.
   Shares: `person_id` from `friend_id` mapping; shares whose friend row
   is missing get a person created from `friend_name`.
6. Verify: per-person unpaid totals before vs after must match the old
   per-group totals summed; expense/share counts unchanged.
7. Ship app screens on the new API; keep group endpoints one release,
   then remove group tables/endpoints in a final cleanup.

Rollback: until step 7's cleanup, the old tables are untouched and the
old app version keeps working against them.

## Phase 5 migration — executed 2026-12-17

Approved by Jpay after merge preview. Backup exported first (all tables,
counts verified: 4 groups, 16 friends, 63 expenses, 176 shares,
19 attachments).

Result:
- `people` 15 rows (16 friend rows; Jun Xiang merged across TARUMT + 6'HA),
  `circles` 4 (ids reuse group ids), `circle_members` 16.
- All 63 expenses backfilled with `owner_id` + `circle_id`;
  all 176 shares backfilled with `person_id`; zero missing.
- Balances verified identical before/after: unpaid total RM167.65,
  per-person amounts unchanged.
- Sync triggers keep new tables consistent with worker writes until the
  Worker API moves to people/circles natively:
  `trg_groups_circle_ins/upd/del`, `trg_friends_people_ins/del`,
  `trg_expenses_circle_ins`, `trg_shares_person_ins`.
  Verified with a temporary group/friend/expense/share, then cleaned up;
  counts returned to 15/4/63/176 and RM167.65.
- Old tables untouched; app continues on groups API while presenting
  people-first UI. Worker source is not in this repo, so native
  people/circles endpoints are deferred until that source is available;
  triggers prevent drift in the meantime.
