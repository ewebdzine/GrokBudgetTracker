# Database map

Postgres on Supabase, schema `public`. Built by `supabase/migrations/0001`-`0012` in order.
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
  people ||--o{ transaction_people : "person_id"
  transactions ||--o{ transaction_people : "transaction_id"
  transactions ||--o{ order_items : "transaction_id"
  people ||--o{ order_items : "person_id"
  people ||--o{ christmas_person_budgets : "person_id"
  spending_budgets ||--o{ christmas_person_budgets : "bucket_id"
  people ||--o{ christmas_bucket_people : "person_id"
  spending_budgets ||--o{ christmas_bucket_people : "bucket_id"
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
Buckets: `id`, `name`, `monthly_amount`, `funded_by` -> accounts (which account the money comes from), `sort`, `category_id`. A Christmas bucket created for the season uses `monthly_amount` 0. The season total lives on December's `budget_months.planned`, so later months are not funded for it. A bucket that already had a monthly amount keeps it.

### budget_months (0001)
Bucket per month (`unique (budget_id, month)`): `planned`, `spent`. `spent` is maintained by the bot from transactions/allocations tagged to the bucket.

### transactions (0001, extended 0004, 0005, 0006, +vendor_id 0010)
Every money movement from any source.
| Column | Type | Meaning |
|---|---|---|
| id | bigint PK | |
| account_id | text not null -> accounts | Which registered account |
| source | text | `plaid`, `venmo`, `paypal`, `csv`, `manual`, `x_money`, `robinhood`, `webull`, `browser` |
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
Split one transaction across several targets: `transaction_id`, `target_type` (`bill`, `one_off`, `bucket`, `debt`), exactly one of `bill_instance_id` / `one_off_bill_id` / `spending_budget_id` (+ `budget_month`) / `debt_id`, `amount` > 0, `notes`. Checks enforce exactly one target and that it matches `target_type`. Allocations for a transaction should sum to `abs(amount)`; see `allocation_check`. This table is where the money goes (a bill, a bucket, a debt). Who it was for is `transaction_people` (0011), not a column here. A Christmas charge can be one bucket in this table, or via `matched_budget`, and still be split across several people.

### people (0011)
Someone a purchase can be for. Any transaction can point at people. The review asks automatically only for Christmas spending.

| Column | Type | Meaning |
|---|---|---|
| id | text PK | Short stable id, usually `person_slug(name)` (`jordan-sample`). The bot appends `-2`, `-3` when that id is taken |
| name | text not null | Display name. Unique ignoring case. Stored trimmed |
| relationship | text | Optional, in the user's words (partner, child, friend) |
| notes | text | Optional reminder |
| active | boolean | False hides the person from review options. Splits already saved stay |
| created_at | timestamptz | When the row was created |

Deleting a person who still has `transaction_people` rows is refused. Set `active` to false instead.

### transaction_people (0011)
Who a transaction was for, and how much of it. One row per person per transaction. `amount` is a positive portion of `abs(transactions.amount)`.

When a transaction has any of these rows, the amounts must add up to `abs(transactions.amount)`. That is enforced at commit by a deferred constraint (`enforce_transaction_people_sum`): several inserts in one database transaction can add up together, and a single autocommit insert of one part that is not the whole charge is rejected. `set_transaction_people(transaction_id, splits)` is the call the bot uses. It replaces the whole set in one call, creates a person from a new name in that same call, and rejects a set that does not add up (the new person is rolled back with it). An empty array clears the rows, which means not for anyone specific. One person and no amount means the whole charge.

Zero rows is allowed. The sum is checked at the end of the write, rather than row by row, because a split is several rows and the first row alone is not the whole charge.

These rows do not change `budget_months.spent`. Bucket totals still come from `matched_budget`, `transaction_allocations` and `budget_months`. Adding a person must not insert a second allocation for the same dollars.

### christmas_person_budgets (0011)
Optional amount for one person inside the Christmas bucket for one season year. Primary key `(person_id, season_year, bucket_id)`. `amount` is positive. The row is a slice of that year's Christmas total (`settings.seasons.christmas.<year>.amount`, otherwise December `budget_months.planned`). Saving a row does not change that total. There is no check that the slices fit inside the total. If they add up to more, `christmas_budget_status` sets `over_total` and the bot warns. The total stays put.

### christmas_bucket_people (0011)
Who they are buying for this season, even with no sub-budget. Primary key `(person_id, season_year, bucket_id)`. `save_christmas_bucket_person` adds them. `set_christmas_person_budget` adds them too. `list_christmas_bucket_people(year)` is the clickable list for the who-for question, in name order. "Add another person" is not a row. The bot puts that option last.

A person with no sub-budget row has no amount. Christmas spending assigned to them through `transaction_people` still counts toward the season total, and so does a Christmas charge with no person rows. A person's own `spent` is only their `transaction_people` portions on Christmas charges. `remaining` is `amount - net` when they have a sub-budget, and null when they do not.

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

`seasons` (0011, written by `save_christmas_choice`, not by the migration): one entry per season, and under that one entry per year. Christmas is the only season built now. A later season would be another key next to `christmas`.

```json
{
  "christmas": {
    "2026": {
      "answer": "accepted",
      "asked_at": "2026-11-27T15:00:00Z",
      "amount": 800,
      "bucket_id": "christmas",
      "category_id": "christmas",
      "budget_month": "2026-12-01"
    }
  }
}
```

`answer` is `offered` (the question was asked), `declined`, or `accepted`. `amount` is a whole number of dollars. `amount_skipped: true` means they wanted Christmas tracking and did not name an amount. `kept_existing_monthly_bucket: true` means a Christmas bucket already had a monthly amount, and that amount was left as it is. `christmas_prompt_due(date)` is true only when that date is in the season and this year has none of those three answers. See [workflows.md](workflows.md) (Christmas season).

`connections` (0012, written by `save_connection_choice`, not by the migration): which read-only sources the user picked. A browser entry holds the portal name, an https URL, which vault holds the login, and the steps. It does not hold a password.

```json
{
  "finance": {"status": "connected", "asked_at": "2026-01-02T15:00:00Z"},
  "gmail": {"status": "connected", "asked_at": "2026-01-02T15:05:00Z"},
  "venmo": {"status": "csv", "asked_at": "2026-01-02T15:06:00Z"},
  "browser": [
    {
      "id": "example-credit-union",
      "portal_name": "Example Credit Union",
      "url": "https://example.com/credit-union",
      "status": "taught",
      "schedule": "daily",
      "vault": "grok",
      "skill_name": "example-credit-union-transactions",
      "steps": "Open Activity. Export the CSV. Map date, description, and amount.",
      "account_id": "cu-example"
    }
  ]
}
```

See [CONNECTIONS.md](CONNECTIONS.md).

### order_items (0012)
One merchandise line on a charge. `allocated_amount` is the line after tax, shipping, and discounts are spread in. Lines on one charge sum to `abs(transactions.amount)`. `person_id` is who that line was for, after they answer. `image_url` and `product_url` are https links only. `image_path` is an optional file in the private `bill-documents` bucket. No card number, no credential, no tracking pixel. `transaction_people` is still the money split and is kept in step with these lines. It is not a second copy of the dollars.

### person_purchases (0012)
A view: person, year, item, amount, date, retailer, image and product links, and `christmas_year` when the charge is Christmas spending. Lines with no person are omitted. The shareable dashboard Page reads this. The PDFs do not.

## Views
- **monthly_summary** (0002): one row per month with `income_expected`, `income_banked`, `other_income`, `fixed_planned`, `fixed_paid`, `fixed_left`, `fixed_left_count`, `one_offs_left`, `one_offs_left_count`, `spending_planned`, `spending_spent`.
- **income** (0007): readable income table over income_events (excluding refunds): `date_received`, `amount`, `source_id`, `source_name`, `kind`, `account_id`, `transaction_id`, `month`, `notes`. Write to `income_events`.
- **monthly_income** (0007): per month and source, `expected` (expected_amount x payments that month by frequency) vs `received`, plus an "Other income" row for one-offs and transfers in.
- **income_source_suggestions** (0007): deposits seen 2+ times in 120 days that aren't linked to income yet, with average amount and days between.
- **registered_accounts** (0003): active accounts; empty = setup not done.
- **needs_review_transactions** (0006, replaces 0004's uncategorized_transactions): every transaction with review_status `needs_review` or `skipped`, oldest first, including backlog from days the review didn't run.
- **needs_review_by_account** (0006): count, total, skipped-before count and oldest date per account; drives the review headline.
- **allocation_check** (0005): split transactions with allocated vs unallocated amount. Budget splits (bills, buckets, debts), not people.
- **spend_by_person** (0011): one row per person per month. `spend` is that person's portion of money out. `money_in` is their portion of refunds. `net` is spend minus money in. Transfers and income are excluded. Any transaction with person rows is included, not only Christmas.
- **christmas_transactions** (0011): one row per Christmas charge, with `season_year`. Includes charges that have no person rows.
- **christmas_season_spend** (0011): those charges once per season. This is the Christmas total's spent amount. Person portions are not added on top.
- **christmas_spend_by_person** (0011): person portions for one `season_year`. A charge counts when its date is in that season (the day after Thanksgiving through December 31), or it is drawn against the Christmas bucket with an allocation `budget_month` in December of that year, or it is a January charge matched to that bucket (counted in the year before).
- **christmas_person_status** (0011): spend plus optional sub-budget. `budget` and `remaining` are null when that person has no sub-budget.
- **person_split_check** (0011): person portions versus the transaction amount. Committed rows have `remainder` 0. A transaction with no person rows is omitted.
- **order_lines** (0012): order lines with the charge they belong to. The same `order_key` on more than one transaction is a partial shipment.
- **order_item_check** (0012): allocated line totals versus the charge. Committed rows have `remainder` 0.
- **person_purchases** (0012): person, year, item, amount, date, retailer, image URL, product URL. `christmas_year` is set for Christmas spending. Lines with no person are omitted. The shareable Page reads this. The PDFs do not.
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
- **us_thanksgiving(year) returns date** (0011): the 4th Thursday of November.
- **christmas_season(on_date)** (0011): `season_year`, `thanksgiving`, `starts_on` (the day after Thanksgiving), `ends_on` (December 31), `open`.
- **christmas_prompt_due(on_date) returns boolean** (0011): true when that date is inside the Christmas season and `settings.seasons.christmas.<year>.answer` is not `offered`, `declined` or `accepted`.
- **season_christmas_ids()** (0011): the Christmas `bucket_id` and `category_id` from the latest year that recorded them. Both default to `christmas`.
- **person_slug(name) returns text** (0011): id stem (`Jordan Sample` -> `jordan-sample`).
- **set_transaction_people(transaction_id, splits jsonb) returns jsonb** (0011): replace who a transaction is for. Each element is `{person_id}` or `{name, relationship, notes}` plus `amount`. Amounts must sum to `abs(transaction amount)`. `[]` clears the split. One person and no amount uses the whole charge. Does not change category, vendor, allocations or `budget_months.spent`.
- **transaction_is_christmas(transaction_id) returns boolean** (0011): true when the row is categorized as Christmas or drawn against the Christmas bucket. Transfers and income are excluded. The review asks from the user's pick before the row is written; this function is for rows already saved and for the season views.
- **save_christmas_choice(answer, on_date, amount default null, funded_by default null, amount_skipped default false) returns jsonb** (0011): save this year's answer. `accepted` with a positive whole-dollar amount creates the Christmas category if needed and a spending bucket with `monthly_amount` 0, and sets December `budget_months.planned` to that amount (spent is left as it is). An existing bucket whose `monthly_amount` is not 0 is not changed (`kept_existing_monthly_bucket`). Declining does not delete a bucket. `offered` does not downgrade an answer already saved for that year.
- **christmas_year_total(year) returns numeric** (0011): the season total. Person sub-budgets are not included.
- **christmas_budget_status(year, person_id default null) returns jsonb** (0011): `planned`, `spent`, `remaining` for the total, plus `sub_budgets`, `unassigned` (total minus sub-budgets, negative when they are over), and `over_total`. When `person_id` is set, `person` has that person's `budget`, `spent`, and `remaining` (`remaining` null when `has_budget` is false).
- **set_christmas_person_budget(on_date, amount, person_id, name, relationship, clear) returns jsonb** (0011): upsert one sub-budget for the season year of `on_date`. Does not change the total. Returns `warning` when `over_total` is true, and still saves. `p_clear` or a null amount removes that person's row.
- **save_christmas_bucket_person(on_date, name, person_id, relationship, amount) returns jsonb** (0011): put someone on this year's Christmas list. A null amount saves them with no sub-budget. A positive amount also sets the sub-budget and does not change the total.
- **list_christmas_bucket_people(year)** (0011): active people on that list, name order, with budget, spent, and remaining.
- **looks_like_shopping(description, vendor_name) returns boolean** (0011): true for Amazon, Walmart, Target, department stores, online retailers, and gift shops. The huddle uses it only to choose the Christmas question. It writes nothing.
- **note_christmas_sub_budgets(on_date, status) returns jsonb** (0011): set `sub_budgets` on that year to `offered`, `declined`, or `done`.
- **christmas_sub_budgets_due(on_date) returns boolean** (0011): true when that year has an accepted total and `sub_budgets` is not yet offered, declined, or done.
- **christmas_last_year(on_date) returns jsonb** (0011): read-only prior season. `has_last_year`, `planned`, `spent`, `remaining`, and `people` (each name, sub-budget, spent). Writes nothing.
- **copy_christmas_from_last_year(on_date) returns jsonb** (0011): inserts this season's total, people, and sub-budgets as new rows from the previous season. Does not update or delete the previous season. If this season already has people, it does not overwrite them.
- **remove_christmas_bucket_person(on_date, person_id) returns jsonb** (0011): removes that person from this season's list and their sub-budget for this season only.
- **enforce_transaction_people_sum()** (0011): deferred trigger function behind the sum rule.
- **order_lookup_merchant(description) returns text** (0012): `amazon`, `walmart`, `target`, or `shop` from the bank description. Null otherwise. A hint for order lookup, not a category.
- **save_order_items(...)** (0012): replace the lines on one charge. Spreads tax, shipping, and discounts in proportion to item prices and rounds to the cent. Stores image and product URLs and refuses a tracking pixel. Does not write `transaction_people`.
- **assign_order_item_people(transaction_id, assignments) returns jsonb** (0012): set who each line is for, then write `transaction_people` from the line amounts so they match the charge. A mix of a person and "not for anyone" is rejected.
- **save_connection_choice(source, status, detail) returns jsonb** (0012): record one source under `settings.connections`. Refuses a password, PIN, card number, or one-time code.
- **dashboard_snapshot(p_month date) returns jsonb** (0002, bills extended 0009, vendors 0010, Christmas 0011, purchases 0012): everything the report templates need for one month, plus `person_purchases` (every saved line, so the Page can filter by year). The monthly PDFs ignore `person_purchases`. `christmas_by_person` and `christmas_budget` stay as in 0011.

## How the pieces work
- **Bills -> instances**: templates are the plan; at month rollover the bot inserts one `bill_instances` row per active template (`amount = default_amount`, `due_date` from `due_day`). Autopay, where to pay, and any steps Grok has recorded stay on the template. Matching a transaction sets `matched_bill_instance` and moves the instance to `cleared`. An autopay bill still goes unpaid -> cleared when the draft posts; the user does not pay it by hand.
- **Transactions -> categories/buckets**: each transaction gets an `expense_type`, a `category_id`, and the matching link. Bucket spends add to `budget_months.spent` for that month, once. `vendor_id` is separate: it is set only after the user confirms the vendor for that description, then copied onto other rows with the same normalized description and no vendor yet. Categories are not part of that copy. Person rows are separate again: they do not add to `budget_months.spent`.
- **Christmas bucket**: `monthly_amount` is 0. December of that season holds `planned` = the whole-dollar amount they named. Other months do not get a $0 row for it. A bucket that already had a non-zero monthly amount keeps that amount and the usual rollover. The set-aside formula is unchanged. It reads `planned` and `spent` the same way it always has.
- **Vendors -> patterns**: a confirmed description becomes an `exact` pattern. A bill's `payee_hint`, when the user confirms the bill, can also be a `prefix` pattern on that vendor. Suggestions use both. The look-back assigns only the exact key the user just confirmed.
- **Transfers**: own-account moves get `expense_type = 'transfer'` and `matched_transfer`, and are excluded from spending totals. Credit-card payments from checking are transfers too (the card purchases are what count).
- **Debts**: payments go in `debt_payments` (or an allocation with `target_type = 'debt'`); the generator simulates snowball (by `snowball_order`) and avalanche (by APR) with `settings.snowball.extra_per_month`.
