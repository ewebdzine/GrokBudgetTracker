import { Page, Section, Text, Table, Bars, useState } from "grok/canvas";

// GrokBudgetTracker Monthly Budget, calendar view. Grok replaces MONTHS / AS_OF / DEFAULT_KEY from Supabase
// (see templates/MONTHLY_CALENDAR.md). Week column Out/Running include bucket set-aside (same math as weekly-snapshot.html).
// This copy holds FAKE sample data only. Keep the component code unchanged.

type Inc = { n: string; d: string | null; amt: number; rec: boolean; kind: string };
// st: "unpaid" | "paid" | "cleared". pd = paid date. pf = optional paid-from label (e.g. "Rewards card"). bal = optional remaining-balance note.
type Bill = { n: string; due: string | null; budget?: number; amt: number; st: string; pd: string | null; pf: string | null; bal?: string; ap?: boolean };
type Bucket = { n: string; planned: number; spent: number };
// bd = daily bucket spend, keyed by day of month (display only, never added to the weekly In/Out/Running).
type Month = { label: string; year: number; month: number; today: number | null; past: boolean; income: Inc[]; fixed: Bill[]; oneoffs: Bill[]; buckets: Bucket[]; notes: string[]; bd?: Record<string, { n: string; a: number }[]> };

const AS_OF = "Jan 14, 2026";
const DEFAULT_KEY = "2026-01";

// One entry per month, keyed YYYY-MM. Past months show actuals; the current month mixes paid and still-due.
const MONTHS: Record<string, Month> = {
  "2025-12": {
    label: "Dec 2025", year: 2025, month: 12, today: null, past: true,
    income: [
      { n: "Client A retainer", d: "2025-12-01", amt: 3000, rec: true, kind: "income" },
      { n: "Part-time paycheck", d: "2025-12-12", amt: 900, rec: true, kind: "income" },
      { n: "Part-time paycheck", d: "2025-12-26", amt: 900, rec: true, kind: "income" },
      { n: "Client B retainer", d: "2025-12-15", amt: 1500, rec: true, kind: "income" },
    ],
    fixed: [
      { n: "Mortgage", due: "2025-12-01", budget: 1200, amt: 1200, st: "cleared", pd: "2025-12-01", pf: null },
      { n: "StreamMax", due: "2025-12-05", budget: 16, amt: 16, st: "cleared", pd: "2025-12-05", pf: null, ap: true },
      { n: "Sample Electric", due: "2025-12-12", budget: 140, amt: 165, st: "cleared", pd: "2025-12-11", pf: null, ap: true },
      { n: "Example Internet", due: "2025-12-18", budget: 70, amt: 70, st: "cleared", pd: "2025-12-18", pf: null },
      { n: "Auto insurance", due: "2025-12-20", budget: 110, amt: 110, st: "cleared", pd: "2025-12-19", pf: null },
      { n: "FitApp", due: "2025-12-24", budget: 10, amt: 10, st: "cleared", pd: "2025-12-24", pf: null },
    ],
    oneoffs: [
      { n: "Example Auto Repair", due: "2025-12-09", amt: 450, st: "cleared", pd: "2025-12-09", pf: null },
      { n: "Holiday gifts", due: "2025-12-20", amt: 300, st: "paid", pd: "2025-12-20", pf: "Rewards card" },
    ],
    buckets: [
      { n: "Groceries", planned: 500, spent: 540 },
      { n: "Fuel", planned: 250, spent: 210 },
      { n: "Food (eating out)", planned: 150, spent: 95 },
      { n: "Shopping", planned: 100, spent: 60 },
    ],
    notes: ["December is past, so paid bills sit on the day they were actually paid and show the amount charged."],
  },
  "2026-01": {
    label: "Jan 2026", year: 2026, month: 1, today: 14, past: false,
    income: [
      { n: "Client A retainer", d: "2026-01-02", amt: 3000, rec: true, kind: "income" },
      { n: "Part-time paycheck", d: "2026-01-09", amt: 620, rec: true, kind: "income" },
      { n: "Client B retainer (expected)", d: "2026-01-15", amt: 1500, rec: false, kind: "income" },
      { n: "Part-time paycheck (expected)", d: "2026-01-23", amt: 620, rec: false, kind: "income" },
    ],
    fixed: [
      { n: "Mortgage", due: "2026-01-01", budget: 1200, amt: 1200, st: "cleared", pd: "2026-01-02", pf: null },
      { n: "StreamMax", due: "2026-01-05", budget: 16, amt: 16, st: "cleared", pd: "2026-01-05", pf: null, ap: true },
      { n: "Sample Electric", due: "2026-01-12", budget: 140, amt: 152, st: "cleared", pd: "2026-01-12", pf: null, ap: true },
      { n: "Example Internet", due: "2026-01-18", budget: 70, amt: 70, st: "unpaid", pd: null, pf: null },
      { n: "Auto insurance", due: "2026-01-20", budget: 110, amt: 110, st: "unpaid", pd: null, pf: null },
      { n: "FitApp", due: "2026-01-24", budget: 10, amt: 10, st: "unpaid", pd: null, pf: null },
      { n: "Sample Water", due: null, budget: 40, amt: 40, st: "unpaid", pd: null, pf: null },
    ],
    oneoffs: [
      { n: "Sample Clinic", due: "2026-01-08", amt: 100, st: "paid", pd: "2026-01-08", pf: null, bal: "Sample Clinic balance ~$200 after this payment" },
      { n: "Example Dental", due: "2026-01-25", amt: 180, st: "unpaid", pd: null, pf: null },
      { n: "Example HVAC repair", due: "2026-01-26", amt: 3900, st: "unpaid", pd: null, pf: null },
    ],
    buckets: [
      { n: "Groceries", planned: 500, spent: 0 },
      { n: "Fuel", planned: 250, spent: 0 },
      { n: "Food (eating out)", planned: 150, spent: 0 },
      { n: "Shopping", planned: 100, spent: 0 },
    ],
    notes: ["Paid bills sit on the day they were paid and show the amount charged; unpaid bills sit on their due date.", "Bills with no due day go in the undated strip under the calendar."],
  },
};

