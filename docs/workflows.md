# Workflows

## Bot roles
- **One Finance bot owns the ledger.** It is the only bot that writes to the budget database. Other bots (email triage, chief of staff, etc.) send it facts: "log $X from <account> as a one-off for <payee>", "the user says this charge is Shopping".
- The Finance bot never categorizes a bank transaction on its own. It may suggest a match, and it always asks one transaction at a time, writing the category only after the user picks or types an answer. It never posts, pays or moves money, except a bill the user just approved in the Daily huddle. It never pays a bill marked autopay.

## Showing numbers in chat

When you show balances, totals, or a list of bills, charges or transactions in chat, use an old-style paper receipt whenever you can. Installed bots follow this for those numbers in chat. The weekly snapshot HTML page has its own receipt-formula card (`templates/WEEKLY_SNAPSHOT.md`); leave that card as it is, and do not use it in place of this chat format.

- Put the receipt in a monospace fenced code block.
- First line: a short uppercase title.
- Dashed divider lines.
- Item labels on the left; amounts right-aligned in one column.
- Subtotals and totals sit under a divider.
- Optional notes at the bottom, under a divider.

Example (made-up names and amounts): a transfer check with open bills.

```
   JAN TRANSFER NEEDED, CHECKING ...1111
   ----------------------------------
   Available now             $2,480.60

   Example Property Tax     -$2,650.51
   Example Streaming           -$43.00
   Example Software            -$10.00
   ----------------------------------
   MINIMUM TRANSFER            $222.91

   Example Marina             -$385.00
   Example Wellness           -$190.00
   ----------------------------------
   ALL OPEN BILLS              $797.91
   With cushion             ~$1,000.00
   ----------------------------------
   Not included:
     Fed and state tax (on hold)
     Spending buckets (~$1,125)
```

Example (made-up names and amounts): a morning list of charges.

```
JAN 3
Example Home Loan        1,249.92  posted 1/2
Example Hospital           204.00  pending
Example Electric           149.31  pending  ($29 over $120 est)
--------------------------------
Example Trash               68.00  due 1/5
Example Subscription        15.00  due 1/6
```

## Daily sync (routine, e.g. 6 AM)
1. For each `accounts` row with `connected = true`: pull new transactions through the Finance connector since `last_synced_at` (with a few days of overlap for pending -> posted).
2. Upsert into `transactions` on `(account_id, source, external_id)`. New rows get `review_status = 'needs_review'`. When a pending item posts, update `bank_status` (`pending` -> `posted`), amount and date; that never changes `review_status`. Set `last_synced_at`.
3. If a connection fails, set `status = 'needs_reauth'` and tell the user.
4. Update `settings.balances` with the available balance.
5. Do not match or categorize during sync. Every new row stays `review_status = 'needs_review'` until the user answers in the Daily huddle or a categorizing interview. Bill matching (below) is how to choose a suggested option, not how to write a category.
6. Report only what needs the user: new transactions waiting for review, past-due bills, low balance. Say nothing if nothing changed. Show balances, totals and lists of bills or charges as a chat receipt (Showing numbers in chat).

## Daily huddle (routine, at the time you pick in ONBOARDING step 8)
Formerly "Daily Transaction Review" (same routine, renamed; the old name is an alias). Four parts, in order: transactions, bills, buckets, alerts.

### 1. Transactions
1. **Pull**: sync every `accounts` row with `connected = true` (see Daily sync). Non-connected accounts (cash, CSV-only) are skipped unless the user uploaded a file.
2. **Queue**: the review covers every row in `needs_review_transactions` (review_status `needs_review` or `skipped`), not just today's import, so missed days and earlier skips are included.
3. **Never categorize on your own**: do not set `review_status` to `categorized` or `auto_applied`, and do not write `transaction_allocations`, `expense_type`, `category_id` or any match column, until the user picks or types an answer for that transaction. `auto_applied` is a legacy status left in the schema; do not use it. A strong guess (exactly one unpaid `bill_instances` row matching `payee_hint` and amount within tolerance, or any other close match) is only a suggestion: put it first among the options. It is not applied.
4. **Headline**: say "I found N transactions to review," then show one line per account from `needs_review_by_account` with its count and total (and how many are left over from earlier days) as a chat receipt (Showing numbers in chat). If there are only a few (about 8 or fewer), list every transaction in that receipt (date, description, amount).
5. **Interview one transaction at a time** for every transaction in the queue, including obvious recurring-bill matches. Each question shows the date, account, description and amount, and offers clickable options, best guess first:
   - `Recurring bill: <name>`
   - `One-off bill: <category>`
   - `Budget bucket: <name>` (always include the bucket the charge most likely fits)
   - `Split…` (then ask the parts: target and amount for each, until the parts add up to the total)
   - `Skip for now` (sets `review_status = 'skipped'`; it comes back in the next review)
   - always a custom typed answer (free text, e.g. "transfer to savings" or "refund")
   - for deposits, also offer: `Income: <source>`, `Income: one-off`, `Refund`, `Transfer`
