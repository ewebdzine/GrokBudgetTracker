# Browser portal (teach once, then pull on a schedule)

For a site with no connector. The login stays in the Grok vault or in 1Password. Never write the password, PIN, security answer, or one-time code into the ledger, the steps, or chat notes. If the user pastes one, do not save it. Tell them the credentials live in the vault.

## Teach once

Ask one portal at a time.

1. Portal name and https URL. Record `pending_teach` only after they name the vault (`grok` or `1password`) and confirm the login is already saved there. `save_connection_choice('browser', 'pending_teach', '{"portal_name":"Example Credit Union","url":"https://example.com/credit-union","vault":"grok"}')`.
2. Open the site in Grok's browser. They sign in with the vault item. If the site shows a two-factor code or a captcha, ask them to finish it. Do not store the code.
3. They show where the transactions are and how to export or read them. Write the steps in their words: which page, which control, which file, how the columns map (date, description, amount). No secrets in that text.
4. Register an `accounts` row if this portal holds money (`account_type` `other`, or `venmo` for Venmo). `connected` stays false. It is not Plaid.
5. They pick a schedule: `daily`, `with_huddle`, or `weekly`.
6. Save `taught` with the steps, schedule, vault, and account id. The call replaces the portal with the same id.

```sql
select save_connection_choice('browser', 'taught', '{
  "portal_name": "Example Credit Union",
  "url": "https://example.com/credit-union",
  "vault": "grok",
  "schedule": "daily",
  "account_id": "cu-example",
  "steps": "Open Activity. Choose the dates. Export CSV. Columns are date, description, amount."
}'::jsonb);
```

If they use Venmo or Cash App this way, also record `save_connection_choice('venmo', 'browser')` or `save_connection_choice('cash_app', 'browser')` after the portal exists.

## Scheduled pull

For each browser entry with `status` `taught` and `schedule` `daily` or `with_huddle`, run this in the morning before the transaction review. A `weekly` portal uses its own routine on the day they picked.

1. Follow the saved steps. Do not invent clicks that are not in the steps.
2. If a two-factor code or a captcha appears, stop and ask. Do not store the code.
3. Show a short preview (date, description, amount). Import only after they say the preview looks right, or on a later run after they already approved this portal's shape.
4. Insert `transactions` with `source = 'browser'`, `review_status = 'needs_review'`, and an `external_id` that repeats cleanly (`browser-<portal id>-<date>-<hash>`, or the site's own id). Do not categorize them.
5. Say nothing when there are no new rows.

Read only. Do not pay, transfer, or send money from the portal.
