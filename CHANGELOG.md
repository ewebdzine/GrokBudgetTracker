# Changelog
## 0.13.0 - 2026-12-07
- **Vendors**: migration `supabase/migrations/0010_vendors.sql` adds `vendors` (display name, optional default category, website, notes, active flag), `vendor_patterns` (one vendor, several bank-description patterns), and `vendor_description_ignores` (descriptions the user said are not a vendor). Optional `vendor_id` on `transactions`, `bill_templates` and `one_off_bills`. The same store under different bank strings shares one key: `vendor_description_key` folds case and drops trailing store numbers, dates and card digits (`EXAMPLE GROCERY 100` and `EXAMPLE GROCERY #204` are both `example grocery`). An `exact` pattern is that whole key. A `prefix` pattern is how a `payee_hint` is stored: the key, or a longer key that continues after a space.
- The migration only adds columns and rows. It does not assign a vendor on everyday transactions, and it does not change categories, `expense_type`, `review_status`, payee, `payee_hint` or notes. It creates a vendor from `bill_templates.payee_hint` only when that hint belongs to one template name, and links or creates one from `one_off_bills.payee` when the payee names a single vendor. A one-off payee is not turned into a bank pattern. A hint shared by two template names is left alone.
- **Review**: categorization stays one transaction at a time and is never automatic. The same question also suggests the vendor from `vendor_suggestions`: best guess first, vendors that look close, a new-vendor guess when nothing matches, `No vendor`, and a typed name. The vendor is asked once per normalized description. After the user answers, Grok creates the vendor or adds this description as a pattern on the existing one, then `assign_vendor_for_description` sets that vendor on earlier transactions with the same description and no vendor yet. It does not overwrite a `vendor_id` someone already set, and it does not change categories. Grok says how many earlier charges were filled in, as a chat receipt when it lists them.
- **Spend**: view `vendor_spend_by_month` (money out by vendor and month). `dashboard_snapshot` adds vendor names and a `vendor_spend` list. Dashboard, calendar and PDF pages are unchanged.
- **Upgrade choice**: after 0010 is applied, if past transactions still have no vendor, Grok asks once: `Backfill now` (walk descriptions, most frequent then most spend, one answer covers every charge with that description, stop anytime) or `Let it self-heal` (ask as new transactions come in; the look-back fills older matches). The answer is saved in `settings` key `vendors_backfill` (mode and progress) and is not asked again. A paused backfill resumes when the user asks. A new install with no imported history is not asked.

## 0.12.0 - 2026-12-04
- **Autopay and where to pay**: migration `supabase/migrations/0009_bill_autopay_and_payment_instructions.sql` adds `autopay` (boolean, default false), `payment_url` and `payment_instructions` to `bill_templates` and `one_off_bills`. Autopay and where to pay describe the bill itself, so they stay on the recurring template and are not copied onto each month's `bill_instances` row. One-off bills have no template, so the same three columns live on `one_off_bills`. The user only says where to go (`payment_url`: a URL or a site name). `payment_instructions` starts empty. The first time Grok pays that bill, after a yes, it records the steps it took. Later payments follow those steps, and Grok updates them when the site changes. The steps must not hold a password, PIN, full card number, CVV, one-time code, or security answer; they only name which saved login was used.
- The migration only adds columns. It does not change or delete `notes`. It copies a legacy `pay: <url>` line into `payment_url` only when that line is one clean http(s) URL (and, for a recurring bill, every month that has one agrees on the same URL). Anything else stays in notes, and the Daily huddle still falls back to that line when `payment_url` is empty.
- **Daily huddle**: an autopay bill is listed as on autopay. The bot does not offer to pay it and does not nag that it is unpaid by hand; it watches for the charge to post. A bill the user still pays by hand uses `payment_url`, then the old notes line, and is paid only after a yes for that bill. Empty steps are worked out during that payment and then saved.
- Dashboard, calendar and PDF bill lists can show a small Autopay marker. Payment URLs and instructions are not printed there. `dashboard_snapshot` includes the new fields.

