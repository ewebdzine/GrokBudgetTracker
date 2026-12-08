# Connections

Every source here is **read-only**. GrokBudgetTracker never moves money. The only exception is a Daily huddle bill that is not on autopay, paid after you say yes to that bill. Connecting an account does not give Grok a way to send, transfer, or spend.

Nothing in this list is stored as a password, PIN, card number, CVV, one-time code, or security answer. The ledger records which sources you picked (`settings` key `connections`, written by `save_connection_choice`). A browser portal also stores the site name, the https URL, which vault holds the login (`grok` or `1password`), and the steps you taught. The login itself stays in that vault.

Onboarding asks what is already connected, then offers the rest one at a time. Details: [ONBOARDING.md](../ONBOARDING.md) step 5.

## Sources with a connector

| Source | What you get | How |
|---|---|---|
| Finance | Banks, credit cards, loans, and brokerage. Most banks and cards. | Grok's Finance connector, which uses Plaid. You sign in inside Plaid's window. Transactions land as `source = 'plaid'`. |
| PayPal | PayPal balance activity. | The PayPal connector. Transactions land as `source = 'paypal'`. A CSV export still works if the connector is unavailable. |
| X Money | Balance and transactions. | The X Money connector. Read those only. Do not send, request, or pay. Transactions land as `source = 'x_money'`. |
| Robinhood | Investment account, positions and activity you choose to record. | The built-in portfolio read, or the Robinhood plugin. Read-only. Transactions you confirm land as `source = 'robinhood'`. |
| Webull | Investment account, same idea. | Webull's read. Transactions you confirm land as `source = 'webull'`. |
| Shop | Orders paid with Shop Pay, or placed at a Shopify store. Item name, quantity, price, photo, and product link. | The Shop connector. Shop does not create the bank charge. The charge still comes from the card. The lines are `order_items` with `source = 'shop'`. |
| Gmail | Order-confirmation and shipment emails, for item details. | Gmail, matched on merchant, date window, and amount. Lines are `order_items` with `source = 'gmail'`. Gmail is not a ledger account. |

Register a money account in `accounts` when it holds a balance you want in the ledger (checking, card, loan, PayPal, or `other` for brokerage, X Money, Robinhood, Webull). Shop and Gmail are connection records only.

## No connector

Venmo and Cash App have no connector. Grok cannot read the phone app. Two ways in:

- **CSV.** Export from the website and send the file. Venmo rows use `source = 'venmo'` and Venmo's transaction id. Cash App rows use `source = 'csv'` on an `accounts` row of type `other`.
- **Browser.** See below. Record the Venmo or Cash App choice as `csv`, `browser`, or `skipped`. A browser choice also needs a browser portal row (the site name and URL).

The same browser path covers a small bank, a credit union, a store card, a utility portal, or any other site that has no connector.

## Browser portals

Grok can sign in to the site in its own browser, when the site allows it. You save that login in Grok's vault or in 1Password. Say that plainly: the password is not in the budget database.

Teach the steps once. Show where the transactions are and how to export or read them. Grok saves those steps on the portal (`steps`) and pulls on the schedule you pick: `daily` (with the morning huddle), `with_huddle`, or `weekly`. A two-factor code or a captcha may need you. The code is not written down.

Imported rows use `source = 'browser'` and an `external_id` that repeats cleanly (`browser-<portal id>-<date>-<hash>`, or the site's own transaction id when it shows one). The account stays `connected = false` because it is not Plaid. The huddle still reviews each new row, one at a time.

Prompt: [prompts/browser-portal.md](../prompts/browser-portal.md).

## What is recorded

`save_connection_choice(source, status, detail)`:

- `finance`, `paypal`, `x_money`, `robinhood`, `webull`, `shop`, `gmail`: `connected`, `skipped`, or `later`.
- `venmo`, `cash_app`: `csv`, `browser`, `skipped`, or `later`. `browser` requires the portal row first.
- `browser`: `pending_teach`, `taught`, or `skipped`, with `portal_name` and an https `url`. `taught` also needs `steps`, `schedule`, and `vault`.

A field named like a password, or a card number, or a one-time code, is rejected.
