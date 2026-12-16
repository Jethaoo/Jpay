CREATE TABLE profiles (
  id TEXT PRIMARY KEY NOT NULL,
  firebase_uid TEXT UNIQUE,
  display_name TEXT NOT NULL DEFAULT '',
  photo_path TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
) STRICT;

CREATE TABLE groups (
  id TEXT PRIMARY KEY NOT NULL,
  firebase_id TEXT UNIQUE,
  owner_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
) STRICT;
CREATE UNIQUE INDEX groups_owner_name ON groups(owner_id, lower(trim(name)));

CREATE TABLE group_friends (
  id TEXT PRIMARY KEY NOT NULL,
  firebase_id TEXT,
  group_id TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  normalized_name TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  UNIQUE(group_id, firebase_id),
  UNIQUE(group_id, normalized_name)
) STRICT;

CREATE TABLE expense_categories (
  id TEXT PRIMARY KEY NOT NULL,
  owner_id TEXT REFERENCES profiles(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  normalized_name TEXT NOT NULL,
  icon_name TEXT NOT NULL,
  is_active INTEGER NOT NULL CHECK (is_active IN (0, 1)),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
) STRICT;
CREATE UNIQUE INDEX categories_owner_name ON expense_categories(owner_id, normalized_name);
CREATE UNIQUE INDEX categories_preset_name ON expense_categories(normalized_name) WHERE owner_id IS NULL;

CREATE TABLE expenses (
  id TEXT PRIMARY KEY NOT NULL,
  firebase_id TEXT,
  group_id TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 160),
  tax_percent_units INTEGER NOT NULL CHECK (tax_percent_units BETWEEN 0 AND 99999999),
  service_percent_units INTEGER NOT NULL CHECK (service_percent_units BETWEEN 0 AND 99999999),
  expense_date TEXT NOT NULL,
  merchant TEXT NOT NULL DEFAULT '',
  notes TEXT NOT NULL DEFAULT '',
  category_id TEXT NOT NULL REFERENCES expense_categories(id),
  category_name TEXT NOT NULL,
  receipt_total_cents INTEGER CHECK (receipt_total_cents BETWEEN 1 AND 999999999999),
  location_label TEXT NOT NULL DEFAULT '',
  location_address TEXT NOT NULL DEFAULT '',
  latitude REAL CHECK (latitude BETWEEN -90 AND 90),
  longitude REAL CHECK (longitude BETWEEN -180 AND 180),
  osm_type TEXT,
  osm_id TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  revision INTEGER NOT NULL DEFAULT 1,
  mutation_token TEXT,
  UNIQUE(group_id, firebase_id),
  CHECK ((latitude IS NULL) = (longitude IS NULL))
) STRICT;
CREATE INDEX expenses_group_date ON expenses(group_id, expense_date DESC, id);

CREATE TABLE expense_shares (
  id TEXT PRIMARY KEY NOT NULL,
  expense_id TEXT NOT NULL REFERENCES expenses(id) ON DELETE CASCADE,
  source_index INTEGER NOT NULL CHECK (source_index >= 0),
  friend_id TEXT REFERENCES group_friends(id) ON DELETE SET NULL,
  friend_name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  base_cents INTEGER NOT NULL CHECK (base_cents BETWEEN 1 AND 999999999999),
  tax_cents INTEGER NOT NULL CHECK (tax_cents BETWEEN 0 AND 999999999999),
  service_cents INTEGER NOT NULL CHECK (service_cents BETWEEN 0 AND 999999999999),
  paid INTEGER NOT NULL DEFAULT 0 CHECK (paid IN (0, 1)),
  paid_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  CHECK (base_cents + tax_cents + service_cents <= 999999999999),
  CHECK ((paid = 1) = (paid_at IS NOT NULL)),
  UNIQUE(expense_id, source_index)
) STRICT;

CREATE TABLE expense_attachments (
  id TEXT PRIMARY KEY NOT NULL,
  expense_id TEXT NOT NULL REFERENCES expenses(id) ON DELETE CASCADE,
  storage_path TEXT NOT NULL UNIQUE,
  original_filename TEXT NOT NULL,
  mime_type TEXT NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png', 'image/webp')),
  size_bytes INTEGER NOT NULL CHECK (size_bytes BETWEEN 1 AND 10485760),
  sort_order INTEGER NOT NULL CHECK (sort_order BETWEEN 0 AND 4),
  ocr_status TEXT NOT NULL CHECK (ocr_status IN ('not_scanned', 'processing', 'reviewed', 'failed')),
  ocr_text TEXT NOT NULL,
  extracted_data TEXT NOT NULL CHECK (json_valid(extracted_data)),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  UNIQUE(expense_id, sort_order)
) STRICT;