6. **Write** only after the user picks an option or types an answer for that transaction. Skip for now only sets `review_status = 'skipped'` (see above). Any other answer sets `review_status = 'categorized'` and `reviewed_at`, and becomes `transaction_allocations` rows (one row for a single target, several for a split: `target_type` bill / one_off / bucket / debt with the matching id and amount; buckets get `budget_month`). Also set `transactions.expense_type`, `category_id` and the simple link column, mark bills `cleared`, create a `one_off_bills` row when needed, and add bucket amounts to `budget_months.spent`. Transfers and income don't create allocations; they set `matched_transfer` / `matched_income_event`. For an income pick, create or link an `income_events` row with `transaction_id` and `month`. Never set `review_status = 'auto_applied'`.
7. **Income suggestions**: if `income_source_suggestions` has rows, ask "This deposit repeats about every N days at about $X. Add it as an income source?" (name, frequency, account) and, only after a yes, link the past deposits.
8. **Recap**: updated balance for every bucket touched and anything skipped, as a chat receipt when you are showing more than one figure (Showing numbers in chat).
9. `bank_status` (pending/posted) is shown for information only; pending items can be reviewed too.

### 2. Bills due
1. List unpaid `bill_instances` (fixed) and `one_off_bills` with `due_date` before today (overdue), today, or within the next 7 days: payee, amount, due date, overdue first. Show the list as a chat receipt (Showing numbers in chat).
2. **Autopay**: a fixed bill is on autopay when `bill_templates.autopay` is true; a one-off when `one_off_bills.autopay` is true. Say the vendor charges it automatically and that you are watching for the charge to post. Do not offer to pay it. Do not say the user still has to pay it by hand. The draft still leaves the account, so Low balance watch still counts it.
3. **Pay online**, only for bills that are not on autopay. Where to go is `payment_url` on `bill_templates` for a fixed bill, and on `one_off_bills` for a one-off: a URL or a site/portal name the user gave. If `payment_url` is empty, fall back to one `pay: <url>` line in notes (`bill_instances.notes` for that month's fixed bill, `one_off_bills.notes` for a one-off). That notes line is older data. A new place to pay is saved in `payment_url`, and notes are not rewritten. If notes hold more than one `pay:` line, or the line is not a place to pay, ask the user instead of guessing. For each bill with a place to pay, offer "Pay <payee> $<amount> now with your card on file?" Ask per bill. Pay only after the user says yes to that bill; never batch, never pay without a yes, never enter a new card.
   - **No saved steps yet** (`payment_instructions` is empty): work the payment out with the user. Go where `payment_url` says, and ask only what you still need (which saved login, which account). After the payment succeeds, write the steps you actually took, in order, into `payment_instructions` — on `bill_templates` for a fixed bill, on `one_off_bills` for a one-off — and tell the user they are saved for next time.
   - **Steps already saved**: follow them.
   - **A step no longer matches** (a button moved, a new verification step): finish the payment with the user, then update `payment_instructions` and tell the user briefly what changed.
   Record, in order: which password-manager login you used (the item's name only), where you clicked, which account or amount you chose, what you confirmed, and how you knew it went through (confirmation page, confirmation number). Never record a password, PIN, full card number, CVV, one-time code, or security answer in `payment_instructions`, notes, or anywhere else in the ledger. Those stay in the password manager (for example 1Password). After paying, set `status = 'paid'`, `paid_date`, `paid_from`, and confirm "Paid with card on file •••• 1234".
4. Bills that are not on autopay and have no place to pay: remind only.

Example receipt (made-up names and amounts). Offer to pay Example Internet only, and only after a yes for that bill. Example Electric gets no pay offer.

```
BILLS DUE
--------------------------------
Example Internet          $70.00  due 1/18
Example Electric         $140.00  due 1/12  autopay
--------------------------------
Example Electric is on autopay. Watching for it to post.
```

After a first successful payment, saved steps look like this (made-up). Next time, follow them.

```
1. Open https://example.com/pay/internet
2. Sign in with the password-manager item "Example ISP"
3. Open Pay bill
4. Choose the bills account ending 1111 and the amount due
5. Confirm and submit
6. Done when the page says Payment received and shows a confirmation number
```

### 3. Bucket chart
If any bucket's `spent` changed since the last huddle (new allocations), show the summary chart (`templates/bucket-chart.html`, summary view; see Showing buckets).

### 4. Over / near budget
Call out every bucket at 90% or more of plan ("Blow money: $10 left of $120") or over ("Gas is $12.40 over its $160"). If the user asks about one, show its single-bucket chart.

### Stay quiet
If there is nothing to review, no unpaid bill (autopay or not) overdue or due within 7 days, and no bucket over budget, send nothing. An autopay bill in that window is still listed, marked on autopay, with no offer to pay it.

Sample routine prompt: [docs/routines.md](routines.md).

## Low balance watch (routine, every 4 hours during the day)
Checks each checking account so a bill doesn't bounce. Read only: it never moves money or pays anything.
1. **Balance**: current balance per checking account from the Finance connector (balances aren't stored in the ledger).
2. **Window**: today until the next expected deposit into that account (`income_sources.next_expected_date`, else its `due_day`; 35 days if no income is set up).
3. **Coming out before then**:
   - unpaid `bill_instances` and `one_off_bills` due in the window, paid from this account (or with no `paid_from` when it's the bills account), including ones up to 30 days overdue. Autopay bills stay in this list: the vendor still drafts them. The watch JSON includes `autopay` so the alert can label them;
   - "usual" charges learned from transactions: the same payee in at least 2 of the last 3 months, $25 or more, not yet seen this month and not already a bill. Due date = its typical day of month; amount = its median. This catches the $500 insurance that always comes out around the 2nd even if it isn't set up as a bill.
4. **Threshold**: alert when the balance is negative (`negative`), less than the total coming out (`short`), or would end below the cushion after those bills (`below_cushion`, default $100, `settings.low_balance_watch.cushion`). `templates/low_balance_watch.sql` returns all of this as JSON (example: `templates/sample/low-balance-example.json`).
5. **Alert**: name the account balance, each bill with amount and due date, the total, the shortfall and the next deposit. Show that as a chat receipt (Showing numbers in chat). If `autopay` is true, label that bill autopay and do not tell the user to pay it by hand; it still counts toward the total. Offer to suggest a transfer, but don't make it. Example content only (made-up): checking available $420, Example Insurance $500 on Nov 2 (autopay), Example Water ~$48 around Nov 4, $548 total, $128 short until an example paycheck of $1,850 on Nov 6.
6. **No repeats**: the last alert per account is saved in `settings` key `low_balance_watch` (`{"cushion": 100, "alerts": {"<account_id>": {"status": "short", "shortfall": 128, "bills": [...], "at": "..."}}}`). Same status, same or smaller shortfall and no new bill: stay quiet. When it's back to ok, clear the entry and say once that it's in the clear.

## Photo -> one-off bill (documents)
1. The user sends a photo or PDF of a bill or receipt in chat.
2. Grok reads it: payee, amount, due date, account/invoice number (kept to last 4), and what it's for. It never stores card numbers.
3. Grok **confirms** with one question: "Example Dental, $180.00, due 1/25 - save as `One-off bill: Medical`?" with options to fix any field, link it to an existing bill or transaction instead, or cancel.
4. On yes: upload the file to the `bill-documents` bucket at `<yyyy>/<mm>/<uuid>-<file>` and insert the `documents` row (`doc_type`, `sha256`, `ocr_text`). If the sha256 already exists, reuse that row and say so.
5. If the bill shows where to pay (a payment URL or a site name, "pay online at ..."), save that on `payment_url` and tell the user it was saved. Do not also write `pay: <url>` into notes. Leave `payment_instructions` empty. Those steps are written the first time Grok actually pays this bill. Ask whether the vendor will charge this bill automatically, and set `autopay` from the answer. Never write a password, PIN, full card number, CVV, one-time code, or security answer into any column or into `ocr_text`. If the photo or the user includes one, leave it out and say it stays in the password manager (for example 1Password).
6. Create the `one_off_bills` record (or link an existing one, a `bill_instances` row, or a transaction) and set the document's link column. When the photo is a recurring bill, save `payment_url` and `autopay` on `bill_templates`, not on the month's instance. Leave `payment_instructions` empty until a payment is made.
7. Later, to show it, Grok creates a signed URL (valid about 10 minutes) and opens or sends that. Never a public link.

How files get into Storage: the Supabase connector runs SQL but has no Storage upload tool. Use the optional Edge Function in `supabase/functions/bill-documents` (`/upload`, `/signed-url`, protected by a secret you set in Supabase and save in the Grok vault), or upload in the Supabase dashboard (Storage > bill-documents) and let Grok insert the row.

## Bill matching (suggestions only)
Use this only to choose the first clickable option in the interview. Do not write `expense_type`, `category_id`, a match column, `transaction_allocations` or `review_status` until the user picks or types an answer. Never set `review_status = 'auto_applied'` (`auto_applied` is a legacy value left in the schema).

For each transaction still in review, look for a best guess:
1. **Fixed bills**: an unpaid `bill_instances` row this month (or last month if overdue) whose template `payee_hint` matches the start of the description and whose amount is within tolerance (exact for most bills; utilities can vary). If one row matches, offer `Recurring bill: <name>` first.
2. **One-offs**: an unpaid `one_off_bills` row with the same payee and amount. Offer `One-off bill: <category>` first.
3. **Transfers**: the description shows a move between two registered accounts (or a card payment). Offer `Transfer` first.
4. **Income**: a deposit matching an `income_sources` row (account, amount within tolerance, around the expected date). Offer `Income: <source>` first.
5. **Buckets**: a charge that fits one spending bucket. Offer `Budget bucket: <name>`.
6. **Split payments**: one charge that looks like several bills, or a bill plus bucket spending. Offer `Split…`. After the user picks it, ask the parts until they add up to the total.

A guess is never applied on its own, including an exact recurring-bill match. If nothing is close, still ask, with the nearest options first. After the user answers, write as in the Daily huddle **Write** step: set the match columns and `expense_type`, mark a confirmed bill `cleared` with `paid_amount`, `paid_date` and `paid_from`, link or create a `transfers` row for a confirmed transfer, and for a confirmed income pick create or link an `income_events` row and advance `next_expected_date`. For a confirmed split, write `transaction_allocations` and check `allocation_check.unallocated = 0`.

## Categorizing (asking the user, outside the daily huddle)
Same rule as the Daily huddle: never categorize a bank transaction yourself, and never set `auto_applied`.
- Show the full list first as a chat receipt (date, amount, description, account; Showing numbers in chat), then **ask one item at a time** so the user can tap an option or type an answer.
- Each question shows the date, account, description and amount, and offers clickable options, best guess first:
  - `Recurring bill: <bill name>`
  - `One-off bill: <category>` (for example `One-off bill: Medical`)
  - `Budget bucket: <bucket name>` (for example `Budget bucket: Groceries`); include the matching bucket whenever the charge looks like it fits one
  - `Split…`
  - `Skip for now`
  - always a custom typed answer
  - `Transfer` / `Income: <source>` / `Refund` when the row is a deposit
- Write only after the user picks or types an answer: set `review_status = 'categorized'` (or `skipped`), `expense_type`, `category_id`, the link column, and update `budget_months.spent` for buckets.
- If the user picks a bucket that doesn't exist, ask whether to create it (monthly amount and funding account).

## Month rollover (1st of the month)
1. Insert `bill_instances` for every active `bill_templates` row. Leave `autopay`, `payment_url` and `payment_instructions` on the template; do not copy them onto the instance.
2. Insert `budget_months` for every bucket (`planned = monthly_amount`, `spent = 0`).
3. Unpaid one-offs stay visible (the snapshot includes unpaid older ones); set `carried_over_from` when moving one to the new month.
4. Create the planned `transfers` row for funding the spending account.
5. Generate the new month's Budget Plan PDF.

## Showing buckets (charts)
Whenever the user asks to see their buckets, their budget, how a bucket is doing, or "show me my groceries bucket", use the bucket chart template. Never draw a generic bar or pie chart.
1. Run `templates/bucket_chart.sql` through the Supabase connector for the month (`:month` = 'YYYY-MM-01'). It returns one JSON `chart` value: each bucket's `planned` and `spent` (`budget_months` + `spending_budgets`) and every bucket expense for the month (`transaction_allocations` with `target_type = 'bucket'`, joined to `transactions`).
2. Pick the view:
   - **All buckets / "my budget"**: `--view summary`. One card with each bucket's name, "$spent of $planned", a rounded bar and "$X left" or "$X over", plus the month total.
   - **One bucket**: `--view single --bucket "<name>"`. Big "$X left of $Y" (or "$X over the $Y plan"), the bar, then every expense from the 1st to the last day of the month under small grey date headings.
3. Render: save the JSON to a file and run `python3 templates/render_bucket_chart.py chart.json --view summary --out buckets.png`. Then send the PNG. It uses headless Chrome, and Pillow trims the margin if it's installed.
4. Colors: purple #8350f2 when on track, amber at 90% or more used, red when over budget, green for money left overall. White Grok theme with the purple blob.
5. In a Page, use the dashboard Page's bucket section (`templates/dashboard.canvas.tsx`), which shows the same spent / planned / left-or-over numbers.

## Dashboard and PDFs
1. `select public.dashboard_snapshot('YYYY-MM-01');` through the Supabase connector; save the JSON to a file and add `"pulled_at": "YYYY-MM-DD"`.
2. `python3 templates/build_reports.py snapshot.json --config templates/config.json --out ./output`
3. Output: `YYYY-MM.html`, `YYYY-MM-budget-plan.pdf`, `YYYY-MM-where-the-money-went.pdf`. Check the PDFs visually (`pdftoppm -r 60 -png file.pdf page`) before sending.
4. Blank pencil versions: `python3 templates/build_blank.py --config templates/config.json`.
