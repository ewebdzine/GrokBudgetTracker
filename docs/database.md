# Database map

Postgres on Supabase, schema `public`. Built by `supabase/migrations/0001`-`0010` in order.
Money: bills, budgets, debts and allocations are positive; in `transactions`, **negative = money out, positive = money in**.
Months are stored as the first day of the month (`2026-01-01`).

## Security
- RLS is enabled on every table with **no policies** (deny-all), and all grants are revoked from `anon` and `authenticated`. Nothing is reachable through the public REST/GraphQL API or the anon key.
- Views use `security_invoker = true`; `dashboard_snapshot()` is `security invoker` with `search_path = ''` and is not executable by `anon`/`authenticated`.
- The bot works server-side through the Supabase connector (SQL). No API keys are stored anywhere.

## ER diagram
```mermaid
erDiagram
  accounts ||--o{ transactions : "account_id"
  accounts ||--o{ income_sources : "account_id"
  accounts ||--o{ income_events : "account_id"
  accounts ||--o{ spending_budgets : "funded_by"
  accounts ||--o{ bill_instances : "paid_from"
  accounts ||--o{ one_off_bills : "paid_from"
  accounts ||--o{ transfers : "from_account / to_account"
  accounts ||--o{ debts : "account_id"
  income_sources ||--o{ income_events : "source_id"
  transactions ||--o| income_events : "transaction_id"
  one_off_bills ||--o{ documents : "one_off_bill_id"
  bill_instances ||--o{ documents : "bill_instance_id"
  transactions ||--o{ documents : "transaction_id"
  income_events ||--o{ documents : "income_event_id"
  bill_templates ||--o{ bill_instances : "template_id"
  spending_budgets ||--o{ budget_months : "budget_id"
  debts ||--o{ debt_payments : "debt_id"
  categories ||--o{ transactions : "category_id"
  categories ||--o{ bill_templates : "category_id"
  categories ||--o{ spending_budgets : "category_id"
  categories ||--o{ one_off_bills : "category_id"
  categories ||--o{ vendors : "default_category_id"
  vendors ||--o{ vendor_patterns : "vendor_id"
  vendors ||--o{ transactions : "vendor_id"
  vendors ||--o{ bill_templates : "vendor_id"
  vendors ||--o{ one_off_bills : "vendor_id"
  expense_types ||--o{ transactions : "expense_type"
  expense_types ||--o{ categories : "default_expense_type"
  bill_instances ||--o{ transactions : "matched_bill_instance"
  one_off_bills ||--o{ transactions : "matched_one_off"
  spending_budgets ||--o{ transactions : "matched_budget"
  transfers ||--o{ transactions : "matched_transfer"
  income_events ||--o{ transactions : "matched_income_event"
  transactions ||--o{ transaction_allocations : "transaction_id"
  bill_instances ||--o{ transaction_allocations : "bill_instance_id"
  one_off_bills ||--o{ transaction_allocations : "one_off_bill_id"
  spending_budgets ||--o{ transaction_allocations : "spending_budget_id"
  debts ||--o{ transaction_allocations : "debt_id"
```

## Tables

### accounts (0001, extended 0003) - required registry
Every account the tracker knows about. Sync and categorizing are blocked until at least one active row exists (`registered_accounts` view).
| Column | Type | Meaning |
|---|---|---|
| id | text PK | Short stable id you choose, e.g. `chk-bills` |
| name | text | Original display name (kept for compatibility) |
| nickname | text not null | What the bot calls it |
| institution | text not null | Bank / provider name |
| account_type | text not null | `checking`, `savings`, `credit_card`, `venmo`, `paypal`, `cash`, `loan`, `other` |
| last4 | text | Last 4 digits (exactly 4 digits or null) |
| mask, kind | text | Legacy equivalents of last4 / account_type (0001); new code uses the 0003 columns |
| owner_name | text | Account holder |
| plaid_item_id | text | Plaid connection (item) id from the Finance connector |
| plaid_account_id | text unique | Plaid account id |
| connected | boolean | true once linked; requires both Plaid ids |
| connected_at, last_synced_at | timestamptz | When linked / last successful sync |
| status | text | `active`, `needs_reauth`, `disconnected`, `closed` |
| active | boolean | Still tracked |
| funding_role | text | `bills`, `spending`, `savings`, `debt`, `income`, `none` |
| notes, created_at | | |

