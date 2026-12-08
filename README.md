# GrokBudgetTracker

A personal **budget + debt-snowball tracker** that runs inside **Grok Bot**, with a free **Supabase** Postgres database as the ledger. It is a template: fork it, apply the migrations to your own Supabase project, register your bank accounts, and let a Grok Bot "Finance" bot keep the books by chat.

> Sample data in this repo is fake. Never commit your own ledger rows, account numbers, balances or keys.

## Features
- **Account registry (required)** - every tracked checking, savings, credit-card, Venmo, PayPal or cash account is a row in `accounts` with nickname, institution, type, last 4, owner, Plaid connection status and a funding role (bills / spending / debt ...).
- **Fixed bills** - `bill_templates` define recurring bills, including whether the vendor bills them automatically (`autopay`) and where to pay (`payment_url`). Each month gets `bill_instances` (unpaid -> paid -> cleared). The first time Grok pays a bill, it records the steps in `payment_instructions` for next time. Those fields stay on the template.
- **One-off bills** - irregular bills (`one_off_bills`), with the same autopay and payment fields, and carry-over to the next month. Saved steps name which password-manager login was used. They never hold a password, PIN, full card number, CVV, one-time code, or security answer.
- **Bill photos and receipts** - send a photo; Grok reads it, confirms, stores the file in your private Supabase Storage bucket and links it (`documents`).
- **Spending buckets** - monthly budgets (`spending_budgets` + `budget_months`) such as Groceries, Fuel, Dining out, Shopping. Ask "show me my buckets" or "show me my groceries bucket" and Grok replies with a bucket chart ([examples](docs/images/buckets/)).
- **Expense types** - every transaction is labeled `recurring_fixed`, `one_off`, `budget_bucket`, `transfer` or `income`, and linked to the bill, one-off or bucket it belongs to.
- **Vendors** - a store or biller (`vendors`) with the bank-description patterns that identify it, so the same place under different description strings is one vendor. Each transaction can link to a vendor. During review Grok suggests the vendor (best guess first) and writes it only after you answer, then fills in older charges with that same description. Spend by vendor is a month view. On upgrade, you choose once whether to walk existing charges or let them fill in as new ones arrive.
- **People** - family members or gift recipients (`people`). A transaction can be for one person, or split across several, and the parts have to add up to the charge. You can assign a person on any transaction. During the Christmas season, a shopping charge is asked about Christmas before it is categorized.
- **Order items** - for Amazon, Walmart, Target, and Shop orders, Grok looks up the lines (Gmail, then Shop, then the retailer site in the browser only after a yes) and shows shopping product cards. Tax, shipping and discounts are spread across the items so the lines match the charge to the cent. `transaction_people` stays the money split and is kept in step with those lines. The shareable dashboard Page lists them by person, with a Gift list view that hides prices. The monthly PDFs do not.
- **Connections** - banks, cards, loans and brokerage through the Finance connector (Plaid, read-only); PayPal; X Money (balance and transactions); Robinhood and Webull; Shop; Gmail for order emails. Venmo and Cash App have no connector: CSV, or a browser portal whose login stays in the vault. See [docs/CONNECTIONS.md](docs/CONNECTIONS.md). GrokBudgetTracker does not move money, except a Daily huddle bill payment after a yes.
- **Christmas season** - after Thanksgiving, Grok offers once to track Christmas spending. You name a whole-dollar amount, once. The Christmas bucket holds that amount in December. Other months are not funded for it. If you say no, it does not ask again until next year. The next year starts from last year's total, people, and what was spent: keep it, edit it, or start fresh, and last year is left as it was. You can then set up the people you're buying for, one at a time, with an optional amount inside that total. Those amounts do not raise it. If they add up to more than the total, Grok warns you and still saves. During the season, a shopping charge is a Yes/No select for the Christmas bucket, and is not categorized until you answer. Who it's for is a multi-select: one person gets the charge, and two or more people is the split.
- **Categories template** - a default category list (`supabase/seed_categories.sql`) you can edit.
- **Income** - expected sources and actual deposits (`income_sources`, `income_events`); refunds are tracked but not counted as income.
- **Transfers** - planned and actual moves between your own accounts (for example funding the spending card).
- **Debt snowball** - `debts` + `debt_payments`; the report generator simulates snowball and avalanche payoff dates.
- **Any transaction source** - one `transactions` table for Plaid bank/card feeds, Venmo, PayPal, CSV imports and manual entry (`source` + `external_id`).
- **Split payments** - `transaction_allocations` splits one transaction across bills, one-offs, budget buckets and debts. `transaction_people` splits the same charge across people without counting it twice in a bucket.
- **Daily huddle** (formerly Daily Transaction Review) - every morning the bot pulls new transactions and asks about every one, one at a time, with clickable options and a custom typed answer (it may suggest a match, including the vendor, and writes the category and vendor only after you pick or type). One vendor answer also fills in older charges with the same description, without changing their categories. After Thanksgiving it offers once to track Christmas spending, and when a charge is Christmas it asks who it was for before it writes anything. It lists bills overdue or due in the next 7 days. Autopay bills are marked on autopay and are not offered for payment. Other bills with a place to pay (or an older `pay: <url>` note) can be paid with the card on file, only after your yes for that bill. The first time, Grok writes down the steps it took; later mornings it follows them. It shows the bucket chart when buckets changed and calls out any bucket over or near budget. Balances, totals and lists of bills or charges in chat use an old-style paper receipt. Quiet when there is nothing to report.
- **Low balance watch** - every 4 hours during the day the bot checks each checking balance against the bills due before your next deposit (plus charges you usually pay around this time of month) and alerts you if you'd come up short, go below a cushion or are negative, naming the bills, shortfall and next deposit. Autopay bills still count, because the vendor drafts them, and are labeled autopay. Quiet otherwise, no repeat alerts ([templates/low_balance_watch.sql](templates/low_balance_watch.sql)).
- **Daily bank sync** - the bot pulls new transactions from the Finance (Plaid-based) connector and leaves every one for you to categorize, one at a time. It never categorizes a transaction on its own.
- **Monthly dashboard and PDFs** - `templates/build_reports.py` renders an HTML dashboard, a *Monthly Budget Plan* PDF and a *Where the Money Went* PDF from one JSON snapshot. `templates/build_blank.py` prints blank fill-in-by-pencil versions.

