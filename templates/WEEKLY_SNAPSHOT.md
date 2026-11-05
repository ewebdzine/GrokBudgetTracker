# Weekly snapshot (phone-first)

`weekly-snapshot.html` is a standalone HTML page for **one week** of the Monthly Budget calendar. It exists because the full month grid is hard to read on a phone. Week boundaries **and** the running-balance math match [`monthly-calendar.canvas.tsx`](monthly-calendar.canvas.tsx) / [MONTHLY_CALENDAR.md](MONTHLY_CALENDAR.md).

The file in this repo holds **fake sample data** only (Jan 2026). Each refresh Grok replaces the JSON in `#data` (or sets `window.WEEKLY_DATA` before load).

## Receipt formula
Right-aligned amounts, stacked like a receipt:

```
Carried in (running at start of week)     $X
+ This week's income                     +$X
− Fixed bills                            −$X
− One-off bills                          −$X
− Buckets set aside (est.) / spent       −$X
────────────────────────────────────────
= Balance at end of week                  $X   (green if ≥ 0, red if negative)
This week alone: ±$X
```

### Bucket line (same as the calendar Week column)
Buckets are money already set aside. The week line is **not** raw daily spend for the current and future weeks:

| Week | Bucket line | Label |
|---|---|---|
| Completed past weeks | Actual spend from `bd` that week | **Buckets spent** |
| Current week + future weeks | `remaining ÷ weeksLeft` | **Buckets set aside (est.)** with subtext `$X left in buckets ÷ N weeks left` |

- `remaining` = Σ over buckets of `max(0, planned − spend-to-date as of today)`. Over-limit buckets contribute 0 (never negative).
- `weeksLeft` = number of weeks from the current week through the end of the month (includes this week).
- Remaining is computed precisely, then rounded to whole dollars and split across those weeks (the last week gets the remainder) so the receipt arithmetic adds up on screen. All receipt, trajectory, and calendar Week-column amounts display as whole dollars.
- Past months (`past: true` or no `today`): every week uses actual spend.
- Daily bucket lines under each day stay **display-only**; only the receipt / trajectory / calendar Week column use the weekly line above.

## What else it shows
- **Week header**: Week N · date range, Prev / Next, Today pill.
- **Day-by-day list**: income green, bills red; solid / ✓ = done; dashed = still due / expected.
- **Coming up before next paycheck** (current week only).
- **Month trajectory**: end-of-week balance with the same formula (solid through current, dashed ahead; red = tight week).
- **Buckets**: compact purple bars (limit marker / red-striped overflow).

Open with `?week=2` (1-based). Sample Week 5 ends negative (Example HVAC repair) so the trajectory and that week's receipt show red.

## How Grok fills it
Same month payload as the Monthly Budget calendar. Wrap it:

```json
{
  "as_of": "Jan 14, 2026",
  "title": "Weekly snapshot",
  "subtitle": "Jan 2026",
  "week": 3,
  "month": { "...same Month object as monthly-calendar..." }
}
```

| Field | Source |
|---|---|
| `as_of`, `title`, `subtitle` | Display only. |
| `week` | Optional 0-based index; default = week containing `month.today`. `?week=` is 1-based and wins. |
| `month.*` | See [MONTHLY_CALENDAR.md](MONTHLY_CALENDAR.md). `bd` feeds both daily display and the weekly bucket line. |

Read-only through the Supabase connector. Never put account numbers beyond the last 4, Plaid ids or keys in the data.

## When to show it
- User is on a phone / asks for "this week" / says the monthly calendar is hard to read.
- Daily huddle or low-balance follow-up when you want a shareable week graphic.

Render a PNG at ~390px (screenshot `.phone`). Keep real-user screenshots local; do not commit them.
