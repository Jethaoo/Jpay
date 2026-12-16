# Jpay D1 staging

Jpay’s D1 data layer runs behind a Cloudflare Worker. A Flutter staging build opts in through a separate HTTPS origin. With no D1 origin, Flutter continues to use its Supabase repository.

```sh
flutter run \
  --dart-define=JPAY_D1_API_URL=https://YOUR-STAGING-WORKER.workers.dev \
  --dart-define=SUPABASE_URL=https://YOUR-STAGING-PROJECT.supabase.co \
  --dart-define=SUPABASE_PUBLISHABLE_KEY=YOUR-STAGING-PUBLISHABLE-KEY
```

Bind D1 as `DB`, and configure the same staging Supabase URL and publishable key on the Worker. Apply `schema.sql` on new databases, then `phase-two.sql`. An existing Phase 1 database needs only `phase-two.sql`. Keep the private `expense-proofs` and `profile-pictures` buckets and their UUID-folder policies. Seed the preset categories from an authorized snapshot or the existing checked-in presets before exercising expense creation in an empty database.

## Rehearsal

```sh
npm ci --prefix cloudflare/d1-prototype
npm test --prefix cloudflare/d1-prototype
flutter test test/d1_jpay_repository_test.dart
```

The API tests run the checked-in Postgres logic against synthetic fixtures and compare its money results with the Worker on Miniflare D1. They also cover category and group isolation, paid-state preservation during concurrent edits, lost-response retry, proof ownership, OCR and location search, and deferred cleanup. The Flutter repository tests cover session refresh, retry payload stability, and stream refresh after writes and resume.

`snapshot.mjs` reads, imports, and reconciles the seven application tables. Read the source using an authorized Postgres connection in a consistent read-only transaction. Import into an isolated target and stop if reconciliation reports a difference. Repeat-import verifies the same snapshot without overwriting existing rows. Keep snapshots and auth credentials out of Git.

## Operational behavior

- Foreground Flutter subscriptions refresh immediately on local writes and on resume, and poll every 30 seconds for changes from another device. Group details fetch only that group’s shares.
- Edits use the revision the editor opened. A stale edit returns a conflict. Expense mutation IDs allow an identical request to be replayed after a transport failure. Single-share settlement returns whether it changed the share. Repeating a bulk settlement pays only shares still outstanding.
- The Worker verifies every session with Supabase, applies owner scope to D1 reads and writes, and forwards the owner session for Storage operations. It registers uploads before creating files, creates versioned proof and avatar paths, and keeps file deletion separate from the authoritative D1 write. Unattached uploads remain in the cleanup queue.
- Keep `STORAGE_CLEANUP_ENABLED` unset through staging and the cutover rollback window. After that window, enabling it lets authenticated profile requests drain eligible objects for that owner in small, retryable batches. Signed URLs are time-limited, so a URL signed before removal can still resolve while its object is retained.
- Removing an Auth user does not cascade to D1. For an approved account deletion, disable the account and revoke sessions first. Reconcile its D1 references and pending files, delete its Storage objects through the Supabase admin path where authorized, and delete its D1 profile and owner-scoped cleanup entries. The profile deletion cascades through owned application tables. Verify zero remaining records and objects for that account before marking deletion complete. This operator procedure needs a production rehearsal in Phase 3.

Phase 3 covers the imported-data rehearsal, old-APK compatibility and write freeze, and rollback. Use an isolated test account and synthetic data on this staging backend.