### income_sources (0001, extended 0007)
Expected income: `id`, `name`, `expected_amount` (per payment), `frequency` (`weekly`, `biweekly`, `semimonthly`, `monthly`, `irregular`), `next_expected_date` (anchor for weekly/biweekly), `due_day` (day of month for monthly), `account_id` -> accounts (where it lands), `active`, `notes`.

### income_events (0001, extended 0007) - the income table
Actual money received: `id` text PK, `transaction_id` -> transactions (the matching deposit; unique), `source_id` -> income_sources (null for one-offs), `month`, `received_date`, `amount`, `account_id`, `plaid_id`, `kind` (`income`, `one_off_income`, `transfer_in`, `refund`), `inferred` (bot guessed the source), `notes`. Refunds are tracked but not counted as income.

### bill_templates (0001, +category_id 0004, +autopay and payment fields 0009, +vendor_id 0010)
Recurring bill definitions: `id`, `name`, `default_amount`, `due_day` or `week` (1-5 when only the week is known), `category` (label), `category_id` -> categories, `payee_hint` (text the bank description starts with, used for matching), `vendor_id` -> vendors (set when the user has confirmed who this bill is), `unverified` (not yet confirmed against a real bill), `active`. `payee_hint` stays the bill-matching hint. The vendor's patterns are a separate suggestion for who the charge is from.

Autopay and how to pay describe the bill itself, so they live here and are not copied onto each month's instance:

| Column | Type | Meaning |
|---|---|---|
| autopay | boolean not null, default false | The vendor charges this bill automatically (autopay / auto-draft). The user does not pay it by hand |
| payment_url | text | Where to pay, as the user said it: a URL or a site/portal name |
| payment_instructions | text | Steps Grok wrote after a successful payment, in order. Empty until that first payment |

The user only says where to go. The first time Grok pays the bill (after a yes), it writes `payment_instructions`: which password-manager login it used (by name only), where it clicked, which account or amount it chose, what it confirmed, and how it knew the payment went through. Later payments follow those steps. If the site changes, Grok updates the steps after that payment. The column must never hold a password, PIN, full card number, CVV, one-time code, or security answer. Those stay in the user's password manager (for example 1Password). A legacy `pay: <url>` line may still sit in `bill_instances.notes`. Migration 0009 copies it into `payment_url` only when every such line for that template is the same single http(s) URL, and it never changes the notes. The huddle uses `payment_url` first, and that notes line only when `payment_url` is empty.

### bill_instances (0001)
One row per bill per month (`unique (template_id, month)`): `id`, `template_id`, `month`, `due_date`, `amount` (planned), `estimated`, `status` (`unpaid` -> `paid` when you pay it -> `cleared` when the bank shows it), `paid_amount`, `paid_date`, `paid_from` -> accounts, `cleared_plaid_id`, `notes`. Autopay, `payment_url` and `payment_instructions` are not stored here; read them from the template. `notes` may still contain an older `pay: <url>` line.

### one_off_bills (0001, +category_id 0004, +autopay and payment fields 0009, +vendor_id 0010)
Irregular bills: `id` text PK (e.g. `dentist-2026-01`), `payee`, `vendor_id` -> vendors, `amount`, `month`, `received_date`, `due_date`, `receipt_path` (photo of the bill), `carried_over_from` (month it rolled from), `status`, `paid_date`, `paid_from` -> accounts, `cleared_plaid_id`, `unverified`, `notes`. Unpaid one-offs from earlier months show in later months. `payee` stays the free-text name on the bill. `vendor_id` is set when the user confirms the vendor.

A one-off has no template, so it has the same three columns: `autopay` (boolean not null, default false), `payment_url` (where to pay) and `payment_instructions` (steps Grok recorded after it paid this bill; empty until then). The same secrecy rule applies: no password, PIN, full card number, CVV, one-time code, or security answer. Migration 0009 copies a single clean `pay: https://...` line from `notes` into `payment_url` and leaves `notes` unchanged. Several links, or a line that is not an http(s) URL, are left for the huddle to ask about.

### spending_budgets (0001, +FK 0003, +category_id 0004)
Buckets: `id`, `name`, `monthly_amount`, `funded_by` -> accounts (which account the money comes from), `sort`, `category_id`.

### budget_months (0001)
Bucket per month (`unique (budget_id, month)`): `planned`, `spent`. `spent` is maintained by the bot from transactions/allocations tagged to the bucket.