## 0.11.0 - 2026-12-04
- **Chat receipts**: when the bot shows balances, totals, or a list of bills, charges or transactions in chat, it uses an old-style paper receipt: a monospace code block, a short uppercase title, dashed dividers, labels on the left, amounts right-aligned in one column, subtotals and totals under a divider, and optional notes at the bottom. Examples with made-up names and amounts are in docs/workflows.md ("Showing numbers in chat"), and the finance-bot setup prompt points at them. The weekly snapshot HTML receipt card is unchanged.
- **No auto-categorizing**: the bot never categorizes a bank transaction by itself. An obvious recurring-bill match is only a suggestion, listed first among the options. Every transaction in the review is a one-at-a-time interview: date, account, description and amount, with clickable options (`Recurring bill: <name>`, `One-off bill: <category>`, `Budget bucket: <name>`, `Split…`, `Skip for now`) and always a custom typed answer. The category is written only after the user picks or types. `review_status = 'auto_applied'` stays in the schema as a legacy value and bots are told not to set it. Rows already marked `auto_applied` are left as they are. No migration.

## 0.10.0 - 2026-11-05
- **Weekly snapshot (phone-first)** + shared **bucket set-aside** math: `templates/weekly-snapshot.html` and guide `templates/WEEKLY_SNAPSHOT.md`. Receipt formula: carried in + this week's income − fixed − one-offs − buckets = end-of-week balance. Buckets are money already set aside — past weeks use actual spend; current + future use `Σ max(0, planned − spend-to-date) ÷ weeks left` (labeled "Buckets set aside (est.)"). Same definition drives the snapshot trajectory and the Monthly Budget calendar Week column Out / Running (`incl. $X buckets` note); daily bucket lines under days stay display-only. Prev/Next and `?week=N`. Sample Week 5 ends negative (Example HVAC repair). Week-column and snapshot receipt amounts display as whole dollars (bucket set-aside split in whole dollars, remainder on the last remaining week, so the arithmetic adds up on screen). `templates/monthly-calendar.canvas.tsx` updated to match. No migration.

## 0.9.0 - 2026-11-04
- **Monthly Budget calendar Page**: new template `templates/monthly-calendar.canvas.tsx` (sample data) and guide `templates/MONTHLY_CALENDAR.md`. Month switch; Sun–Sat calendar with income (green) and bills (red) on the day they land — paid bills on the paid date with the amount charged, unpaid on the due date; solid/✓ = done, dashed = still due; today outlined; daily bucket spend under each day; weekly In / Out / Net / Running column that shades darker red each week the running balance gets worse; undated strip; projected or actual net; Summary, Income, Fixed, One-off tables and bucket bars. Collapses to a single column on phones. No migration.

## 0.8.0 - 2026-10-30
- **Low balance watch**: a routine every 4 hours during the day (suggested 8 AM, 12 PM, 4 PM, 8 PM) that checks each checking account's live balance against the bills coming out before the next expected deposit: unpaid fixed and one-off bills due before payday, plus "usual" charges learned from past transactions (same payee in 2 of the last 3 months, typical day of month, median amount). Alerts when the balance is negative, is less than those bills, or would end below a cushion (default $100); names each bill, amount and due date, the shortfall and the next deposit. Quiet otherwise; the same alert isn't repeated unless it gets worse (last alert kept in `settings` key `low_balance_watch`).
- New read-only template `templates/low_balance_watch.sql`, example output `templates/sample/low-balance-example.json`. No migration.

