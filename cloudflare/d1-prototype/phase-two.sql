CREATE INDEX IF NOT EXISTS shares_by_friend ON expense_shares(friend_id, paid);
CREATE TABLE IF NOT EXISTS mutation_receipts (
  owner_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  id TEXT NOT NULL,
  operation TEXT NOT NULL,
  fingerprint TEXT NOT NULL,
  response TEXT NOT NULL CHECK (json_valid(response)),
  created_at TEXT NOT NULL,
  PRIMARY KEY (owner_id, id)
) STRICT;

CREATE TABLE IF NOT EXISTS storage_cleanup (
  bucket TEXT NOT NULL CHECK (bucket IN ('expense-proofs', 'profile-pictures')),
  path TEXT NOT NULL,
  owner_id TEXT NOT NULL,
  eligible_at TEXT NOT NULL,
  lease_until TEXT,
  PRIMARY KEY (bucket, path)
) STRICT;
CREATE INDEX IF NOT EXISTS storage_cleanup_owner ON storage_cleanup(owner_id, eligible_at);