## What you get
**Interactive dashboard Page (default).** A shareable Grok Bot Page refreshed each month: headline metrics, bills with status, bucket bars, income expected vs received, the needs-review queue per account, the debt snowball, and a People section (item cards, Christmas sub-budget versus spent, filters by person and year, and a Gift list toggle that hides prices). Switchable views. Send the Page itself when someone should see it. See [docs/images/dashboard-page.md](docs/images/dashboard-page.md) and [templates/DASHBOARD.md](templates/DASHBOARD.md).

**Monthly Budget calendar Page.** A calendar of the month with a month switch: income and bills on the day they land (paid on the paid date, unpaid on the due date), daily bucket spend, a weekly In / Out / Running column that shades red when the month runs negative, an undated strip, and summary tables. See [templates/MONTHLY_CALENDAR.md](templates/MONTHLY_CALENDAR.md).

**Printable PDFs (optional).** Rendered from the same month's data (fake sample shown):

| Monthly Budget Plan | Where the Money Went |
|---|---|
| ![Monthly Budget Plan](docs/images/2026-01-budget-plan.png) | ![Where the Money Went](docs/images/2026-01-where-the-money-went.png) |

Blank fill-in versions: [plan](docs/images/monthly-budget-plan-blank.png), [where the money went](docs/images/where-the-money-went-blank.png).

## How it works inside Grok Bot
```
Finance connector (Plaid) --daily--> Finance bot --SQL via Supabase connector--> Supabase (this schema)
                                          |                                          |
                         asks you one item at a time                 dashboard_snapshot(month) JSON
                                                                                     |
                                                            templates/build_reports.py -> HTML + PDFs
```
- One **Finance bot** owns the ledger. Other bots send it facts ("log this as a one-off") instead of writing to the database themselves.
- The database has **row-level security on with no policies**, and `anon`/`authenticated` have no grants, so nothing is reachable through the public API. The bot reaches it server-side through the Supabase connector. **No keys go in this repo or in any file.**

