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

Vendor fill-in, spend-by-vendor, and a split across people use this same receipt. Examples are under Vendors and People.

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
Formerly "Daily Transaction Review" (same routine, renamed; the old name is an alias). The Christmas offer, when it is due, comes first. Then four parts, in order: transactions, bills, buckets, alerts.

### Seasonal offer
If `select christmas_prompt_due(current_date)` is true, offer once, before the transaction questions. When you send the offer, save it: `select save_christmas_choice('offered', current_date)`. That is the one ask for this season. The next huddle does not repeat it.

First read `christmas_last_year(current_date)`. When `has_last_year` is true, start from that year. Show the receipt (Starting from last year, below) before they choose. Options: `Keep last year`, `Edit them`, `Start fresh`, and `Not this year`, plus a typed answer.

- **Not this year**: `select save_christmas_choice('declined', current_date)`. Do not ask again until next season. Do not delete a Christmas bucket or last year's rows.
- **Keep last year**: `select copy_christmas_from_last_year(current_date)`. That writes new rows for this year and leaves last year as it was. Do not ask them to set up people again.
- **Edit them**: copy first, the same call, then change this year's copy one person at a time (change an amount, remove a person, add a person). Last year's rows stay. When they are done, stop. The copy already marked the people list done.
- **Start fresh**: do not copy people or sub-budgets. Ask once for a new whole-dollar total and save `accepted` with that amount. Then ask whether to set up people, as in a first year.
- **First year** (`has_last_year` is false): "Want me to track Christmas spending this year?" Options: `Yes, track Christmas` and `Not this year`. Yes asks once for the amount, in whole dollars. Then `select save_christmas_choice('accepted', current_date, <amount>, '<funding account id>')`. Cents are refused; ask once more for a whole number, and if they still don't give one, `save_christmas_choice('accepted', current_date, null, null, true)` and stop.
- If they say yes and then "never mind", save `declined`.
- A Christmas bucket that already has a monthly amount comes back as `kept_existing_monthly_bucket`. Tell them you left that monthly amount as it is. Do not change it.
- A new bucket has `monthly_amount` 0. The amount they named is December's `planned` only. Say that in one line: the money is set aside for December, and other months are not funded for Christmas.
- **People they are buying for**, in that same conversation, after the total is saved and `christmas_sub_budgets_due(current_date)` is true. Ask up front: "Want to set up the people you're buying for now?" Options: `Yes, add people` and `Not now`. When you ask, `select note_christmas_sub_budgets(current_date, 'offered')`. Not now is `declined`. Do not ask again that season. Yes adds them one at a time (People you're buying for, under Christmas season). `That's everyone` ends the list. Then `note_christmas_sub_budgets(current_date, 'done')`.
- If the huddle would otherwise have been quiet, still send this one offer. After the answer is saved, the quiet rule applies again.

They can bring Christmas up later on their own ("set up Christmas, $800"). That is them asking. Save `accepted` with the amount. It is not a second prompt.

Full rules: Christmas season, below.

### 1. Transactions
1. **Pull**: sync every `accounts` row with `connected = true` (see Daily sync). Non-connected accounts (cash, CSV-only) are skipped unless the user uploaded a file.
2. **Queue**: the review covers every row in `needs_review_transactions` (review_status `needs_review` or `skipped`), not just today's import, so missed days and earlier skips are included.
3. **Never categorize on your own**: do not set `review_status` to `categorized` or `auto_applied`, and do not write `transaction_allocations`, `transaction_people`, `expense_type`, `category_id`, `vendor_id` or any match column, until the user picks or types an answer for that transaction. Do not insert a `people` row until they have answered who the purchase was for. `auto_applied` is a legacy status left in the schema; do not use it. A strong guess (exactly one unpaid `bill_instances` row matching `payee_hint` and amount within tolerance, a vendor pattern, or any other close match) is only a suggestion: put it first among the options. It is not applied.
4. **Headline**: say "I found N transactions to review," then show one line per account from `needs_review_by_account` with its count and total (and how many are left over from earlier days) as a chat receipt (Showing numbers in chat). If there are only a few (about 8 or fewer), list every transaction in that receipt (date, description, amount).
5. **Interview one transaction at a time** for every transaction in the queue, including obvious recurring-bill matches. Never write a category before they answer. During the open Christmas season, when this year's Christmas total is already saved and the charge is still uncategorized, if `looks_like_shopping(description, vendor name)` is true, the first question is a Yes/No select: "Does this go in the Christmas bucket?" Options are `Yes` and `No`, plus a typed answer. That is a question, not a category. `No` means the usual category question below, and you do not write Christmas. `Yes` means the who-for multi-select next (People), and you still write nothing until they say who. Each later category question shows the date, account, description and amount, and offers clickable options, best guess first:
   - `Recurring bill: <name>`
   - `One-off bill: <category>`
   - `Budget bucket: <name>` (always include the bucket the charge most likely fits)
   - `Split…` (then ask the parts: target and amount for each, until the parts add up to the total)
   - `Skip for now` (sets `review_status = 'skipped'`; it comes back in the next review)
   - always a custom typed answer (free text, e.g. "transfer to savings" or "refund")
   - for deposits, also offer: `Income: <source>`, `Income: one-off`, `Refund`, `Transfer`
   - the vendor, once per normalized description, on that same question (Vendors). Best guess first: `Vendor: <name>`, `New vendor: <name>` when nothing matches, `No vendor`, and a typed name. Skip the vendor line when `vendor_id` is already set, the description is ignored, or the row is a transfer or income.
   - who it was for, after they say the charge goes in the Christmas bucket, or they categorize it as Christmas some other way (People). That question is a multi-select card, still one transaction at a time, and still before anything is written. On a shopping-like charge the Yes/No question comes first. On any other category, ask who only when they bring a person up.
6. **Write** only after the user picks an option or types an answer for that transaction. When the vendor question was part of this transaction and they answered only the category, or only the vendor, ask the missing one before writing either. When the charge is Christmas, ask who it was for before writing the category, the vendor, or the people. Skip for now only sets `review_status = 'skipped'` (see above) and does not run the vendor look-back. Any other answer sets `review_status = 'categorized'` and `reviewed_at`, and becomes `transaction_allocations` rows (one row for a single target, several for a split: `target_type` bill / one_off / bucket / debt with the matching id and amount; buckets get `budget_month`). Also set `transactions.expense_type`, `category_id` and the simple link column, mark bills `cleared`, create a `one_off_bills` row when needed, and add bucket amounts to `budget_months.spent` once (person rows do not add to spent). For Christmas, the bucket allocation is one row for the whole charge (not one row per person), with `budget_month` = December 1 of the season year, including a charge that posts in late November or early January. After they answer who it was for, write the people. One person, or a split with no receipt, is `set_transaction_people` (one person and no amount is the whole charge; `[]` is not for anyone specific). When order lines exist, `assign_order_item_people` after the item answers, including a shared line that was split into one row per person. Skip that call when the who-for question was not asked. The parts must add up to the charge. Transfers and income don't create allocations; they set `matched_transfer` / `matched_income_event`. For an income pick, create or link an `income_events` row with `transaction_id` and `month`. Never set `review_status = 'auto_applied'`. When they also named a vendor, create or reuse it and run `assign_vendor_for_description` (Vendors) so earlier charges with the same description get that vendor. That look-back does not change categories.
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
If there is nothing to review, no unpaid bill (autopay or not) overdue or due within 7 days, no bucket over budget, and the Christmas offer is not due, send nothing. An autopay bill in that window is still listed, marked on autopay, with no offer to pay it. The Christmas offer, on the one morning it is due, is still sent.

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
6. Create the `one_off_bills` record (or link an existing one, a `bill_instances` row, or a transaction) and set the document's link column. When the photo is a recurring bill, save `payment_url` and `autopay` on `bill_templates`, not on the month's instance. Leave `payment_instructions` empty until a payment is made. The payee they just confirmed is the vendor: link `vendor_id` or create the vendor with that display name. A bank-description pattern is added only when they confirm a description, the same way as in Vendors.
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

A guess is never applied on its own, including an exact recurring-bill match. If nothing is close, still ask, with the nearest options first. A vendor pattern is a separate suggestion on the same question (Vendors). It does not choose the category. After the user answers, write as in the Daily huddle **Write** step: set the match columns and `expense_type`, mark a confirmed bill `cleared` with `paid_amount`, `paid_date` and `paid_from`, link or create a `transfers` row for a confirmed transfer, and for a confirmed income pick create or link an `income_events` row and advance `next_expected_date`. For a confirmed split, write `transaction_allocations` and check `allocation_check.unallocated = 0`.

## Vendors
A vendor is the store or biller a charge came from. `vendors.name` is the display name. `vendor_patterns` holds the bank-description keys that identify it, so one vendor can have several. `transactions.vendor_id` stays empty until the user confirms that vendor for that description.

`vendor_description_key` is the shared normalizer. It lowercases, trims, and drops trailing store numbers, dates and card digits. `EXAMPLE GROCERY 100`, `EXAMPLE GROCERY #204` and `EXAMPLE GROCERY 01/15` are one description: `example grocery`. `EXAMPLE POWER AUTOPAY` stays `example power autopay`. Patterns, suggestions, the history queue and the look-back all use this key, so "the same description" means the same key.

Matching is a suggestion. Call `vendor_suggestions(description)` to build the options. It writes nothing. `sort_rank` 1 is the best guess.

### On a transaction the user is reviewing
Ask the vendor once per normalized description, on the same question as the category. Skip it when `vendor_id` is already set, the key is in `vendor_description_ignores`, or the row is a transfer or income (including when they pick Transfer, Income or Refund).

Clickable options, best guess first, plus a custom typed name:
- `New vendor: <name>` when `match_kind` is `new` (no saved pattern; the name is a title-cased guess they can edit before it is saved)
- `Vendor: <name>` for `exact`, `prefix` and `close` (an existing vendor that looks like this description)
- `No vendor`
- always a typed answer

When the vendor question was shown and they answer only the category, or only the vendor, ask the other before writing either. Skip for now does not run the look-back. Transfers and income skip the vendor question, so a category answer on those rows is written on its own.

After they name a vendor:
1. Typed text that matches an existing vendor name, ignoring case, is that vendor. Otherwise insert a `vendors` row. `id` is `vendor_slug(name)`, or that stem plus `-2`, `-3` when the id is taken. Website, notes or a default category are saved only when they say so.
2. `select assign_vendor_for_description(vendor_id, description, transaction_id)`. That saves this description as an `exact` pattern when the vendor does not already own the key, and sets `vendor_id` on this row and on earlier rows with the same key and no vendor. It does not overwrite a `vendor_id` someone already set. It does not change category, `expense_type`, `review_status` or any match column. It skips transfers and income. Pass the transaction id so the receipt counts the others as earlier charges. On a history walk, pass null.
3. Their answer for this one description is the approval for that look-back. Do not ask again for the same key.
4. If the result is `pattern_owned_by_other_vendor`, change nothing. Tell them which vendor already uses that description and ask once which to keep.
5. `No vendor` is `select ignore_vendor_description(description)`. Leave `vendor_id` null. Do not fill other rows.
6. When they confirmed a recurring bill and a vendor, set `bill_templates.vendor_id` if it is null. If the template already points at a different vendor, ask before changing it. A new one-off gets `one_off_bills.vendor_id`. `payee` and `payee_hint` stay as they are.
7. `default_category_id` is set only when they say that category should be the default for this vendor. It is a suggestion the next time, not an automatic category.

When `filled_past` is greater than 0, say how many earlier transactions were filled in. If you list them, use a chat receipt (Showing numbers in chat): the `listed` rows, and `omitted` is how many more were filled and not listed. Say that categories were left as they were.

Example (made-up names and amounts):

```
VENDOR FILLED IN
--------------------------------
Example Grocery
3 earlier charges, same description
01/05  EXAMPLE GROCERY 100       $42.18
01/11  EXAMPLE GROCERY #204      $63.50
01/18  EXAMPLE GROCERY 77        $10.00
--------------------------------
3 EARLIER CHARGES               $115.68
Categories were left as they were.
```

Going forward, a new transaction whose key matches a pattern gets that vendor as the best guess. It is still not written until they confirm. Confirming runs the look-back again, which only fills rows that still have no vendor. A second call is a no-op when everything is already filled.

Spend for a month, when they ask:

`select vendor_name, spend, transactions from vendor_spend_by_month where month = 'YYYY-MM-01' order by spend desc`

`spend` is money out as a positive number. Show it as a chat receipt.

```
SPEND BY VENDOR, JAN 2026
--------------------------------
Example Mortgage             $1,200.00
Example Power                  $140.00
Corner Cafe                     $40.90
--------------------------------
3 VENDORS                    $1,380.90
```

### History already in the ledger
This is the one-time choice after an upgrade to 0.13.0 (docs/updates.md), and after a fresh install only when they imported past transactions so `vendor_review_groups` has rows. A new ledger with no history skips the question.

If `settings` has no `vendors_backfill` key and the view has rows, ask once, with clickable options:
- `Backfill now`
- `Let it self-heal`

Save the answer and do not ask this choice again.

```json
{"mode": "backfill", "status": "in_progress", "asked_at": "2026-12-07T15:00:00Z", "updated_at": "2026-12-07T15:00:00Z", "groups_answered": 0, "transactions_filled": 0}
```

`insert into settings (key, value) values ('vendors_backfill', '<json>'::jsonb) on conflict (key) do update set value = excluded.value`

- **Let it self-heal**: `mode` `self_heal`, `status` `done`. Do not walk history. Later reviews ask the vendor when a transaction's description has none, and the look-back fills older rows with that same description.
- **Backfill now**: `mode` `backfill`, `status` `in_progress`. Walk `select * from vendor_review_groups order by transactions desc, spend desc, last_seen desc`. One question per description (most frequent, then most spend), same options as the review, showing the count, the date span, the spend and `latest_description`. One answer runs `assign_vendor_for_description` with a null transaction id, or `ignore_vendor_description`. Then the next group. They can stop anytime: set `status` to `paused` and keep the counters. The rest self-heal later through normal review. If the conversation ends before the queue is empty, set `paused` the same way. When the view is empty, set `status` to `done`.
- Add 1 to `groups_answered` for each answer. Add `filled_past` to `transactions_filled`, plus 1 when `filled_current` is true.
- Do not resume a paused walk on your own, and do not start one from the Daily huddle. If they ask to continue, and `mode` is `backfill` with `status` `paused` or `in_progress`, continue from whatever the view still returns. Groups already answered are gone from it.
- If they chose self-heal and later ask to fill the rest, switch `mode` to `backfill`, set `status` to `in_progress`, and walk. That is them asking. It is not a second prompt of the original choice.
- The look-back still does not categorize. After a backfill, transactions that are `needs_review` are still asked one at a time for the category. The vendor line can say the vendor already confirmed, and is not a question.

## Christmas season
Christmas is the first season. The settings key `seasons` is a map, so a later season can be another key beside `christmas`. Only Christmas is built now.

The season opens the day after US Thanksgiving (the 4th Thursday of November) and runs through December 31. Thanksgiving day itself is still closed. `us_thanksgiving(year)` and `christmas_season(date)` are the dates. `christmas_prompt_due(date)` is the "have I already asked this year?" check.

The offer is once per season, in the Daily huddle (Seasonal offer, above). Saving `offered`, `declined` or `accepted` under `settings.seasons.christmas.<year>` is what stops the repeat. Next year is a new key, so the offer comes back the day after that Thanksgiving.

The bucket is money already set aside, same as every other bucket. What is different is the schedule:

- A new Christmas bucket has `monthly_amount` 0 and `category_id` `christmas` (the category is created if they don't have it, or turned back on if they had dropped it).
- The amount they named, in whole dollars, is written to `budget_months.planned` for December of that year. `spent` on that row is left as it is.
- November charges in the season, and a gift that posts in early January, use `budget_month` December 1 of the season year so they count against that one pot.
- Month rollover does not copy a monthly amount into January, February, and the rest. It creates the December row only, for a year they accepted.
- If they already had a Christmas bucket with a monthly amount, `save_christmas_choice` leaves `monthly_amount` and the existing `budget_months` rows alone and returns `kept_existing_monthly_bucket`. Tell them that. The weekly set-aside formula is not changed either way. It still reads `planned` and `spent`.

`select save_christmas_choice('accepted', current_date, 800, 'card-spend')` is the call. `funded_by` can be omitted; the function uses the spending account, then a checking account.

### Starting from last year
When the new season's offer is due and last year has a Christmas plan, show that year before asking them to keep, edit, or start fresh. `christmas_last_year(current_date)` is the receipt. It does not write anything.

```
LAST CHRISTMAS, 2025
--------------------------------
Christmas total              $800.00
Spent                        $500.00
Left                         $300.00
--------------------------------
Avery Sample                 $200.00  spent $150.00
Jordan Sample             no amount  spent $150.00
Riley Sample                 $200.00  spent $200.00
--------------------------------
Last year's plan. Nothing copied yet.
```

Those names and amounts are the made-up sample. Jordan is on the list with no sub-budget, so the amount column says no amount, and the spent column is what was actually assigned.

- **Keep last year** is `copy_christmas_from_last_year(current_date)`. New rows for this year: the same total, the same people, the same sub-budgets. December of this year gets the total. Last year's `christmas_bucket_people`, `christmas_person_budgets`, and December `budget_months` row are not updated.
- **Edit them** copies first, then one change at a time on this year only. Change an amount with `set_christmas_person_budget` using a date in this season. Remove a person with `remove_christmas_bucket_person(current_date, '<person id>')`, which deletes this year's list row and sub-budget only. Add a person with `save_christmas_bucket_person`. Changing the total is `save_christmas_choice('accepted', current_date, <new amount>)`, which rewrites this December's planned amount and not last December's.
- **Start fresh** copies nothing. Last year stays. Ask for a new total, then ask whether to set up this year's people.

After a keep or a finished edit, say the new year was copied and last year was left as it was. Show this year's plan as a receipt with no spent yet.

### People you're buying for
After the total is saved, ask up front, once: "Want to set up the people you're buying for now?" `christmas_sub_budgets_due(current_date)` is that check. Options: `Yes, add people` and `Not now`, plus a typed answer. When you ask, `note_christmas_sub_budgets(current_date, 'offered')`. Not now is `declined`. Do not ask again that season. A later "add Riley to Christmas" from the user is them asking.

Yes means one person at a time:

1. "Who are you buying for?" They type a name. The same question always includes `That's everyone` (last when anyone is already on the list, and available on the first ask too, so they can stop).
2. "Any amount inside the Christmas total for <name>? Skip is fine." A number is a sub-budget. Skip means they are on the list with no sub-budget.
3. Save with `save_christmas_bucket_person(current_date, '<name>', null, '<relationship or null>', <amount or null>)`. An existing person id can be passed instead of a name. This does not change December `planned` or `monthly_amount`.
4. Show the receipt (below). Then ask for the next name, with `That's everyone` on that question.
5. `That's everyone` is `note_christmas_sub_budgets(current_date, 'done')`.

`set_christmas_person_budget(current_date, 200, 'riley-sample')` is the same save when they already have a person id and an amount. It also puts them on the Christmas list.

After each amount, show a chat receipt. The remainder is the total minus the sub-budgets saved so far. It can be what is still not given to anyone.

```
CHRISTMAS BUDGETS, 2026
--------------------------------
Christmas total              $800.00
Avery Sample                 $200.00
Riley Sample                 $200.00
--------------------------------
GIVEN TO PEOPLE              $400.00
STILL UNASSIGNED             $400.00
```

Those names and amounts are made up. If they skipped Jordan's amount, Jordan is still on the Christmas list and has no line in this receipt.

If `over_total` is true, still save, and add a warning under the receipt. Do not block and do not shrink the total.

```
GIVEN TO PEOPLE              $900.00
OVER THE TOTAL               $100.00
--------------------------------
Sub-budgets add up to more than the Christmas total.
They still sit inside it. The total stays $800.00.
```

`That's everyone` ends it, then `note_christmas_sub_budgets(current_date, 'done')`.

### Shopping charges during the season
While `christmas_season(current_date)` is open and this year's Christmas total is saved, an uncategorized charge that `looks_like_shopping(description, vendor name)` is true for is asked about Christmas before any other category. Examples of what matches: Amazon, Walmart, Target, a department store, an online retailer, a gift shop. `EXAMPLE MARKETPLACE` does not match. `AMAZON MARKETPLACE` does. The function only chooses the question. It does not write a category, a vendor, or a person.

First question, one charge at a time, is a Yes/No select: "Does this go in the Christmas bucket?" Options are `Yes` and `No`, plus a typed answer. `No` means the usual category interview, and Christmas is not written. `Yes` means look up the order when this charge is Amazon, Walmart, Target, or a Shop order, then the who-for multi-select (People). Still nothing is written until they finish.

When `order_lookup_merchant(description)` is not null, or the charge is a Shop order, look up the items (Order items, below) and show the product cards before the who-for card. One selected person gets every line. Two or more selected people are asked, item by item, which of those people the item is for.

Spend for the season, when they ask who the gifts were for:

`select person_name, relationship, spend from christmas_spend_by_person where season_year = 2026 order by spend desc`

Show it as a chat receipt.

```
CHRISTMAS BY PERSON, 2026
--------------------------------
Riley Sample                 $200.00
Avery Sample                 $150.00
Jordan Sample                $150.00
--------------------------------
3 PEOPLE                     $500.00
```

Those names and amounts are made up.

What each person received, as items, is `person_purchases` (Order items). Show that on the shareable dashboard Page, not in a PDF.

## Order items
When a charge is from Amazon, Walmart, Target, or a Shop / Shopify store (`order_lookup_merchant` is `amazon`, `walmart`, `target`, or `shop`, or the Shop connector has the order), look up the lines during review. One charge at a time. Do not categorize it from the lookup, and do not assign a person until they answer.

Try, in this order:

1. Gmail. A matching order-confirmation or shipment email: same merchant, the charge date within 21 days after the order (or 2 days before, for a pending post), and an amount that matches. A shipment email whose total equals this charge supplies this charge's items. An order confirmation whose total equals this charge supplies every item. One order that becomes several charges shares one `order_number` and `order_key`. Lines already in `order_lines` for that key are claimed. Do not offer them again. If the charge is only part of the order and no email lists which items shipped, show the remaining items and ask which ones are in this charge. Do not guess.
2. The Shop connector, for an order paid with Shop Pay or placed at a Shopify store, matched the same way.
3. The retailer's signed-in order history in the browser, only after they say yes for this charge. The login stays in the Grok vault or 1Password. A two-factor code or a captcha may need them. Do not write the code down.

If Gmail is not connected and they have not skipped it, you may ask once to connect it. If they skipped it, do not ask again on every charge.

Show the items as product cards, the same card style used when shopping: a thumbnail, the item name, the price (the line after tax, shipping and discounts), and a link to the product page. Fill `image_url` and `product_url` from the email, the Shop order, or the order page. Store only those URLs. A tracking pixel is refused. If they want a copy kept, put the file in the private `bill-documents` bucket and save that path as `image_path`. If a card cannot be shown, attach the thumbnail image instead. When there is no photo, the card says no photo.

Tax, shipping and discounts are spread in proportion to the item prices. `save_order_items` rounds so the lines add up to the charge to the cent. Always save the lines once they confirm the items are right, even when the who-for answer is still coming, and even when the answer is not for anyone specific.

The who-for question is the multi-select in People, not a separate "all one person or each item" question. There is no `Split between people` option. One selected person gets every line. Two or more means you then ask item by item.

Each item question is a single-select card, limited to the people they just selected, plus `Shared between them`. Show that item's product card on the question. `Shared between them` splits that line across those people. Even is the default: divide the line's cents by the number of people, and give each leftover cent to the next person in the order they were selected, so the pieces add up to the line. If they type amounts instead, those amounts must add up to the line. Turn one shared line into one `order_items` row per person (same name and photo, split `allocated_amount`) before `assign_order_item_people`, so each row has one `person_id` and the rows still sum to the charge. A line given to one person stays one row.

Not for anyone specific saves the lines with no person and clears `transaction_people`. Do not mix that with a person on the same charge. The grouped line amounts are the person split. They are not added a second time into the bucket. When no receipt is found, there are no item cards: use the amount questions in People.

Outside the Christmas season, the same lookup and cards run for those retailers after they categorize the charge, unless it is a transfer or income. On any other merchant, ask who only when they bring a person up, or when it is Christmas.

`select person_name, year, item, amount, date, retailer from person_purchases where person_name = 'Riley Sample' order by date` answers what was bought for someone. Filter `christmas_year` for a Christmas season. The shareable dashboard Page (templates/DASHBOARD.md) shows the cards, the Christmas sub-budget versus spent, and filters for person and year. A Gift list toggle hides prices. These lines are not printed on the Monthly Budget Plan or Where the Money Went PDFs.

## People
A person is who a purchase was for. `people` holds the name, an optional relationship, optional notes, and `active`. `transaction_people` holds the portions. This is separate from `transaction_allocations`, which split a charge across bills, buckets and debts. One Christmas charge stays one bucket. The people split says how that same amount is divided. Writing both would count the dollars twice in the bucket, so person rows do not change `budget_months.spent`.

Any transaction can have people. During the Christmas season, a shopping charge is asked about Christmas before it is categorized (Shopping charges during the season). Amazon, Walmart, Target, and Shop orders also get the item cards before the who-for question (Order items), in season or not, unless the row is a transfer or income. On any other charge, assign a person only when they say so ("that coffee was for Jordan"). `transaction_is_christmas` is the check on a row that is already saved.

Nothing is written until they answer. Hold a new name in the conversation. The category, the vendor, the bucket spent, and the people are written together, after the who-for answer.

**Who's it for** is one multi-select question card, not a numbered text list. On a Christmas charge the people are this year's Christmas list (`list_christmas_bucket_people`). On any other charge they are the active saved people. Order on the card:

- each person, `Riley Sample (child)` when a relationship is saved, otherwise the name
- `Not for anyone specific` (exclusive: choosing it clears every person, and choosing a person clears it)
- `Add another person` always last

A typed answer is still there. There is no `Split between people` option. Selecting two or more people is the split. A typed name that is not on the card is a new person. Ask the name in one question; they can add a relationship in the same answer ("Riley, my kid"). Do not ask a second question for the relationship if they didn't offer one. On Christmas, `Add another person` asks the name, then an optional sub-budget, saves them with `save_christmas_bucket_person`, and puts them on this card so they can be selected. Nothing is written on the charge until the selection is finished.

**One person selected.** That person gets the whole charge. If lines were saved, every line's `person_id` is that person (`assign_order_item_people`). If there are no lines, `set_transaction_people` with that one person and no amount (the function uses the whole charge).

**Not for anyone specific.** Write the category and call `set_transaction_people` with `[]`. No person rows. Lines, if any, stay with no `person_id`.

**Two or more people, and a receipt was found.** Show the item cards one item at a time. Each question is a single-select limited to the people they selected, plus `Shared between them`, and that item's card. `Shared between them` splits that line evenly unless they type amounts that add up to the line. Even split: leftover cents go to the earlier selected people, one cent each, until the pieces match the line. Then `save_order_items` (shared lines already broken into one row per person) and `assign_order_item_people`. The person totals must equal the charge.

**Two or more people, and no receipt was found.** Do not invent items. Offer `Split evenly` first, then a typed amount for each selected person, one person at a time. After each amount, show a paper receipt with what is assigned and the remainder. Keep going until the remainder is $0.00. `Split evenly` divides the charge the same way: leftover cents go to the earlier selected people. The $0.00 remainder is the confirmation. Write only after that, with `set_transaction_people`. A `Split…` answer on the category question is still the budget split (bills and buckets). It is not this who-for card.

Example (made-up), no receipt, after Riley, Avery, and Jordan were selected, while the remainder is still open:

```
CHRISTMAS SPLIT
EXAMPLE MARKETPLACE          $500.00
--------------------------------
Riley Sample                 $200.00
Avery Sample                 $150.00
--------------------------------
ASSIGNED                     $350.00
REMAINDER                    $150.00
--------------------------------
Nothing saved yet.
```

After they put the remainder on Jordan and confirm:

```
CHRISTMAS SPLIT
EXAMPLE MARKETPLACE          $500.00
--------------------------------
Riley Sample                 $200.00
Avery Sample                 $150.00
Jordan Sample                $150.00
--------------------------------
ASSIGNED                     $500.00
REMAINDER                      $0.00
```

Then write. After a Christmas person is saved, show where that leaves them and the total. `select christmas_budget_status(<season year>, '<person id>')`.

When they have a sub-budget:

```
CHRISTMAS, RILEY SAMPLE
--------------------------------
This charge                   $80.00
Spent                        $200.00
Sub-budget                   $200.00
Left for Riley                 $0.00
--------------------------------
Christmas spent              $500.00
Christmas total              $800.00
Left in Christmas            $300.00
```

When they do not (`has_budget` is false), `remaining` is null. Say there is no sub-budget, and still show their spent amount and the Christmas total. Spending with no person, and spending for a person with no sub-budget, still counts toward the total. A person's sub-budget is not added on top of the total.

The call is:

```sql
select set_transaction_people(<transaction id>, '[
  {"person_id":"riley-sample","amount":200},
  {"person_id":"avery-sample","amount":150},
  {"name":"Jordan Sample","relationship":"partner","amount":150}
]'::jsonb);
```

A set that does not add up is rejected, and a new person named in that call is not kept. Deleting a person who still has rows is refused; set `active` to false so they drop off the options. Inactive people stay on history.

Spend for any month, when they ask:

`select person_name, spend from spend_by_person where month = 'YYYY-MM-01' order by spend desc`

Show it as a chat receipt, same shape as spend by vendor.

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
- The vendor is part of that same question, once per normalized description (Vendors): best guess first, close vendors, a new-vendor guess, `No vendor`, and a typed name. Write the vendor only after they answer, then run the look-back. Do not change categories inside the look-back.
- If the answer is Christmas spending or the Christmas bucket, ask who it was for before writing (People): the same multi-select card, one person for the whole charge, two or more for a split. On any other category, ask who only when they bring a person up.
- Write only after the user picks or types an answer: set `review_status = 'categorized'` (or `skipped`), `expense_type`, `category_id`, the link column, and update `budget_months.spent` for buckets once. Person rows are `set_transaction_people` and do not add to bucket spent.
- If the user picks a bucket that doesn't exist, ask whether to create it (monthly amount and funding account).

## Month rollover (1st of the month)
1. Insert `bill_instances` for every active `bill_templates` row. Leave `autopay`, `payment_url` and `payment_instructions` on the template; do not copy them onto the instance.
2. Insert `budget_months` for every bucket (`planned = monthly_amount`, `spent = 0`). The Christmas bucket is the exception when its `monthly_amount` is 0: create its row only for December, with `planned` equal to that year's season amount in `settings.seasons`. Do not insert a $0 Christmas row in other months. A Christmas bucket that already has a monthly amount follows the usual rule.
3. Unpaid one-offs stay visible (the snapshot includes unpaid older ones); set `carried_over_from` when moving one to the new month.
4. Create the planned `transfers` row for funding the spending account.
5. Generate the new month's Budget Plan PDF.

## Showing buckets (charts)
Whenever the user asks to see their buckets, their budget, how a bucket is doing, or "show me my groceries bucket", use the bucket chart template. Never draw a generic bar or pie chart.
1. Run `templates/bucket_chart.sql` through the Supabase connector for the month (`:month` = 'YYYY-MM-01'). It returns one JSON `chart` value: each bucket's `planned` and `spent` (`budget_months` + `spending_budgets`) and every bucket expense for the month (`transaction_allocations` with `target_type = 'bucket'`, joined to `transactions`). In November and December the Christmas bucket also has `people`: each person's sub-budget, spent, and remaining. `budget` is null when they have no sub-budget. The chart draws those lines under that bucket. Other buckets have an empty `people` list.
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
5. In November and December, when `christmas_by_person` has rows, the dashboard Page and the Where the Money Went PDF include a short Christmas-by-person list. Other months leave that short list out of the PDF. Order items and the filterable per-person gift view are only on the shareable dashboard Page (templates/DASHBOARD.md). They are not added to either PDF.
6. The Page is what you send someone. It has a People section: item cards (thumbnail, name, amount, retailer, date), Christmas sub-budget versus spent, filters for person and year, and a Gift list toggle that hides prices. Publish it with the Grok Page tools and share that Page. A gift list is the same Page with prices hidden, or a second Page built from the same data with amounts left out.