// Daily bucket spending (display only). Summed per bucket per day from transactions matched to a bucket.
MONTHS["2025-12"].bd = { "3": [{ n: "Groceries", a: 140 }], "6": [{ n: "Fuel", a: 55 }, { n: "Food (eating out)", a: 30 }], "10": [{ n: "Groceries", a: 120 }, { n: "Shopping", a: 60 }], "15": [{ n: "Fuel", a: 50 }], "17": [{ n: "Groceries", a: 150 }, { n: "Food (eating out)", a: 40 }], "22": [{ n: "Fuel", a: 60 }], "27": [{ n: "Groceries", a: 130 }, { n: "Food (eating out)", a: 25 }], "30": [{ n: "Fuel", a: 45 }] };
MONTHS["2026-01"].bd = { "3": [{ n: "Groceries", a: 120 }, { n: "Fuel", a: 45 }], "7": [{ n: "Food (eating out)", a: 35 }], "10": [{ n: "Groceries", a: 110 }, { n: "Shopping", a: 40 }], "13": [{ n: "Fuel", a: 50 }, { n: "Food (eating out)", a: 25 }] };

const fmt = (n: number) => "$" + Math.abs(n).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const signed = (n: number) => (n < 0 ? "−" : "+") + fmt(n);
// Week column (and shared snapshot math) show whole dollars so the In − Out = Net / Running lines add up on screen.
const dollars = (n: number) => Math.round(n);
const fmtD = (n: number) => "$" + Math.abs(dollars(n)).toLocaleString("en-US");
const signedD = (n: number) => (n < 0 ? "−" : "+") + fmtD(n);
const MON = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"];
const dayLabel = (iso: string | null) => { if (!iso) return "—"; const [, m, d] = iso.split("-"); return MON[Number(m) - 1] + " " + Number(d); };
const isPaid = (b: Bill) => b.st !== "unpaid";