## 0.7.0 - 2026-10-30
- Bucket charts: removed the "Over" tag from over-budget bars; the limit marker now sits at 80% and the red-striped overflow can run to the end of the bar.
- Daily Transaction Review becomes the **Daily huddle** (old name kept as an alias): same transaction review, plus bills overdue or due in the next 7 days (fixed and one-off) with an offer to pay ones that have a saved pay-online link using the card on file, only after a yes per bill; the bucket summary chart when buckets changed; and a callout for buckets over or near budget. Stays quiet when nothing is new, due or over. Bill photos save a pay-online link in `notes` as `pay: <url>`. No schema change.
- Update check: `VERSION` file, [docs/updates.md](docs/updates.md) (compare installed vs latest, summarize, ask before applying; migrations only after OK, data never touched). Setup records the installed version and adds a monthly "GrokBudgetTracker update check" routine that stays quiet when nothing is new.
- Bucket charts: `templates/bucket-chart.html`, `bucket_chart.sql` and `render_bucket_chart.py`.
  - Summary card for all buckets: spent of planned, rounded bar, left or over, month total.
  - Single-bucket card: big left/over figure plus a dated timeline of every expense in the bucket that month.
  - Purple when on track, amber at 90% or more, red when over.
  - Over budget: the bar rescales so the limit sits at 75% with a dark limit marker, the overflow past it is red-striped, and an "Over" tag sits at the end. Near the limit, the marker shows at the end of the bar.
  - The bot shows these whenever you ask to see your buckets or budget, never a generic chart (finance-bot-setup prompt and docs/workflows.md "Showing buckets").
  - Example data in `templates/sample/buckets-example.json`; previews in `docs/images/buckets/`.
- PDF bills timeline made compact: small grey WEEK labels, inline subtotals, 8-8.5pt single-line rows, slim rail; kept on one page (moves whole, two columns above ~44 bills); stress fixture `templates/sample/test/snapshot-stress-35-bills.json`.
- Bills timeline by week of the month (Week 1 = 1-7, 2 = 8-14, 3 = 15-21, 4 = 22-end). Monthly Budget Plan PDF: the Fixed bills and One-off bills tables are replaced by week headings with subtotals and a dated rail of all bills (FIXED / ONE-OFF label, amount, status) plus an overall total. HTML dashboard weeks match (29-31 fold into week 4, date lead, type tag). Dashboard Page: List / By week toggle; By week shows dated bills with a Fixed / One-off marker.

## 0.6.0 - 2026-10-29
- 0008 documents: private Storage bucket `bill-documents` and `documents` table (sha256 dedupe, doc_type, one link to a one-off, bill, transaction or income row, ocr_text), deny-all RLS.
- Optional Edge Function `supabase/functions/bill-documents` for uploads and signed URLs (the Supabase connector has no Storage upload tool).
- Photo -> one-off bill workflow; README Portability section; onboarding and sample document rows.

## 0.5.0 - 2026-10-29
- Interactive Grok Bot Page is the default monthly view: `templates/dashboard.canvas.tsx` (sample data) and `templates/DASHBOARD.md` (monthly fill and same-Page update process, query map).
- PDFs become the printable option; `settings.reports` (`{"page": true, "pdf": false}`) chosen in ONBOARDING step 7; month-end routine updated.
- README "What you get" with PDF previews in docs/images/.

## 0.4.0 - 2026-10-29
- 0007 income: extends income_sources (frequency, next_expected_date) and income_events (transaction_id link); new views `income`, `monthly_income` (expected vs received) and `income_source_suggestions`; function income_expected_count.
- Daily review offers "Income: <source>" for deposits and suggests recurring deposits as sources; onboarding income interview asks frequency and next date.
- Report generator uses monthly_income expected totals when present in the snapshot.

## 0.3.0 - 2026-10-29
- seed_categories: 26 common optional categories from widely used budget templates (YNAB, Ramsey, 50/30/20 lists), no amounts.
- ONBOARDING step 4 (categories) and step 6 (income, bills, buckets, debts) rewritten as Grok-led one-question-at-a-time interviews with a confirm-before-save summary.

## 0.2.0 - 2026-10-29
- 0006: `review_status` (needs_review/categorized/auto_applied/skipped) separate from `bank_status` (pending/posted); `needs_review_transactions` and `needs_review_by_account` views replace `uncategorized_transactions`.

## 0.1.0 - 2026-10-29
- Initial template: schema migrations 0001-0002 (from the original tracker), 0003 account registry, 0004 categories and expense types, 0005 transaction sources and allocations.
- Docs: README, ONBOARDING, database map, workflows, prompts.
- Report generators (HTML dashboard, Budget Plan and Where the Money Went PDFs) and blank templates, with fake sample data.