## Setup
Full walkthrough: [ONBOARDING.md](ONBOARDING.md). Short version:
1. **Create a free Supabase account** at [supabase.com/dashboard/sign-up](https://supabase.com/dashboard/sign-up) and **create one project** (free plan: 500 MB, no automatic backups, pauses after about a week idle; check current pricing for Pro).
2. **Connect the Supabase connector** in Grok Bot and confirm the bot can list your project.
3. **Apply the migrations in order** (`supabase/migrations/0001` -> `0012`). Have the bot explain each one and wait for your OK before running it.
4. **Load the category template**: `supabase/seed_categories.sql` (edit first if you want).
5. **Register your bank accounts** (required): one `accounts` row per account; then connect each one through the Finance connector and record its Plaid ids. See ONBOARDING step 5.
6. **Seed settings**: `settings` rows `snowball` (`{"extra_per_month": 0}`) and `balances` (`{"<account id>": {"available": 0}}`).
7. Add your **income sources, bill templates, spending buckets and debts** by chat.
8. Optional: try everything with fake data first (`supabase/seed_example.sql` on a scratch project).
9. Copy `templates/config.example.json` to `templates/config.json` and set your labels and account ids.

## Daily-use prompts
See [prompts/daily-use.md](prompts/daily-use.md). Examples:
- "Sync my checking and review new transactions with me, one at a time."
- "How much did I spend at each vendor this month?"
- "Who did I buy Christmas gifts for?"
- "What's left to pay this month?"
- "Log a one-off: dentist $180 due the 25th. The vendor does not auto-charge it. Pay at https://example.com/pay/dental."
- "Set up a Shopping bucket, $100 a month, from my spending card."
- "Build this month's dashboard and PDFs."
- "When is the snowball done if I add $100 a month?"

## Updates
The installed version is in `VERSION`. At setup the bot records it and adds a monthly **GrokBudgetTracker update check** routine: when a new version is out it tells you what's new in plain words and asks before applying anything (migrations one at a time, only after your OK; your data is never touched). Quiet when there's nothing new. See [docs/updates.md](docs/updates.md).

## Portability
Everything is in **your own Supabase project**: every table (accounts, transactions, bills, buckets, income, debts, categories, vendors, people, settings) and every file (bill photos, receipts, statements in the private `bill-documents` Storage bucket, indexed by the `documents` table). Grok holds no copy of its own. To leave Grok, or move to another tool, any time:
- **Data**: `pg_dump` your project (Supabase dashboard > Database > connection string), or use the dashboard's backup/export.
- **Files**: download the `bill-documents` bucket (Supabase dashboard Storage, or the Supabase CLI / storage API). The `documents.storage_path` column tells you which file belongs to which bill or transaction.
The schema is plain Postgres and documented in [docs/database.md](docs/database.md).

## Repo map
| Path | What |
|---|---|
| `ONBOARDING.md` | Step-by-step setup, including connecting each bank |
| `docs/CONNECTIONS.md` | Every read-only source, and browser portals whose logins stay in the vault |
| `docs/database.md` | Every table, view and function, with an ER diagram |
| `docs/workflows.md` | Daily sync, transaction interview, chat receipts, month rollover, reports, bot roles |
| `supabase/migrations/` | Numbered SQL migrations (schema only, no data) |
| `supabase/seed_categories.sql` | Default category list (no amounts) |
| `supabase/seed_example.sql` | Fake sample data |
| `supabase/functions/bill-documents` | Optional Edge Function to upload documents and make signed URLs |
| `templates/` | Report generators, config, sample snapshot and rendered sample output |
| `prompts/` | Finance bot setup prompt, daily-use prompts, and the browser-portal teach-once prompt |
| `docs/routines.md` | Daily huddle and other routine prompts |
| `docs/updates.md` | How the bot checks for and applies updates |
| `VERSION` | Current release (semver) |
| `CHANGELOG.md` | History |

No license has been chosen yet.