type CalItem = { l: string; a: number; s: "+" | "-"; d: boolean; note?: string };

// Day of month an item lands on, or null if it belongs in the undated strip.
function placeDay(m: Month, iso: string | null): number | null {
  if (!iso) return null;
  const [y, mo, d] = iso.split("-").map(Number);
  return y === m.year && mo === m.month ? d : null;
}

// Bucket spent comes from the per-day transaction data (m.bd) when present, so the bars and the calendar always agree.
function spentOf(m: Month, b: Bucket): number {
  if (!m.bd) return b.spent;
  let t = 0;
  Object.values(m.bd).forEach((list) => list.forEach((x) => { if (x.n === b.n) t += x.a; }));
  return Math.round(t * 100) / 100;
}

function dayBucketTotal(m: Month, d: number): number {
  return ((m.bd || {})[String(d)] || []).reduce((t, x) => t + x.a, 0);
}

// Same bucket set-aside math as templates/weekly-snapshot.html.
// remaining is computed precisely, then rounded to whole dollars and split across current+future weeks
// (remainder to the last week) so the Week column adds up on screen. Past weeks use actual spend, rounded.
function bucketRemaining(m: Month): number {
  const today = m.today;
  const byName: Record<string, { planned: number; spent: number }> = {};
  m.buckets.forEach((b) => { byName[b.n] = { planned: b.planned, spent: 0 }; });
  Object.entries(m.bd || {}).forEach(([d, list]) => {
    const day = Number(d);
    if (today == null || day <= today) list.forEach((x) => { if (byName[x.n]) byName[x.n].spent += x.a; });
  });
  if (!m.bd && today == null) m.buckets.forEach((b) => { byName[b.n].spent = b.spent; });
  let rem = 0;
  Object.values(byName).forEach((b) => { rem += Math.max(0, b.planned - b.spent); });
  return Math.round(rem * 100) / 100;
}
function splitAlloc(remaining: number, n: number): number[] {
  // Whole dollars; last week gets the remainder so displayed parts sum to Math.round(remaining).
  if (n <= 0) return [];
  const total = Math.round(remaining);
  const base = Math.floor(total / n);
  const out = Array(n).fill(base) as number[];
  out[n - 1] = total - base * (n - 1);
  return out;
}
function weekBucketLines(m: Month, weeks: number[][], dim: number): { amount: number; mode: "spent" | "est"; remaining: number; weeksLeft: number }[] {
  let cur = 0;
  if (m.today != null) {
    for (let i = 0; i < weeks.length; i++) {
      if (weeks[i].some((d) => d === m.today)) { cur = i; break; }
    }
  }
  const useAlloc = !m.past && m.today != null;
  const rem = useAlloc ? bucketRemaining(m) : 0;
  const weeksLeft = useAlloc ? weeks.length - cur : 0;
  const allocs = useAlloc ? splitAlloc(rem, weeksLeft) : [];
  return weeks.map((wdays, wi) => {
    let actual = 0;
    wdays.forEach((d) => { if (d >= 1 && d <= dim) actual += dayBucketTotal(m, d); });
    if (useAlloc && wi >= cur) return { amount: allocs[wi - cur], mode: "est" as const, remaining: rem, weeksLeft };
    return { amount: dollars(actual), mode: "spent" as const, remaining: rem, weeksLeft };
  });
}

