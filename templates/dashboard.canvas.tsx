import { Page, Section, Metrics, Table, Bars, Segmented, Grid, Rows, Callout, Text, Properties, useState } from "grok/canvas";

// GrokBudgetTracker monthly dashboard. Grok replaces DATA each month from Supabase (see templates/DASHBOARD.md).
// This copy holds FAKE sample data only.
const DATA = {
  month: "January 2026",
  asOf: "1/14/2026",
  income: [
    { source: "Client A retainer", frequency: "monthly", expected: 3000, received: 3000 },
    { source: "Client B retainer", frequency: "monthly", expected: 1500, received: 0 },
    { source: "Part-time paycheck", frequency: "biweekly", expected: 1860, received: 620 },
  ],
  bills: [
    { name: "Mortgage", kind: "Recurring", category: "Housing", due: "1/1", amount: 1200, status: "cleared", autopay: false },
    { name: "Streaming", kind: "Recurring", category: "Subscriptions", due: "1/5", amount: 16, status: "cleared", autopay: true },
    { name: "Electric", kind: "Recurring", category: "Utilities", due: "1/12", amount: 140, status: "cleared", autopay: true },
    { name: "Internet", kind: "Recurring", category: "Utilities", due: "1/18", amount: 70, status: "unpaid", autopay: false },
    { name: "Auto insurance", kind: "Recurring", category: "Insurance", due: "1/20", amount: 110, status: "unpaid", autopay: false },
    { name: "Example Dental", kind: "One-off", category: "Medical", due: "1/25", amount: 180, status: "unpaid", autopay: false },
  ],
  buckets: [
    { name: "Groceries", budget: 500, spent: 310 },
    { name: "Fuel", budget: 250, spent: 120 },
    { name: "Food (eating out)", budget: 150, spent: 95 },
    { name: "Shopping", budget: 100, spent: 40 },
  ],
  review: [
    { account: "Bills checking (…1111)", items: 2, total: -162.5, skipped: 1, oldest: "1/12" },
    { account: "Spending card (…2222)", items: 3, total: -61.2, skipped: 0, oldest: "1/13" },
  ],
  debts: [
    { order: 1, name: "Store card", apr: 24.99, min: 35, balance: 900, clears: "Jun 2026" },
    { order: 2, name: "Payoff card", apr: 21.5, min: 90, balance: 4200, clears: "Aug 2027" },
    { order: 3, name: "Auto loan", apr: 6.9, min: 320, balance: 11000, clears: "Jun 2028" },
  ],
  snowball: { extra: 200, months: 29, debtFree: "Jun 2028", interest: 2061.15 },
  // November and December only. budget and remaining are null when that person has no sub-budget.
  christmasByPerson: [] as { name: string; relationship?: string; spent: number; budget?: number | null; remaining?: number | null }[],
  christmasBudget: null as null | { planned: number; spent: number; remaining: number; unassigned?: number; over_total?: boolean },
};

const money = (n: number) => (n < 0 ? "-" : "") + "$" + Math.abs(n).toLocaleString("en-US", { minimumFractionDigits: n % 1 ? 2 : 0, maximumFractionDigits: 2 });
const sum = (xs: number[]) => xs.reduce((a, b) => a + b, 0);