### transactions (0001, extended 0004, 0005, 0006, +vendor_id 0010)
Every money movement from any source.
| Column | Type | Meaning |
|---|---|---|
| id | bigint PK | |
| account_id | text not null -> accounts | Which registered account |
| source | text | `plaid`, `venmo`, `paypal`, `csv`, `manual` |
| external_id | text not null | Source's id (Plaid txn id, Venmo/PayPal id, CSV row hash, `manual-<date>-<n>`); `unique (account_id, source, external_id)` is the dedupe key |
| plaid_id | text unique | Plaid transaction id; required when source = plaid |
| date, amount, description | | Negative amount = money out |
| bank_status | text | What the bank/source says: `pending` or `posted` (0006) |
| pending | boolean | Legacy; kept in sync from bank_status by trigger. Don't write it directly |
| review_status | text | Your review: `needs_review` (every import starts here), `categorized` (written only after you pick or type an answer), `auto_applied` (legacy; still allowed by the check constraint, bots must not set it), `skipped` (0006) |
| reviewed_at | timestamptz | When review_status last left needs_review |
| category | text | Free-text display label (legacy) |
| category_id | text -> categories | Structured category |
| expense_type | text -> expense_types | null = not yet categorized |
| matched_bill_instance | bigint -> bill_instances | for `recurring_fixed` |
| matched_one_off | text -> one_off_bills | for `one_off` |
| matched_budget | text -> spending_budgets | for `budget_bucket` |
| matched_transfer | text -> transfers | for `transfer` |
| matched_income_event | text -> income_events | for `income` |
| vendor_id | text -> vendors | Who the user said this charge is from. Null until they confirm. A pattern match does not set it |
| imported_at | timestamptz | |
Check `transactions_expense_link_chk`: `recurring_fixed` needs a bill instance, `one_off` a one-off, `budget_bucket` a bucket.

### transaction_allocations (0005)
Split one transaction across several targets: `transaction_id`, `target_type` (`bill`, `one_off`, `bucket`, `debt`), exactly one of `bill_instance_id` / `one_off_bill_id` / `spending_budget_id` (+ `budget_month`) / `debt_id`, `amount` > 0, `notes`. Checks enforce exactly one target and that it matches `target_type`. Allocations for a transaction should sum to `abs(amount)`; see `allocation_check`.

### documents (0008) - bill photos, receipts, statements
Metadata for files stored in the private Storage bucket `bill-documents` (same Supabase project).
| Column | Type | Meaning |
|---|---|---|
| id | uuid PK | |
| storage_bucket | text | Always `bill-documents` |
| storage_path | text | Object name `<yyyy>/<mm>/<uuid>-<file>` (full: `bill-documents/<yyyy>/<mm>/<uuid>-<file>`); unique |
| file_name, mime_type, size_bytes | | Original name, type, size |
| sha256 | text | Hex hash of the file; unique when set, so the same photo isn't stored twice |
| doc_type | text | `bill_photo`, `receipt`, `statement`, `other` |
| uploaded_at | timestamptz | |
| one_off_bill_id / bill_instance_id / transaction_id / income_event_id | | What it belongs to; **at most one** is set (check constraint) |
| notes, ocr_text | text | Notes; the text Grok read from the image (optional) |
RLS on, no policies, no grants to anon/authenticated. The bucket is private with no storage policies; files are viewed through short-lived signed URLs. `one_off_bills.receipt_path` (0001) is legacy.

### vendors (0010)
The store or biller a charge came from. The display name is what the user calls it. The bank text that identifies it lives in `vendor_patterns`, so one vendor can have several descriptions (`EXAMPLE GROCERY 100` and `EXAMPLE GROCERY #204` are one vendor).

| Column | Type | Meaning |
|---|---|---|
| id | text PK | Short stable id, usually `vendor_slug(name)` (`example-grocery`). The bot appends `-2`, `-3` when that id is taken |
| name | text not null | Display name the user confirmed. Unique ignoring case. Stored trimmed |
| default_category_id | text -> categories | Optional category to suggest later. Categorizing is still one transaction at a time |
| website | text | Optional site or URL the user gave |
| notes | text | Optional reminder. No password, PIN, full card number, CVV, one-time code or security answer |
| active | boolean | False hides the vendor from suggestions. Links already set stay |
| created_at | timestamptz | When the row was created |