function compute(m: Month) {
  const days: Record<number, CalItem[]> = {};
  const undated: CalItem[] = [];
  const add = (day: number | null, it: CalItem) => { if (day === null) undated.push(it); else (days[day] = days[day] || []).push(it); };
  m.income.forEach((x) => add(placeDay(m, x.d), { l: x.n, a: x.amt, s: "+", d: x.rec }));
  [...m.fixed, ...m.oneoffs].forEach((b) => add(placeDay(m, isPaid(b) && b.pd ? b.pd : b.due), { l: b.n, a: b.amt, s: "-", d: isPaid(b), note: b.bal }));
  const sum = (a: { amt: number }[]) => a.reduce((t, x) => t + x.amt, 0);
  const income = sum(m.income), received = sum(m.income.filter((x) => x.rec));
  const fixed = sum(m.fixed), oneoffs = sum(m.oneoffs);
  const fixedPaid = sum(m.fixed.filter(isPaid)), onePaid = sum(m.oneoffs.filter(isPaid));
  const planned = m.buckets.reduce((t, b) => t + b.planned, 0), spent = m.buckets.reduce((t, b) => t + spentOf(m, b), 0);
  const bucketsOut = m.past ? spent : Math.max(planned, spent);
  const net = income - fixed - oneoffs - bucketsOut;
  return { days, undated, income, received, fixed, oneoffs, fixedPaid, onePaid, planned, spent, bucketsOut, net };
}

const CSS = `
.cal{font-size:12px;width:100%}
.cal .hdr,.cal .wk{display:grid;grid-template-columns:repeat(7,1fr) 1.3fr;gap:3px;margin-bottom:3px}
.cal .hdr div{font-weight:600;text-align:center;padding:4px;color:#666}
.cal .day{border:1px solid #ddd;border-radius:6px;padding:4px;min-height:70px;background:#fff}
.cal .day.out{background:#f6f6f6;border-color:#eee}
.cal .day.today{border:2px solid #2563eb;background:#eff6ff}
.cal .dn{font-weight:700;margin-bottom:2px}
.cal .it{border-radius:4px;padding:1px 4px;margin:2px 0;line-height:1.25;word-break:break-word}
.cal .in.done{background:#16a34a;color:#fff}
.cal .in.open{border:1px dashed #16a34a;color:#15803d}
.cal .ou.done{background:#fff5f5;border:1px solid #dc2626;color:#b91c1c}
.cal .ck{display:inline-flex;align-items:center;justify-content:center;width:12px;height:12px;border-radius:50%;background:#dc2626;color:#fff;font-size:8px;font-weight:700;margin-right:3px;vertical-align:-1px}
.cal .bk{color:#b91c1c;font-size:11px;line-height:1.2;margin:1px 0 1px 4px}
.cal .ou.open{border:1px dashed #dc2626;color:#b91c1c;opacity:.85}
.cal .sum{border-radius:6px;padding:6px;background:#f1f5f9;border:1px solid #cbd5e1}
.cal .sum.neg{background:#fee2e2;border-color:#f87171}
.cal .sum.pos{background:#dcfce7;border-color:#4ade80}
.cal .sum b{display:block;margin-bottom:2px}
.cal .wl{display:none}
.cal .legend{margin:6px 0;color:#555}
.msw{display:inline-flex;border:1px solid #cbd5e1;border-radius:8px;overflow:hidden;margin-bottom:8px}
.msw button{border:0;padding:6px 14px;background:#fff;cursor:pointer;font-size:13px}
.msw button.on{background:#1e293b;color:#fff;font-weight:600}
@media (max-width:700px){
 .cal .hdr{display:none}
 .cal .wk{grid-template-columns:1fr}
 .cal .day.out,.cal .day.empty{display:none}
 .cal .day{min-height:0}
 .cal .wl{display:block;font-weight:700;margin-top:10px}
}
`;

const PALETTE = [
  { background: "#fff5f5", borderColor: "#f5c2c2" },
  { background: "#fde0e0", borderColor: "#f5c2c2" },
  { background: "#f7b3b3", borderColor: "#ec8080" },
  { background: "#ec8080", borderColor: "#d95c5c" },
];

