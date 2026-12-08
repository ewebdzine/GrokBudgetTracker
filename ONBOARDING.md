# Onboarding

Go step by step. The bot should explain each step in plain language and wait for your OK before it changes anything.

## 1. Supabase account and project
1. Create a free Supabase account at [supabase.com/dashboard/sign-up](https://supabase.com/dashboard/sign-up). Most people will need to create a new account. If you already have **GitHub** or **ChatGPT**, you can use **Continue with GitHub** / **Continue with ChatGPT** and skip making a password; otherwise use the email and password form (any email, including Gmail, works). Supabase does not offer Google sign-in. Skip **Continue with SSO** unless your employer's IT has set up single sign-on with Supabase.
2. Create one project. Pick a region near you and save the database password in your password manager (the bot does not need it).
3. Free-plan caveats: no automatic backups, projects pause after about a week with no activity, two active free projects per account. Consider Pro if you rely on it daily (check Supabase's current pricing).

## 2. Connect the Supabase connector
In Grok Bot, add the Supabase connector and sign in **with the same Supabase account you just created** (same GitHub, ChatGPT or email login), otherwise Grok won't see your project. Ask the bot: *"List my Supabase projects."* Confirm it shows the project you just made. Tell the bot that project is the budget ledger.

## 3. Apply migrations in order
Ask: *"Apply GrokBudgetTracker migration 0001 to my budget project. Explain it first."* Repeat for 0002 through 0011. Migration 0008 creates the private `bill-documents` Storage bucket and the `documents` table, so bill photos and receipts stay in your project too. Migration 0009 adds `autopay`, `payment_url` and `payment_instructions` on recurring bill templates and on one-off bills. Migration 0010 adds vendors: a display name, the bank-description patterns that identify a vendor, and an optional link from transactions, recurring bills and one-off bills. Migration 0011 adds people (who a purchase was for) and the pieces for a once-a-year Christmas spending offer. It does not create a Christmas bucket and it does not assign anyone to existing charges. Each file is applied as its own migration with the same name. Afterwards ask the bot to run Supabase's security advisor; the only expected notice is "RLS enabled, no policy" (intentional: deny-all).

## 4. Categories (Grok-led interview)
`supabase/seed_categories.sql` preloads a standard category list: the core set (housing, utilities, insurance, groceries, fuel, dining out, medical, transfers, income ...) plus **common optional categories** taken from widely used budget templates (YNAB, Ramsey, 50/30/20 lists): childcare, kids activities, pets and vet, personal care, clothing, health/pharmacy, fitness, phone, car payment, parking/transit, household supplies, lawn and garden, HOA, home improvement, charitable giving, holidays, Christmas, travel, hobbies, fun money, emergency fund, retirement, education savings, annual fees, work expenses, miscellaneous.

The bot runs this as an interview; you don't edit SQL:
1. **Show the full list first**, grouped by `parent_group` (Housing & Loan, Utilities, Insurance, Spending, One-off, Kids, Savings / Investing, Transfers, Income, ...), each with its type (recurring bill, budget bucket, one-off).
2. **Ask one category at a time**, as a question with options `Keep`, `Drop`, `Rename…` and a typed answer. It can go a group at a time ("Keep all of Utilities?") when you'd rather move fast. The optional categories are shown as suggestions.
3. **Ask whether you want to add your own**: for each one, name, group, and type (`Recurring bill`, `Budget bucket` or `One-off bill`). Repeat until you say done.
4. **Confirm**: it shows the final kept/added list, then loads the seed and saves your choices (dropped ones are set `active = false`, so they can come back later).

## 4b. Bill photos (optional)
To let Grok save photos you send, deploy the Edge Function in `supabase/functions/bill-documents` (Supabase CLI: `supabase functions deploy bill-documents`), set a secret with `supabase secrets set UPLOAD_SECRET=<random>`, and save that secret in the Grok vault when Grok asks. Without it, you can upload files yourself in the Supabase dashboard (Storage > bill-documents) and tell Grok which bill they belong to.

## 5. Register and connect your bank accounts (required)
The bot will not sync or categorize until at least one account is registered (`select * from registered_accounts`).

**5a. Register each account.** For every checking, savings or credit-card account you want tracked, tell the bot:
- a short id (for example `chk-bills`, `card-spend`, `cc-payoff`),
- nickname, institution, type (`checking`, `savings`, `credit_card`, `venmo`, `paypal`, `cash`, `loan`, `other`), last 4 digits, owner name,
- funding role: `bills` (pays fixed bills), `spending` (funds budget buckets), `savings`, `debt` (a card or loan you are paying off), `income` (where deposits land), or `none`.

The bot inserts one `accounts` row per account with `connected = false`.

**5b. Connect each bank through the Finance connector.** Grok Bot's Finance connector uses Plaid for bank links. Use the Finance connector's connect prompt in Grok Bot to link each institution. You sign in to your bank in Plaid's own window; never give the bot your bank password.

**5c. Verify the connection.** Ask: *"List my connected finance accounts."* The bot calls the Finance connector's list-connections and list-accounts tools and shows each account's name, type and last 4 (mask). For each one, it proposes the matching `accounts` row by **last 4 and nickname** and asks you to confirm. Anything it can't match, it asks you about rather than guessing.

**5d. Record the Plaid ids.** For each confirmed match the bot updates the row: `plaid_item_id` (the connection), `plaid_account_id`, `connected = true`, `connected_at = now()`, `status = 'active'`. The table enforces that a connected account has both Plaid ids.

**5e. Run a test sync.** Ask: *"Do a test sync of <nickname> for the last 7 days, but don't save anything yet."* The bot pulls transactions through the Finance connector and shows a few rows with dates and amounts so you can compare them to your bank's app. When they match, say "save it": rows go into `transactions` with `account_id`, `source = 'plaid'` and `external_id` (the Plaid transaction id, also kept in `plaid_id`) as the dedupe key, and the bot sets `last_synced_at`. Every imported row starts as `review_status = 'needs_review'`; the bank's pending/posted state is stored separately in `bank_status`.

**5f. Banks that won't connect.** If an institution isn't available or keeps failing:
- keep the account with `connected = false` and `status = 'disconnected'`;
- **manual entry**: tell the bot each transaction ("$42.10 at the hardware store on the 3rd from card-spend"); it saves it with `source = 'manual'` and an `external_id` like `manual-<date>-<n>`;
- **CSV**: download a CSV from your bank's website and send it to the bot; it maps the columns (date, description, amount), shows you a preview, and imports with `source = 'csv'` and `external_id` = a hash of the row, so re-imports don't duplicate.
- **Venmo / PayPal / cash**: register them as accounts of type `venmo`, `paypal` or `cash`. Import their activity by CSV export or manual entry with `source = 'venmo'` / `'paypal'` (use their transaction id as `external_id`) or `'manual'` for cash.
If a connection later needs re-login, the bot sets `status = 'needs_reauth'` and tells you.

**5g. Vendors on imported history.** A brand-new ledger has no past charges, so skip this. If a saved sync or a CSV import left transactions with no vendor (`vendor_review_groups` has rows) and `settings` has no `vendors_backfill` key, ask once, with the clickable options `Backfill now` and `Let it self-heal`, then save the answer. How the walk and the self-heal work: [docs/workflows.md](docs/workflows.md) (Vendors). Do not ask again.

## 6. Income, bills, buckets and debts (Grok-led interview)
The bot asks **one question at a time** (a choice widget with a typed answer). Options are labeled `Recurring bill: <category>` or `Budget bucket: <name>` so it's clear what each entry becomes.
1. **Settings**: your snowball extra per month (can be $0). Balances fill in from the first sync.
2. **Income sources** (fills `income_sources`), one at a time: name, amount per payment, frequency (`weekly`, `biweekly`, `semimonthly`, `monthly`, `irregular`), next expected date (or day of month), and which account it lands in. "Any more income?" until you say no.
3. **Fixed / recurring bills**, one at a time: name, amount, due day (or week of the month if it varies), category (`Recurring bill: Utilities`, `Recurring bill: Insurance`, ...), and which registered account pays it. It also asks for a word from the bank description so it can suggest that bill first when a charge looks like it, or offers to learn it from the first payment it sees. Suggesting is not categorizing: the bot still waits for you to pick or type an answer before it writes the category. When you say save, the bill name becomes a vendor (or links to one you already have), and the bank word you confirmed is saved as `payee_hint` and as a prefix pattern on that vendor. Then it asks whether the vendor charges this bill automatically (autopay / auto-draft). If you pay it online yourself, it asks only where to go: the payment page URL or the site/portal name, saved as `payment_url`. `payment_instructions` stays empty until the first time the bot pays that bill after you say yes; then it records the steps it took, for next time.
4. **One-off bills you already have**, one at a time, until you say there are no more. Payee, amount, due date, category, whether that vendor will charge it automatically, and where to pay online if you do (a URL or a site name). When you say save, the payee you confirmed is linked to a vendor (created if it is new). A bank-description pattern is added only when you also confirmed a description. The steps are filled in later, the first time the bot pays it. No password, PIN, full card number, CVV, one-time code, or security answer goes in the ledger. Skip this if you have none yet. A photo later follows Photo -> one-off bill in [docs/workflows.md](docs/workflows.md).
5. **Budget buckets**, one at a time: which bucket (`Budget bucket: Groceries`, `Budget bucket: Fuel`, ... from the categories you kept), monthly amount, and the funding account.
5b. **People (optional).** Ask once: "Want to add people now, such as family members or gift recipients? You can skip. Christmas spending will ask who a purchase was for." If yes, one person at a time: name, and a relationship or note if you want one saved. Stop when you say done. Nothing is required. People can be added later, one at a time, the same way.
6. **Debts**, one at a time: name, current balance, APR, minimum payment, the linked account if it's a card or loan, then the snowball order (smallest balance first by default).
7. **Summary and confirm**: before saving anything, it shows a summary (income total, each bill with due day, paying account, whether it is autopay, and whether a payment link was saved, one-offs the same way, buckets with totals, people you added, debts in snowball order, and what's left over each month). You can fix any line, then say "save". It writes `income_sources`, `bill_templates`, `one_off_bills`, `spending_budgets`, `people`, `debts` and `settings`, and creates this month's `bill_instances` and `budget_months` rows. Autopay and payment fields stay on the template, not on the instance.

## 7. Reports: Page, PDF or both
Grok asks one question with three options:
- `Interactive Page` (default): a Grok Bot Page with this month's dashboard, refreshed in place each month ([templates/DASHBOARD.md](templates/DASHBOARD.md)), plus an optional Monthly Budget calendar Page ([templates/MONTHLY_CALENDAR.md](templates/MONTHLY_CALENDAR.md));
- `Printable PDF`: the Monthly Budget Plan and Where the Money Went PDFs;
- `Both`.
It saves the answer in `settings` as key `reports`, for example `{"page": true, "pdf": false}`. If PDFs are on, copy `templates/config.example.json` to `templates/config.json` and set labels and the bills/spending account ids. You can change this any time ("send me PDFs too").

## 8. Daily huddle and other routines
Pick the time you want your **Daily huddle** each morning (for example 7:00 AM). (Older installs call it the Daily Transaction Review; same routine.) Each morning it reviews new transactions one at a time and never categorizes one on its own: each question shows the date, account, description and amount, with clickable options (best guess first) and a custom typed answer. It also suggests the vendor once per description (best guess first, or a new-vendor guess). After you answer, earlier charges with that same description and no vendor are filled in, and categories on those older rows are left as they are. It lists bills overdue or due in the next 7 days. Autopay bills are marked on autopay, with no offer to pay them. For the others it offers to pay ones that have a `payment_url` (or an older `pay: <url>` line in notes), only after your yes per bill. The first time it pays one, it saves the steps it took; later mornings it follows those steps. It shows the bucket chart when buckets changed, and calls out buckets over or near budget. After Thanksgiving it offers once to track Christmas spending. If you say yes, it asks once for a whole-dollar amount and saves a Christmas bucket (the amount sits on December; other months are not funded for it). It then offers once to give people their own amounts inside that total, one person at a time. Those amounts do not raise the total. If they add up to more than the total, it warns you and still saves. When a charge is Christmas spending, it asks who it was for before it writes anything, then shows that person's spent and remaining amounts and the Christmas total. On other charges it assigns a person only if you say so. Balances, totals and those lists in chat use an old-style paper receipt (docs/workflows.md, "Showing numbers in chat"). It stays quiet when there is nothing to report. The bot creates a routine from the sample prompt in [docs/routines.md](docs/routines.md). How it works: [docs/workflows.md#daily-huddle](docs/workflows.md). The transaction review covers every `needs_review` (and previously skipped) transaction, including backlog from days it didn't run, with a count per account. Optionally add the month-rollover and month-end report routines from the same file.

## 8b. Low balance watch (optional)
Grok asks: "Want me to watch your checking balance?" If yes, it creates the **Low balance watch** routine from [docs/routines.md](docs/routines.md#low-balance-watch), every 4 hours during the day (suggested 8 AM, 12 PM, 4 PM, 8 PM; pick your own), and asks for a cushion (default $100, saved in `settings` key `low_balance_watch`). It alerts you only when a checking account is negative, or doesn't have enough for the bills due before your next deposit (including charges you usually pay around this time of month), naming the bills, the shortfall and your next deposit. How it works: [docs/workflows.md](docs/workflows.md#low-balance-watch-routine-every-4-hours-during-the-day).

## 9. Version and update check
The bot reads `VERSION` from the repo and saves "GrokBudgetTracker installed version: X.Y.Z" in its memory. It then creates a monthly routine named **GrokBudgetTracker update check** (default the 1st of the month at 9:00 AM; pick any time) using the prompt in [docs/routines.md](docs/routines.md#grokbudgettracker-update-check). It only messages you when a new version is out, tells you what's new, and asks before changing anything. Details: [docs/updates.md](docs/updates.md).