### vendor_patterns (0010)
Bank-description patterns for one vendor. `pattern` is always a `vendor_description_key` (lowercase, punctuation folded, trailing store numbers, dates and card digits removed). One pattern string belongs to one vendor.

| Column | Type | Meaning |
|---|---|---|
| id | bigint identity PK | |
| vendor_id | text -> vendors | |
| pattern | text | Canonical description key, at least 2 characters |
| match_kind | text | `exact`: the normalized description equals `pattern`. `prefix`: it equals `pattern`, or continues after a space. A `payee_hint` is stored as `prefix` |
| created_at | timestamptz | |

`EXAMPLE GROCERY #204` and `EXAMPLE GROCERY 01/15` both become `example grocery`. `EXAMPLE POWER AUTOPAY` stays `example power autopay` (words are kept; only trailing numbers, dates and card masks are peeled).

### vendor_description_ignores (0010)
Normalized descriptions the user marked `No vendor`. The review queue and the vendor question skip these. A `vendor_id` already set on a transaction is left as it is.

| Column | Type | Meaning |
|---|---|---|
| description_key | text PK | `vendor_description_key` of the declined description |
| created_at | timestamptz | |
| notes | text | Optional, in the user's words |

### expense_types (0004)
Lookup: `recurring_fixed`, `one_off`, `budget_bucket`, `transfer`, `income`.

### categories (0004)
`id`, `name`, `parent_group` (report grouping), `default_expense_type`, `sort`, `active`. Defaults in `supabase/seed_categories.sql`.

### transfers (0001, +FKs 0003)
Moves between your own accounts: `id`, `month`, `from_account`/`to_account` -> accounts, `amount`, `planned_amount`, `date`, `plaid_id`, `status`, `notes`. Example: funding the spending card each month. Not counted as spending.

### debts / debt_payments (0001, +debts.account_id 0003)
`debts`: `snowball_order` (1 = paid first), `name`, `apr`, `min_payment`, `starting_balance`, `as_of`, `active`, `account_id` (optional link to a credit-card/loan account). `debt_payments`: `debt_id`, `date`, `amount`, `plaid_id`, `notes`. Remaining balance = starting_balance - sum(payments).

### settings (0001)
Key/value JSON: `snowball` -> `{"extra_per_month": 200}`; `balances` -> `{"<account id>": {"available": 0.00, "as_of": "YYYY-MM-DD"}}`.

`vendors_backfill` (0010, written by the bot after the user answers, not by the migration): how to fill vendors on charges that already have none.

```json
{"mode": "backfill", "status": "paused", "asked_at": "2026-12-07T15:00:00Z", "updated_at": "2026-12-07T15:20:00Z", "groups_answered": 4, "transactions_filled": 19}
```

`mode` is `backfill` or `self_heal`. `status` is `in_progress`, `paused` or `done`. Missing key means the choice has not been asked. See [workflows.md](workflows.md) (Vendors).