function Calendar({ m }: { m: Month }) {
  const c = compute(m);
  const DAYS = c.days;
  const mon = MON[m.month - 1];
  const first = new Date(m.year, m.month - 1, 1).getDay();
  const dim = new Date(m.year, m.month, 0).getDate();
  const weeks: number[][] = [];
  for (let start = 1 - first; start <= dim; start += 7) weeks.push([0,1,2,3,4,5,6].map((i) => start + i));
  const bkLines = weekBucketLines(m, weeks, dim);
  const runs: number[] = [];
  const weekStats = weeks.map((days, wi) => {
    let inn = 0, billOut = 0;
    days.forEach((d) => (DAYS[d] || []).forEach((x) => (x.s === "+" ? (inn += x.a) : (billOut += x.a))));
    const bk = bkLines[wi];
    inn = dollars(inn);
    const out = dollars(billOut) + bk.amount;
    return { inn, billOut: dollars(billOut), out, bk };
  });
  let acc = 0;
  weekStats.forEach((s) => { acc = acc + s.inn - s.out; runs.push(acc); });
  // Step palette: first negative week = step 1; each worse week moves up one step (cap); no worse keeps the step.
  const levels: number[] = [];
  let prevStep = 0, prevBal = 0;
  runs.forEach((r) => {
    let st = 0;
    if (r < 0) { if (prevStep === 0) st = 1; else if (r < prevBal) st = Math.min(PALETTE.length, prevStep + 1); else st = prevStep; }
    levels.push(st); prevStep = st; prevBal = r;
  });
  const undatedTotal = c.undated.reduce((t, x) => t + (x.s === "+" ? x.a : -x.a), 0);
  const remLabel = (!m.past && m.today != null)
    ? ` Week Out includes bucket set-aside: ${fmtD(bucketRemaining(m))} left ÷ ${weeks.length - weekStats.findIndex((_, i) => weeks[i].some((d) => d === m.today))} weeks left (current + future); past weeks use actual spend.`
    : " Week Out includes actual bucket spend for each week.";
  return (
    <div className="cal">
      <style>{CSS}</style>
      <div className="legend">Solid / ✓ = paid, cleared or received. Dashed = unpaid or expected.{m.today ? ` Blue box = today (${mon} ${m.today}).` : ""} Running balance is net from {mon} 1, starting at $0 (income − bills − weekly bucket set-aside).{remLabel} Daily bucket lines under each day stay display-only.</div>
      <div className="hdr">{["Sun","Mon","Tue","Wed","Thu","Fri","Sat","Week"].map((d) => <div key={d}>{d}</div>)}</div>
      {weeks.map((days, wi) => {
        const { inn, out, bk } = weekStats[wi];
        const bal = runs[wi];
        const firstIn = Math.max(days[0], 1), lastIn = Math.min(days[6], dim);
        const sh = bal < 0 ? PALETTE[Math.max(1, levels[wi]) - 1] : null;
        const bkNote = bk.mode === "est" ? `incl. ${fmtD(bk.amount)} buckets est.` : `incl. ${fmtD(bk.amount)} buckets`;
        return (
          <div key={wi}>
            <div className="wl">Week {wi + 1}: {mon} {firstIn}–{lastIn}</div>
            <div className="wk">
              {days.map((d) => {
                const inMonth = d >= 1 && d <= dim;
                const items = inMonth ? DAYS[d] || [] : [];
                const bds = inMonth ? (m.bd || {})[String(d)] || [] : [];
                const isToday = inMonth && d === m.today;
                const cls = "day" + (!inMonth ? " out" : "") + (isToday ? " today" : "") + (items.length === 0 && bds.length === 0 ? " empty" : "");
                return (
                  <div key={d} className={cls}>
                    {inMonth && <div className="dn">{mon} {d}{isToday ? " · Today" : ""}</div>}
                    {items.map((x: CalItem, i: number) => (
                      <div key={i} className={"it " + (x.s === "+" ? "in" : "ou") + (x.d ? " done" : " open")}>
                        {x.d ? (x.s === "-" ? <span className="ck">✓</span> : "✓ ") : ""}{x.s === "+" ? "+" : "−"}{fmt(x.a)} {x.l}
                        {x.note && <div style={{ fontSize: 10, opacity: 0.85 }}>{x.note}</div>}
                      </div>
                    ))}
                    {bds.map((b, i) => <div key={"b" + i} className="bk">{b.n} −{fmt(b.a)}</div>)}
                  </div>
                );
              })}
              <div className={"sum" + (bal < 0 ? " neg" : " pos")} style={sh ? { background: sh.background, borderColor: sh.borderColor } : undefined}>
                <b>Week {wi + 1}</b>
                <div style={{ color: "#15803d" }}>In +{fmtD(inn)}</div>
                <div style={{ color: "#b91c1c" }}>Out −{fmtD(out)}</div>
                <div style={{ color: "#64748b", fontSize: 11 }}>{bkNote}</div>
                <div>Net {signedD(inn - out)}</div>
                <div><b style={{ display: "inline" }}>Running {signedD(bal)}</b></div>
              </div>
            </div>
          </div>
        );
      })}
      <div className="sum" style={{ marginTop: 6 }}>
        <b>Undated / anytime (not on a day)</b>
        {c.undated.length === 0 ? <div>None.</div> : <div>{c.undated.map((x, i) => <span key={i} style={{ color: x.s === "+" ? "#15803d" : "#b91c1c" }}>{i > 0 ? " · " : ""}{x.d ? "✓ " : ""}{x.s === "+" ? "+" : "−"}{fmt(x.a)} {x.l}</span>)}</div>}
        {c.undated.length > 0 && <div>Undated total {signed(undatedTotal)}</div>}
      </div>
      <div className="sum" style={{ marginTop: 6 }}>
        <b>Spending buckets: {fmt(c.planned)} budgeted, {fmt(c.spent)} spent, {c.planned - c.spent >= 0 ? fmt(c.planned - c.spent) + " left" : fmt(c.spent - c.planned) + " over"}</b>
        <div>Week-by-week running (with bucket set-aside) ends at {signedD(runs[runs.length - 1] || 0)}. After undated items and full-month buckets ({m.past ? "actual spend" : "budgeted"}), the month's {m.past ? "actual" : "projected"} net is {signed(c.net)}.</div>
      </div>
    </div>
  );
}

