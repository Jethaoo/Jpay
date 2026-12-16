# Jpay scan-first refactor plan (agreed 2026-12-16)

Direction: people-first, scan-first. Groups dropped as containers;
saved participant sets become "circles" (Jpay mostly eats with the same gangs).

## Core decisions
- Item-level split is the main flow; Equal and Custom are modes on the same screen.
- Whole receipt lines are assigned to people (no per-unit assignment for now).
- Tax/service/discount/rounding distributed proportionally, cent-exact.
- People are global (one balance per person across everything).
- Circles = saved participant sets for quick selection, not data containers.
- Item assignments stored in attachment extracted_data JSON; no D1 schema change for splits.
- People/circles migration: groups -> circles, friends merge by name,
  expenses keep circle as optional tag, shares/balances unchanged.

## Page 1: Home
- Header: Jpay + month + profile avatar.
- Outstanding hero: total owed to you (drop Active Groups card).
- Primary action: big Scan receipt; secondary: Manual expense, New circle.
  Scan first, pick circle/people at review/save (default last-used circle).
- People who owe you: per-person balance list, tap -> person detail/settle.
- Circles row: quick-start chips/cards with member count + owed in circle.
- Recent expenses across everything, tap -> expense/group context.
- Search only when many people/circles.
- Empty state: scan-first onboarding, first circle created during save.

## Pages to plan next
- Scan + review/assign (items/equal/custom modes)
- Person detail + settle
- Circle detail
- Expense detail/edit
- Manual expense entry
- Profile/settings

## Module: Scan & Split
Screens: Capture -> Scanning -> Review & Assign (Items|Equal|Custom) -> Save.
- Capture: camera primary, gallery secondary; retake; multi-page later.
- Scanning: progress state with receipt thumbnail; cloud first, ML Kit fallback notice.
- Review & Assign header: merchant (editable), date, total; reconciliation banner
  when items+tax+service-discount+rounding != total.
- Participants bar: circle picker (default last-used), people chips incl. Me,
  add person inline. Changing participants keeps existing assignments.
- Items mode: each line qty/name/amount editable; tap people chips per line;
  "assign all to everyone" and "clear" shortcuts; unassigned lines highlighted,
  block save until assigned or marked Me-only.
- Equal mode: participants toggle, per-person amount live.
- Custom mode: amount field per person, remaining-to-allocate indicator,
  must reach zero to save.
- Extras (tax/service/discount/rounding) distributed proportionally to item
  subtotals in Items mode; equally/proportionally in Equal/Custom by share.
  Cent-exact: shares always sum to receipt total.
- Summary footer: per-person totals, your share, Save button.
  Save = expense + shares + proof upload + extraction/assignments JSON,
  one transactional Worker call path as today.
- Category auto-guess from merchant, editable; location optional.
- Failure states: scan fails -> retry / manual entry with photo attached;
  items missing amounts -> editable fields, equal/custom still available.

### Jpay feedback 2026-12-16
- Capture: camera AND gallery as equal options. Real habit: snap a quick
  photo at the table, process later when free. => Add a receipt inbox:
  capture/import now, extraction runs, draft waits on Home with a badge
  ("2 receipts waiting"), tap to resume Review & Assign. Drafts stored
  locally (photo + extraction + partial assignments) until saved/discarded.
- Scanning screen: OK as planned.
- Review/Assign + Summary/Save: OK for now; adjust after real use.
  Assignment interaction (paint vs chips) to confirm during build/use.

## Module: People & Settle
- People list: everyone global, sorted by amount owed desc; zero-balance
  people in a settled section. Search + add person.
- Person detail: total owed hero, unpaid shares grouped by expense
  (merchant, date, circle tag, their items if item-split), paid history,
  circles they belong to.
- Settle: settle all, or select specific expenses; confirm sheet;
  optional payment note/method. Partial payment TBD with Jpay.
- Reminder: generate a friendly summary text to copy/share (WhatsApp etc.)
  listing unpaid expenses and total. No auto-sending.
- Person management: rename, merge duplicates (important after migration),
  archive people with zero balance (never delete history).
- Balances always derived from unpaid shares; payments recorded so
  history shows when/how settled.
- Decision: NO partial payments. Friends pay in full. Settle = per-expense
  or settle-all, shares paid/unpaid as today. No payments table needed;
  paid timestamp + optional note/method on the share is enough.
- People & Settle plan approved by Jpay 2026-12-16.

## Module: Circles
- Circle list: name, member avatars/count, total owed by members in circle,
  last expense. Create/edit/delete (delete keeps expenses + people).
- Circle detail: members, recent expenses tagged with circle, per-member
  owed within circle (view only; real balance is global per person),
  quick actions: Scan with this circle, Manual expense, Edit members.
- Circle picker reused in Scan & Split participants bar and manual entry.
- A person can be in many circles; an expense has at most one circle tag
  (or none for one-offs).
- Migration: existing groups become circles with same name/members;
  expenses keep the tag; friends merge by name into global people.

## Module: Expense Detail & Edit
- Detail page: merchant/title, total, date, category, circle tag, location,
  receipt photo (tap to zoom), items with who shared each, per-person shares
  with paid/unpaid status, your share.
- Actions: Edit details (title/date/category/circle/location/notes),
  Re-assign items / change split mode (reuses Scan & Split screen with
  existing extraction + assignments), Replace/rescan proof, Delete expense.
- Paid-share guard: editing amounts/assignments after someone paid shows a
  warning; paid shares keep their paid status only if amount unchanged,
  otherwise that share returns to unpaid with explicit confirmation.
- Manual expenses (no receipt) show shares + details, no items section.
- Delete: confirm, removes expense + shares + proof from R2, balances update.

## Module: Manual Entry
- Slim form for non-receipt expenses: title, amount, date (today default),
  category, circle picker (last-used default), participants incl. Me.
- Split: Equal | Custom modes reusing Scan & Split components; no Items mode.
- Optional: attach proof photo (can scan it later from expense detail),
  notes + location collapsed under "More".
- Save: same expense+shares path; appears in recent/people/circle views
  identically to scanned expenses.

## Build order (proposed)
1. Data layer: extraction fields (qty/subtotal/tax/service/discount/rounding),
   split-math engine + unit tests, people/circles schema + migration plan.
2. Scan & Split screens incl. receipt inbox drafts.
3. Home (people-first) + People & Settle.
4. Circles, Expense Detail & Edit, Manual Entry.
5. Migration run (groups->circles, friends merge with preview), cleanup
   of group-based screens, rename supabase_* files.
