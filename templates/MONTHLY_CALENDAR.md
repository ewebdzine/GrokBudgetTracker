# Monthly Budget Page — calendar view

`monthly-calendar.canvas.tsx` is a Grok Bot Page that shows each month as a **calendar**, with a month switch (e.g. last month | this month). It sits next to the dashboard Page ([DASHBOARD.md](DASHBOARD.md)): the dashboard is the at-a-glance summary, the calendar is "what lands on which day."

The file in this repo holds **fake sample data** only. Each refresh Grok replaces `AS_OF`, `DEFAULT_KEY`, the `MONTHS` object and the `MONTHS[...].bd` lines. Keep the component code unchanged.

## What it shows
- **Calendar** (Sun–Sat plus a Week column). Each day lists its items:
  - Income: green. Solid with ✓ = received; dashed = expected.
  - Bills (fixed and one-off): red. Solid with a red ✓ badge = paid or cleared; dashed = unpaid.
  - Paid bills sit on the day they were **paid** and show the amount charged; unpaid bills sit on their **due** date.
  - Daily bucket spend in small red text under the day (display only, not counted in weekly totals).
  - Today is outlined in blue.
- **Week column**: In, Out, Net, and a Running balance from the 1st (starting at $0). **Out and Running include the weekly bucket line** (same math as [`weekly-snapshot.html`](weekly-snapshot.html)): past weeks = actual bucket spend that week; current + future = remaining set-aside (`Σ max(0, planned − spend-to-date)`) ÷ weeks left including this week. A small `incl. $X buckets` / `incl. $X buckets est.` note sits under Out. Week-column amounts (In, Out, Net, Running, bucket line) display as whole dollars; the set-aside is split in whole dollars with the remainder on the last remaining week so the column adds up. Daily bucket spend under each day stays display-only. Weeks in the green when running ≥ 0; once negative they shade red, one step darker each week it gets worse.
- **Undated strip**: bills or income with no due day (or a date outside the month), with a total.
- **Bucket line**: budgeted vs spent, and the month's projected net (current month, using budgeted buckets) or actual net (past month, using actual spend).
- Below the calendar: Summary table (income, fixed, one-off, buckets, net), paid vs still-due table, notes, then Income, Fixed bills, One-off bills tables and bucket bars.
- On phones (< 700px) the grid collapses to one column of days with "Week N" labels, hiding empty days.

## How Grok fills it
For each month shown (usually last month and this month), read-only through the Supabase connector:

| `Month` field | Source |
|---|---|
| `label`, `year`, `month`, `today`, `past` | The month; `today` = today's day number for the current month, else `null`; `past` = month has ended. |
| `income[]` (`n`, `d`, `amt`, `rec`, `kind`) | `monthly_income` rows (source name, expected/received date, amount; `rec` = received) plus logged one-off deposits, transfers in and refunds if the user wants them shown (`kind` = `one-off` / `transfer` / `refund`). |
| `fixed[]` (`n`, `due`, `budget`, `amt`, `st`, `pd`, `pf`, `bal?`, `ap?`) | `dashboard_snapshot(:m) -> 'bills'`. `budget` = planned amount, `amt` = actual charge when paid (else planned), `st` = `unpaid` / `paid` / `cleared`, `pd` = paid date, `pf` = short paid-from label if not the usual account (e.g. a card nickname), `bal` = optional remaining-balance note, `ap` = `autopay`. Dates as `YYYY-MM-DD`; `due: null` for no due day. When `ap` is true the bill name in the Fixed bills table ends with ` · Autopay`. Do not put the payment URL, the instructions, or the vendor on the Page. Vendor spend is a chat receipt (docs/workflows.md, Vendors). |
| `oneoffs[]` | `dashboard_snapshot(:m) -> 'one_offs'` (`payee` → `n`), same fields, including `ap` from `autopay`. |
| `buckets[]` (`n`, `planned`, `spent`) | `dashboard_snapshot(:m) -> 'budgets'`. |
| `bd` | Transactions matched to a bucket that month, summed per bucket per day: `{ "<day>": [{ n, a }] }`. When present, bucket spent is computed from it so bars and calendar agree. |
| `notes[]` | 1–3 plain sentences about anything unusual (expected income not in yet, unconfirmed bills). |

Publish like the dashboard: `WriteCanvas` the first time (title "Monthly Budget"), save the `canvas_id` in `settings` key `monthly_calendar_canvas_id`, and update the same Page afterwards. Never put account numbers beyond the last 4, Plaid ids or keys in the data.

## On phones
The calendar grid is hard to read under ~700px even after it collapses to one column. For a mobile-friendly view of **one week** (receipt formula, day-by-day list, month trajectory, buckets), use the standalone HTML template [`weekly-snapshot.html`](weekly-snapshot.html) — same week boundaries **and** the same running-balance / bucket set-aside math as the Week column, documented in [WEEKLY_SNAPSHOT.md](WEEKLY_SNAPSHOT.md). Offer it when the user is on a phone or asks for "this week." The Page itself stays the full calendar; do not replace it.