function MonthView({ m }: { m: Month }) {
  const c = compute(m);
  const mon = MON[m.month - 1];
  const fixedUnpaid = c.fixed - c.fixedPaid, oneUnpaid = c.oneoffs - c.onePaid;
  const fixedName = (b: Bill) => (b.bal ? `${b.n} — ${b.bal}` : b.n) + (b.ap ? " · Autopay" : "");
  const statusCell = (b: Bill) => isPaid(b)
    ? { text: (b.st === "cleared" ? "Cleared" : "Paid") + (b.pd ? " " + dayLabel(b.pd) : "") + (b.pf ? ", " + b.pf : "") + (b.budget !== undefined && Math.abs(b.budget - b.amt) > 0.005 ? ` (budget ${fmt(b.budget)})` : ""), tone: "success" as const }
    : "Unpaid";
  return (
    <>
      <Section heading={`${m.label} at a glance`} caption={`As of ${AS_OF}.${m.past ? " Actuals: paid amounts on paid dates, received income." : ""}`}>
        <Calendar m={m} />
      </Section>
      <Section heading="Summary">
        <Table columns={["Line", "Amount"]} emphasis={4} rows={[
          [m.past ? "Income received" : `Income (${fmt(c.received)} received, ${fmt(c.income - c.received)} expected)`, fmt(c.income)],
          ["Fixed bills", "−" + fmt(c.fixed)],
          ["One-off bills", "−" + fmt(c.oneoffs)],
          [m.past ? "Spending buckets (actual spend)" : "Spending buckets (budgeted)", "−" + fmt(c.bucketsOut)],
          [m.past ? "Net" : "Projected net", { text: signed(c.net), tone: c.net < 0 ? "danger" : "success" }],
        ]} />
        <Table columns={["Bills", "Paid / cleared", "Unpaid, still due"]} rows={[
          ["Fixed", fmt(c.fixedPaid), fmt(fixedUnpaid)],
          ["One-off", fmt(c.onePaid), fmt(oneUnpaid)],
          ["Total", fmt(c.fixedPaid + c.onePaid), { text: fmt(fixedUnpaid + oneUnpaid), tone: fixedUnpaid + oneUnpaid > 0 ? "danger" : "success" }],
        ]} />
        {m.notes.map((n, i) => <Text key={i}>{n}</Text>)}
      </Section>
      <Section heading="Income">
        <Table columns={["Date", "Source", "Amount", "Status"]} rows={[
          ...m.income.map((x) => [dayLabel(x.d), x.n, fmt(x.amt), x.rec ? { text: "Received", tone: "success" as const } : "Expected"]),
          ["Total", "", fmt(c.income), ""],
        ]} />
      </Section>
      <Section heading="Fixed bills">
        <Table columns={["Due", "Bill", "Amount", "Status"]} rows={[
          ...m.fixed.map((b) => [b.due ? dayLabel(b.due) : "No due day", fixedName(b), fmt(b.amt), statusCell(b)]),
          ["Total", `${m.fixed.length} bills`, fmt(c.fixed), `${fmt(c.fixedPaid)} paid · ${fmt(fixedUnpaid)} left`],
        ]} />
        <Text>Paid bills show the actual amount charged.</Text>
      </Section>
      <Section heading="One-off bills">
        <Table columns={["Bill", "Due", "Amount", "Status"]} rows={[
          ...m.oneoffs.map((b) => [b.ap ? `${b.n} · Autopay` : b.n, dayLabel(b.due), fmt(b.amt), statusCell(b)]),
          ["Total", "", fmt(c.oneoffs), `${fmt(oneUnpaid)} left`],
        ]} />
      </Section>
      <Section heading="Spending buckets" caption={`Budgeted vs. spent in ${mon}. ${fmt(c.spent)} of ${fmt(c.planned)} spent.`}>
        <Bars bars={m.buckets.map((b0) => ({ ...b0, spent: spentOf(m, b0) })).map((b) => ({ label: b.n, value: Math.max(b.planned, b.spent), display: `${fmt(b.planned)} · ${fmt(b.spent)} spent` + (b.spent > b.planned ? ` · ${fmt(b.spent - b.planned)} over` : ` · ${fmt(b.planned - b.spent)} left`) }))} />
      </Section>
    </>
  );
}

export default function App() {
  const keys = Object.keys(MONTHS).sort();
  const [key, setKey] = useState(DEFAULT_KEY);
  const m = MONTHS[key];
  return (
    <Page title="Monthly Budget — Sample" width="wide" summary={`Sample data only. Calendar view of each month with a month switch. Status as of ${AS_OF}. On a phone, prefer the Weekly snapshot HTML (templates/weekly-snapshot.html) — same week math, one week at a time.`} sources={["GrokBudgetTracker (Supabase) — sample data"]}>
      <div className="msw">
        <style>{CSS}</style>
        {keys.map((k) => <button key={k} className={k === key ? "on" : ""} onClick={() => setKey(k)}>{MONTHS[k].label}</button>)}
      </div>
      <Text>On a phone the month grid is hard to read — use the Weekly snapshot (receipt formula + trajectory). Same week math and running balance as the Week column below.</Text>
      <MonthView m={m} />
    </Page>
  );
}