## Views
- **monthly_summary** (0002): one row per month with `income_expected`, `income_banked`, `other_income`, `fixed_planned`, `fixed_paid`, `fixed_left`, `fixed_left_count`, `one_offs_left`, `one_offs_left_count`, `spending_planned`, `spending_spent`.
- **income** (0007): readable income table over income_events (excluding refunds): `date_received`, `amount`, `source_id`, `source_name`, `kind`, `account_id`, `transaction_id`, `month`, `notes`. Write to `income_events`.
- **monthly_income** (0007): per month and source, `expected` (expected_amount x payments that month by frequency) vs `received`, plus an "Other income" row for one-offs and transfers in.
- **income_source_suggestions** (0007): deposits seen 2+ times in 120 days that aren't linked to income yet, with average amount and days between.
- **registered_accounts** (0003): active accounts; empty = setup not done.
- **needs_review_transactions** (0006, replaces 0004's uncategorized_transactions): every transaction with review_status `needs_review` or `skipped`, oldest first, including backlog from days the review didn't run.
- **needs_review_by_account** (0006): count, total, skipped-before count and oldest date per account; drives the review headline.
- **allocation_check** (0005): split transactions with allocated vs unallocated amount.
- **vendor_spend_by_month** (0010): one row per vendor per month. `spend` is money out as a positive number, `money_in` is refunds and other money in, `net` is money out minus money in. Transfers and income are excluded. Pending charges are included (the same row once it posts). Rows with no `vendor_id` are omitted.
- **vendor_review_groups** (0010): one row per normalized description that still has transactions with no vendor. Columns: `description_key`, `latest_description`, `transactions`, `needs_review`, `first_seen`, `last_seen`, `spend`. Transfers, income and ignored descriptions are omitted. `select * from vendor_review_groups order by transactions desc, spend desc, last_seen desc` is the history-walk order (most frequent, then most spend). One answer covers every transaction in the group.

## Functions
- **income_expected_count(freq, anchor, due_day, month)** (0007): how many payments a source should make in a month.
- **tx_sync_pending()** (0006): trigger function keeping `pending` = (`bank_status` = 'pending').
- **vendor_description_key(description) returns text** (0010): the shared normalizer. Null when the description is blank or only digits.
- **vendor_slug(name) returns text** (0010): id stem for a display name (`Example Grocery` -> `example-grocery`).
- **vendor_suggestions(description)** (0010): read-only guesses. Rows are `vendor_id`, `vendor_name`, `match_kind` (`exact`, `prefix`, `close`, `new`), `pattern`, `sort_rank`. Rank 1 is the best guess. `new` is a title-cased name and only appears when no pattern matched; it is not a vendor row until the user confirms it. `close` is an existing vendor whose name sits on a word boundary inside the key, or the other way around. Writes nothing.
- **assign_vendor_for_description(vendor_id, description, transaction_id default null) returns jsonb** (0010): run only after the user names the vendor for that description. Saves an `exact` pattern when this vendor does not already own that key, and sets `vendor_id` on transactions with the same key and no vendor yet. Does not overwrite a `vendor_id`, and does not change category, `expense_type`, `review_status` or any match column. Skips transfers and income. `transaction_id`, when passed, is the row just answered: it is filled too and reported as `filled_current` rather than `filled_past`. The jsonb includes `ok`, `description_key`, `pattern_added`, `filled_past`, `filled_current`, `net_past`, `listed` (up to 8 earlier rows) and `omitted`. A second call fills 0 rows. `pattern_owned_by_other_vendor` means another vendor already has that key; nothing is changed.
- **ignore_vendor_description(description) returns jsonb** (0010): remember this description is not a vendor. Does not change transactions.
- **dashboard_snapshot(p_month date) returns jsonb** (0002, bills extended 0009, vendors 0010): everything the report templates need for one month: `month`, `summary`, `balances`, `snowball`, `income_sources`, `income_events`, `bills` (instances joined to templates, including `autopay`, `payment_url`, `payment_instructions`, `vendor_id` and `vendor` from the template), `one_offs` (this month + unpaid older; the whole row, so `vendor_id` is included, plus `vendor` name), `budgets`, `transfers`, `transactions` (matched bill/one-off name, plus `vendor_id` and `vendor`), `vendor_spend` (from `vendor_spend_by_month` for that month), `debts` (with paid to date). Report pages show an Autopay marker only. They do not print the URL, the instructions, or a vendor chart. `vendor` and `vendor_spend` are for a chat receipt when someone asks.

## How the pieces work
- **Bills -> instances**: templates are the plan; at month rollover the bot inserts one `bill_instances` row per active template (`amount = default_amount`, `due_date` from `due_day`). Autopay, where to pay, and any steps Grok has recorded stay on the template. Matching a transaction sets `matched_bill_instance` and moves the instance to `cleared`. An autopay bill still goes unpaid -> cleared when the draft posts; the user does not pay it by hand.
- **Transactions -> categories/buckets**: each transaction gets an `expense_type`, a `category_id`, and the matching link. Bucket spends add to `budget_months.spent` for that month. `vendor_id` is separate: it is set only after the user confirms the vendor for that description, then copied onto other rows with the same normalized description and no vendor yet. Categories are not part of that copy.
- **Vendors -> patterns**: a confirmed description becomes an `exact` pattern. A bill's `payee_hint`, when the user confirms the bill, can also be a `prefix` pattern on that vendor. Suggestions use both. The look-back assigns only the exact key the user just confirmed.
- **Transfers**: own-account moves get `expense_type = 'transfer'` and `matched_transfer`, and are excluded from spending totals. Credit-card payments from checking are transfers too (the card purchases are what count).
- **Debts**: payments go in `debt_payments` (or an allocation with `target_type = 'debt'`); the generator simulates snowball (by `snowball_order`) and avalanche (by APR) with `settings.snowball.extra_per_month`.