export default function BudgetDashboard() {
  const [billView, setBillView] = useState<"all" | "unpaid" | "paid">("all");
  const [billLayout, setBillLayout] = useState<"list" | "week">("list");
  const [spendView, setSpendView] = useState<"buckets" | "income">("buckets");

  const incExp = sum(DATA.income.map((i) => i.expected));
  const incRec = sum(DATA.income.map((i) => i.received));
  const paid = DATA.bills.filter((b) => b.status !== "unpaid");
  const unpaid = DATA.bills.filter((b) => b.status === "unpaid");
  const billsTotal = sum(DATA.bills.map((b) => b.amount));
  const budget = sum(DATA.buckets.map((b) => b.budget));
  const spent = sum(DATA.buckets.map((b) => b.spent));
  const leftOver = incRec - billsTotal - budget;
  const reviewCount = sum(DATA.review.map((r) => r.items));
  const shownBills = billView === "all" ? DATA.bills : billView === "paid" ? paid : unpaid;
  // Week of the month from the M/D due date: 1-7, 8-14, 15-21, 22-end (29-31 fold into week 4).
  const weekOf = (due: string) => Math.min(4, Math.floor((Number(due.split("/")[1]) - 1) / 7) + 1);
  const WEEKS = [
    { n: 1, range: "1st–7th" },
    { n: 2, range: "8th–14th" },
    { n: 3, range: "15th–21st" },
    { n: 4, range: "22nd–end" },
  ];
  const year = Number(DATA.month.split(" ")[1]);
  const dayLabel = (due: string) => {
    const [mo, d] = due.split("/").map(Number);
    return `${new Date(year, mo - 1, d).toLocaleDateString("en-US", { weekday: "short" })} ${due}`;
  };
  const dueKey = (due: string) => due.split("/").map(Number).reduce((a, b) => a * 100 + b, 0);
  const billKind = (b: (typeof DATA.bills)[number]) =>
    (b.category ? `${b.kind}: ${b.category}` : b.kind) + (b.autopay ? " · Autopay" : "");
  const billRow = (b: (typeof DATA.bills)[number]) => [
    b.name,
    billKind(b),
    b.due,
    money(b.amount),
    b.status === "unpaid" ? { text: `Due ${b.due}`, tone: "warning" as const } : { text: b.status === "cleared" ? "Cleared" : "Paid", tone: "success" as const },
  ];

  return (
    <Page
      title={`Budget Dashboard — Sample (${DATA.month})`}
      summary={`Sample data only. Status as of ${DATA.asOf}. Grok refreshes this Page each month; the PDFs are the printable version.`}
      width="wide"
    >
      <Text>{leftOver < 0 ? `Planned spending is ${money(-leftOver)} more than the income received so far.` : `After bills and bucket budgets, ${money(leftOver)} of the income received so far is left over.`}</Text>
      <Metrics
        metrics={[
          { value: money(incRec), label: "Income received", detail: `of ${money(incExp)} expected` },
          { value: `${paid.length} paid · ${unpaid.length} unpaid`, label: "Bills", detail: `${money(sum(unpaid.map((b) => b.amount)))} still due`, tone: unpaid.length ? "warning" : "success" },
          { value: money(spent), label: "Bucket spending", detail: `of ${money(budget)} budgeted`, tone: spent > budget ? "danger" : undefined },
          { value: money(leftOver), label: "Left over (planned)", detail: "received − bills − buckets", tone: leftOver < 0 ? "danger" : "success" },
        ]}
      />

      <Grid columns={2}>
        <Section heading="Bills" caption={`${DATA.bills.length} this month · ${money(billsTotal)} planned`} actions={
          <>
            <Segmented value={billLayout} onChange={setBillLayout} options={[
              { value: "list", label: "List" },
              { value: "week", label: "By week" },
            ]} />
            <Segmented value={billView} onChange={setBillView} options={[
              { value: "all", label: "All", count: DATA.bills.length },
              { value: "unpaid", label: "Unpaid", count: unpaid.length },
              { value: "paid", label: "Paid", count: paid.length },
            ]} />
          </>
        }>
          {billLayout === "list" ? (
            <Table
              columns={["Bill", "Type", "Due", "Amount", "Status"]}
              align={["start", "start", "start", "end", "start"]}
              rows={shownBills.map(billRow)}
            />
          ) : (
            WEEKS.map((w) => {
              const all = DATA.bills.filter((b) => weekOf(b.due) === w.n);
              const shown = shownBills.filter((b) => weekOf(b.due) === w.n);
              const due = sum(all.filter((b) => b.status === "unpaid").map((b) => b.amount));
              return (
                <Section key={w.n} heading={`Week ${w.n} · ${w.range}`} caption={`${money(sum(all.map((b) => b.amount)))} total · ${due ? `${money(due)} unpaid` : "all paid"}`}>
                  {shown.length ? (
                    <Rows rows={[...shown].sort((x, y) => dueKey(x.due) - dueKey(y.due)).map((b) => ({
                      title: `${dayLabel(b.due)} · ${b.name}`,
                      detail: (b.category ? `${b.kind === "One-off" ? "One-off" : "Fixed"} · ${b.category}` : (b.kind === "One-off" ? "One-off" : "Fixed")) + (b.autopay ? " · Autopay" : ""),
                      meta: money(b.amount),
                      status: b.status === "unpaid" ? { label: "Unpaid", tone: "warning" } : { label: b.status === "cleared" ? "Cleared" : "Paid", tone: "success" },
                    }))} />
                  ) : (
                    <Text>{all.length ? "No bills match this filter." : "No bills due this week."}</Text>
                  )}
                </Section>
              );
            })
          )}
        </Section>

        <Section heading={spendView === "buckets" ? "Budget buckets" : "Income"} caption={spendView === "buckets" ? `${money(spent)} of ${money(budget)} spent` : `${money(incRec)} of ${money(incExp)} received`} actions={
          <Segmented value={spendView} onChange={setSpendView} options={[{ value: "buckets", label: "Buckets" }, { value: "income", label: "Income" }]} />
        }>
          {spendView === "buckets" ? (
            <Bars bars={DATA.buckets.map((b) => ({ label: b.name, value: b.budget > 0 ? Math.round((100 * b.spent) / b.budget) : 0, display: `${money(b.spent)} of ${money(b.budget)}`, meta: b.spent > b.budget ? `${money(b.spent - b.budget)} over` : `${money(b.budget - b.spent)} left` }))} emphasis="none" />
          ) : (
            <Table
              columns={["Source", "Frequency", "Expected", "Received", "Status"]}
              align={["start", "start", "end", "end", "start"]}
              rows={DATA.income.map((i) => [
                i.source, i.frequency, money(i.expected), money(i.received),
                i.received >= i.expected ? { text: "Received", tone: "success" } : i.received > 0 ? { text: `${money(i.expected - i.received)} to come`, tone: "warning" } : { text: "Not in yet", tone: "warning" },
              ])}
            />
          )}
        </Section>
      </Grid>

      <Grid columns={2}>
        <Section heading="Needs review" caption={`${reviewCount} transactions waiting for the Daily Transaction Review`}>
          <Rows rows={DATA.review.map((r) => ({
            title: r.account,
            detail: `${r.items} transactions · ${money(r.total)}${r.skipped ? ` · ${r.skipped} skipped earlier` : ""}`,
            meta: `oldest ${r.oldest}`,
            status: { label: `${r.items} to review`, tone: "warning" },
          }))} />
        </Section>

        <Section heading="Debt snowball" caption={`${money(sum(DATA.debts.map((d) => d.balance)))} owed · +${money(DATA.snowball.extra)}/mo extra`}>
          <Properties items={[
            { label: "Debt-free", value: `${DATA.snowball.debtFree} (${DATA.snowball.months} months)` },
            { label: "Interest along the way", value: money(DATA.snowball.interest) },
          ]} />
          <Table
            columns={["#", "Debt", "APR", "Minimum", "Balance", "Clears"]}
            align={["start", "start", "end", "end", "end", "start"]}
            emphasis={0}
            rows={DATA.debts.map((d) => [String(d.order), d.name, `${d.apr.toFixed(2)}%`, money(d.min), money(d.balance), d.clears])}
          />
        </Section>
      </Grid>

      {DATA.christmasByPerson.length > 0 && (
        <Section
          heading="Christmas by person"
          caption={
            DATA.christmasBudget
              ? `${money(DATA.christmasBudget.spent)} spent of ${money(DATA.christmasBudget.planned)} · ${money(DATA.christmasBudget.remaining)} left in the total${DATA.christmasBudget.over_total ? " · sub-budgets are over the total" : ""}`
              : `${DATA.month} · inside the Christmas total`
          }
        >
          <Table
            columns={["Person", "Relationship", "Budget", "Spent", "Left"]}
            align={["start", "start", "end", "end", "end"]}
            rows={DATA.christmasByPerson.map((p) => [
              p.name,
              p.relationship || "",
              p.budget == null ? "—" : money(p.budget),
              money(p.spent),
              p.remaining == null ? "—" : money(p.remaining),
            ])}
          />
          <Text>
            {DATA.christmasBudget
              ? `Person amounts sit inside the ${money(DATA.christmasBudget.planned)} Christmas total. ${money(DATA.christmasBudget.unassigned ?? 0)} of that total is not given to anyone. A dash means no sub-budget. That spending still counts toward the total.`
              : "Person amounts sit inside the Christmas total. A dash means no sub-budget. That spending still counts toward the total."}
          </Text>
        </Section>
      )}

      <Callout tone="info" lead="Printable version">
        <Text>Ask Grok for this month's PDFs (Monthly Budget Plan and Where the Money Went) to print or file.</Text>
      </Callout>
    </Page>
  );
}
