# Jpay

Jpay is a scan-first Flutter app for splitting bills with friends and
tracking who owes you what. Snap a receipt, assign each dish to whoever
ordered it, and balances roll up per person across all your circles —
the same gangs you always eat with.

<p align="center">
  <img src="assets/branding/jpay_app_icon_1024.png" alt="Jpay app icon" width="160">
</p>

## Features

- **Scan & split**: photograph or import a receipt; a Cloudflare Workers AI
  vision model extracts merchant, date, items with quantities, tax, service
  charge, discount, rounding, and total as structured JSON
- **Item-level assignment**: pick a person, tap their dishes; shared dishes
  and per-unit quantities (2x the same food ordered by two friends) split
  exactly, with tax/service/discount spread proportionally to each
  person's food and cent-exact reconciliation to the receipt total
- **Snap for later**: capture now, split when free — a local receipt inbox
  keeps drafts with partial assignment state
- Equal and custom-amount split modes on the same screen
- **People-first balances**: one balance per person across all circles,
  with unpaid expenses, what they had, paid history, settle all or
  selected (friends pay in full; no partial payments), and a copyable
  reminder message
- **Circles**: saved participant shortcuts (the old groups), with members,
  expenses, outstanding totals, and an Add expense button that starts in
  that circle
- Expense detail with receipt photo, items with assignees, shares with
  paid status, edit details, and delete
- Manual expense entry for no-receipt spending (Equal | Custom), with
  friends added in place
- Light and dark appearance
- Email and password authentication with Cloudflare Workers + D1 sessions
  (one-time setup codes for new accounts)
- Private receipt proof in Cloudflare R2 with short-lived signed URLs
- Profile display name and private profile-picture storage
- iOS-inspired OLED dark theme with graphite surfaces and system-blue actions

## Tech stack

- Flutter, Dart, and Material 3
- Cloudflare Workers (auth + D1 API; receipt extraction on Workers AI)
- Cloudflare D1 database (people, circles, expenses, shares; sync triggers
  keep people/circles consistent with group-based writes)
- Cloudflare R2 private file storage
- Google Fonts, Image Picker, and Connectivity Plus

## Project structure

```text
lib/
|-- app_theme.dart                       # Shared dark theme and palette
|-- backend/
|   |-- backend_models.dart              # Records, drafts, receipt extraction
|   |-- d1_jpay_repository.dart          # Cloudflare Worker API client
|   |-- jpay_repository.dart             # Repository interface
|   `-- split_engine.dart                # Cent-exact Items/Equal/Custom math
|-- services/
|   |-- jpay_auth_service.dart           # Cloudflare session auth
|   |-- receipt_scanner.dart             # Cloud-first scan, ML Kit fallback
|   `-- cloud_receipt_scanner.dart       # Receipt Worker client
|-- main.dart                            # Entry point
|-- jpay_app.dart                        # Authentication and app shell
|-- home_screen.dart                     # People-first home, circles, recent
|-- circle_detail_screen.dart            # Circle members, totals, history
|-- scan_split_screen.dart               # Scan, receipt inbox, review & split
|-- receipt_inbox.dart                   # Local snap-for-later drafts
|-- people.dart                          # Per-person balance aggregation
|-- person_detail_screen.dart            # Settle all/selected, reminders
|-- expense_detail_screen.dart           # Receipt, items, shares, edit/delete
|-- manual_entry_screen.dart             # No-receipt expense entry
|-- profile_screen.dart                  # Settings, account, appearance
`-- widgets/                             # Shared UI pieces

docs/
|-- scan-first-refactor-plan.md          # Refactor plan and phase record
`-- people-circles-schema.md             # People/circles schema + migration

supabase/                                # Schema and migration records
tools/migration/                         # Secure migration utilities
```

## Requirements

- Flutter 3.50 or newer (CI uses 3.50.2). The Android build uses AGP 9.3.1
  and Gradle 9.5.0, which need JDK 21 or newer (Android Studio's bundled
  JDK works)
- Android Studio or another Flutter-compatible editor
- Access to the Jpay Cloudflare Workers (D1 API + receipt extraction)

Check the local setup:

```powershell
flutter doctor
flutter --version
```

## Run locally

Install dependencies and pass the Worker origins at compile time
(or keep them in a local, gitignored defines file and use
`--dart-define-from-file`):

```powershell
flutter pub get
flutter run `
  --dart-define=JPAY_D1_API_URL=https://jpay-production.example.workers.dev `
  --dart-define=RECEIPT_API_URL=https://receipt-vision.example.workers.dev `
  --dart-define=RECEIPT_API_TOKEN=REPLACE_ME
```

Sign-in uses the account password set on the Cloudflare side (at least
12 characters). Accounts without a password yet use the one-time setup
code issued for them via "Have a setup code?" on the login screen.

To target a specific device:

```powershell
flutter devices
flutter run -d <device-id> --dart-define-from-file=Jpay-release.defines.json
```

Never put a database password, service-role key, or user password in the
Flutter application. One known exception: `RECEIPT_API_TOKEN` (the receipt
Worker's `APP_TOKEN`) is compiled into the APK and can be extracted from it,
so keep release APKs private until the receipt Worker checks the user's
session instead. Defines files (`*.defines.json`) are git-ignored.

## Quality checks

```powershell
flutter analyze --no-fatal-infos
flutter test
```

GitHub Actions runs the same two checks on every pull request and on
pushes to `main` (`.github/workflows/flutter-ci.yml`). Info-level notices
(such as the Flutter 3.47+ `material.dart` deprecation) don't fail the
build; errors and warnings do.

## Build Android APK

```powershell
flutter build apk --release --dart-define-from-file=Jpay-release.defines.json
```

Output: `build/app/outputs/flutter-apk/app-release.apk`

The current release configuration uses the debug signing key for local
installation and testing. Before Google Play distribution, configure a private
upload keystore in `android/app/build.gradle.kts`.

## Data access model

- Users can read and update only their own profile.
- Users can create and access only groups they own; the Worker enforces
  ownership on every D1 query.
- Friends, expenses, and shares inherit access from the parent group owner.
- Expense creation, editing, settlement, and deletion run as transactional
  D1 batches in the Worker.
- Profile and expense proof images live in a private R2 bucket scoped to
  the owner; only short-lived signed URLs are shown in the app.
- Receipt extraction runs in a Cloudflare Worker (Workers AI vision model):
  the receipt photo is sent to it. If the Worker can't be reached, the
  phone reads the receipt on-device with ML Kit instead. The app stores the
  reviewed structured result, including item assignments, with the
  expense proof.

## Backend migration history

The final Firebase snapshot was imported and reconciled on 2026-07-28, first
to Supabase and then to Cloudflare Workers + D1 + R2 (cutover December 2026).
The app now signs in against the Cloudflare Worker; Supabase is no longer in
the app path. The `supabase/` folder is kept as migration history.

See [supabase/README.md](supabase/README.md) and
[supabase/migration-report.md](supabase/migration-report.md) for the schema,
aggregate reconciliation results, and remaining safeguards.

In December 2026 the app was refactored scan-first (phases 1-5): split
engine, scan/inbox/assignment UI, people-first home and settlement,
manual entry and expense detail, and an additive D1 migration to
`people` / `circles` / `circle_members` with balances verified identical
before and after. See
[docs/scan-first-refactor-plan.md](docs/scan-first-refactor-plan.md) and
[docs/people-circles-schema.md](docs/people-circles-schema.md).
