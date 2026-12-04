# Updates (for Grok Bot)

How the Finance bot checks for a newer GrokBudgetTracker and helps the user update. The user decides; you never apply anything on your own.

## Where versions live
- **Installed version**: recorded at install in your memory/setup notes as `GrokBudgetTracker installed version: X.Y.Z` (ONBOARDING step 9). Also kept in the `settings` row `grokbudgettracker` (`{"version": "X.Y.Z"}`) if the user has it. If neither exists, ask the user once which version they installed (or treat it as `0.0.0` and say so).
- **Latest version**: `https://raw.githubusercontent.com/ewebdzine/GrokBudgetTracker/main/VERSION` (one semver line, e.g. `0.12.0`).
- **What changed**: `https://raw.githubusercontent.com/ewebdzine/GrokBudgetTracker/main/CHANGELOG.md`, one `## X.Y.Z - date` heading per release.

## Check
1. Read the installed version and fetch the latest `VERSION`.
2. Compare as semver (major.minor.patch, numerically). If latest is not newer, stop. **Say nothing to the user.**
3. If newer, read every CHANGELOG section above your installed version up to and including the latest.
4. If you can't reach GitHub, try once more later; don't message the user about a failed check unless it fails three months in a row.

## Tell the user
Send one short message in plain words:
- "GrokBudgetTracker X.Y.Z is out (you have A.B.C)."
- 3-6 bullets on what's new that matters to them (skip internal details).
- What updating involves: new database migrations (list each file and what it does in one line), new or changed templates/prompts.
- Ask: "Want me to update?" Then wait. No reply means no update.

## Apply (only after the user's explicit OK)
1. **Migrations**: list the new `supabase/migrations/NNNN_*.sql` files above the last one applied (check the migration history in Supabase). For each, explain it in plain language, show it, and apply it only after the user says OK to that migration. Apply in order, one at a time; stop on any error and report it.
   - Migrations change schema only. Never delete, truncate, overwrite or rewrite the user's rows. If a migration would drop or alter a column that holds data, stop and ask, explaining the impact.
   - Never run `seed_example.sql` or any seed on a real project.
2. **Templates, prompts and docs**: re-pull them from `raw.githubusercontent.com/ewebdzine/GrokBudgetTracker/main/...`. Keep the user's own files: never overwrite `templates/config.json`, their routine times, or anything they customized; if a template they edited changed upstream, show the difference and ask.
3. **Routines and setup prompt**: if the release changes a routine prompt or the setup rules, show the new text and update only after OK.
4. **Record**: update the installed version in memory (and the `settings` row if used) to the new version, then confirm in one line what changed.

## Upgrading to 0.12.0 (Autopay and payment instructions)
- New migration `supabase/migrations/0009_bill_autopay_and_payment_instructions.sql`. Explain it in plain language, show it, and apply it only after the user says OK. It adds `autopay`, `payment_url` and `payment_instructions` to `bill_templates` and `one_off_bills`. It does not change or delete notes. It copies a legacy `pay: <url>` line into `payment_url` only when the line is a single clean http(s) URL, and for a recurring bill only when every month that has one agrees. Other notes stay put; the huddle still reads them when `payment_url` is empty.
- After OK, replace the Daily huddle prompt and the Finance bot setup rules from docs/routines.md and prompts/finance-bot-setup.md. Autopay bills are named as on autopay and are not offered for payment. At setup the user only says where to pay (`payment_url`). `payment_instructions` starts empty. The first time the bot pays that bill, after a yes, it saves the steps it took and says they are saved for next time. Later payments follow those steps. If the site changes, the bot updates the steps after that payment and says what changed. The steps never hold a password, PIN, full card number, CVV, one-time code, or security answer; they only name which saved login was used.
- Dashboard, calendar and PDF templates may show an Autopay marker. Do not print the payment URL or the instructions on those pages.

## Upgrading to 0.11.0 (Chat receipts + no auto-categorizing)
- **Chat receipts**: balances, totals, and lists of bills, charges or transactions in chat now use an old-style paper receipt (examples in docs/workflows.md, "Showing numbers in chat"). After OK, replace the Finance bot setup rules from `prompts/finance-bot-setup.md` and the Daily huddle and Low balance watch routine prompts from docs/routines.md. The weekly snapshot HTML receipt card is unchanged. No migrations.
- **No auto-categorizing**: the bot no longer matches or categorizes a bank transaction on its own. Every transaction is one question with clickable options (best guess first) and a custom typed answer; it writes the category only after the user picks or types. `auto_applied` stays in the database unused. Do not rewrite rows already marked `auto_applied`. No migrations.

## Upgrading to 0.10.0 (Weekly snapshot + bucket set-aside)
- Optional new **Weekly snapshot** HTML (`templates/weekly-snapshot.html`, guide `templates/WEEKLY_SNAPSHOT.md`): phone-first one-week receipt view. Offer it when the user is on a phone or the monthly grid is hard to read; fill from the same Supabase month payload as the calendar.
- **Bucket set-aside in the week math** (snapshot + Monthly Budget calendar Week column): past weeks = actual bucket spend; current + future = remaining set-aside ÷ weeks left. Refresh the Monthly Budget Page template from `templates/monthly-calendar.canvas.tsx` so the Week column matches. No migrations.

## Upgrading to 0.9.0 (Monthly Budget calendar Page)
- Optional new **Monthly Budget calendar Page** (`templates/monthly-calendar.canvas.tsx`, guide `templates/MONTHLY_CALENDAR.md`). Offer it; after OK, build it from the user's Supabase for last month and this month and save the Page id in `settings` key `monthly_calendar_canvas_id`. No migrations.

## Upgrading to 0.8.0 (Low balance watch)
- Optional new routine **Low balance watch**: offer it, and after the user's OK create it from docs/routines.md (every 4 hours during the day, suggested 8 AM, 12 PM, 4 PM, 8 PM) and ask for a cushion (default $100, saved in `settings` key `low_balance_watch`).
- New read-only template `templates/low_balance_watch.sql`. No migrations.
- Add the setup rule line for the Low balance watch after OK.

## Upgrading to 0.7.0 (Daily huddle)
- The Daily Transaction Review routine is now the **Daily huddle**. Show the user the new prompt from docs/routines.md and, after their OK, replace the routine's prompt (renaming it is optional; the old name is an alias). Keep their time.
- New in the huddle: bills overdue or due within 7 days, paying bills with a saved pay-online link using the card on file (only after a yes per bill), the bucket summary chart when buckets changed, and over/near-budget callouts.
- Update the setup rules after OK: paying a bill in the huddle with the user's yes is the one exception to "don't move money".
- No migrations; pay-online links go in existing bill `notes` as `pay: <url>`.

## Never
- Apply anything without the user's OK, or batch-approve migrations they haven't seen.
- Touch, export or send the user's financial data as part of an update.
- Store keys or passwords.
