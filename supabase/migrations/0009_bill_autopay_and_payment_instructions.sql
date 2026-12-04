-- 0009_bill_autopay_and_payment_instructions.sql
-- Additive only. Adds three columns; does not drop, rewrite or delete any existing data.
-- Notes are never updated. A pay-online URL already saved as a single "pay: https://..." line
-- is copied into payment_url when that copy is unambiguous. Anything messy is left in notes,
-- and the Daily huddle still reads that line as a fallback.
--
-- Where the columns live, and why:
--   bill_templates  — autopay and how to pay describe the recurring bill itself. They stay the
--                     same every month, so they are not copied onto each bill_instances row.
--   one_off_bills   — an irregular bill has no template, so the same three columns live on the row.
-- bill_instances is unchanged. A legacy "pay: <url>" line may still be in its notes.

alter table public.bill_templates
  add column if not exists autopay boolean not null default false,
  add column if not exists payment_url text,
  add column if not exists payment_instructions text;

alter table public.one_off_bills
  add column if not exists autopay boolean not null default false,
  add column if not exists payment_url text,
  add column if not exists payment_instructions text;

comment on column public.bill_templates.autopay is
  'True when the vendor charges this bill automatically (autopay / auto-draft). The user does not pay it by hand.';
comment on column public.bill_templates.payment_url is
  'Where to pay, as the user said it: a URL or a site/portal name. A legacy pay: line in bill_instances.notes is only a fallback.';
comment on column public.bill_templates.payment_instructions is
  'Steps Grok recorded after a successful payment, in order: which password-manager login (by name only), where it clicked, which account or amount it chose, what it confirmed, and how it knew the payment went through. Empty until that first payment. Later payments follow these steps; Grok updates them when the site changes. Never store passwords, PINs, full card numbers, CVVs, one-time codes, or security answers.';
comment on column public.one_off_bills.autopay is
  'True when the vendor charges this one-off automatically. The user does not pay it by hand.';
comment on column public.one_off_bills.payment_url is
  'Where to pay, as the user said it: a URL or a site/portal name. A legacy pay: line in notes is only a fallback.';
comment on column public.one_off_bills.payment_instructions is
  'Steps Grok recorded after a successful payment, in order: which password-manager login (by name only), where it clicked, which account or amount it chose, what it confirmed, and how it knew the payment went through. Empty until that first payment. Never store passwords, PINs, full card numbers, CVVs, one-time codes, or security answers.';

-- One-offs: copy a single clean pay: URL into payment_url. Skip the row if notes hold
-- more than one pay: line, or the line is not exactly "pay:" plus one http(s) URL.
update public.one_off_bills o
set payment_url = (regexp_match(o.notes, '(?in)^[ \t]*pay:[ \t]+(https?://\S+)[ \t]*$'))[1]
where o.payment_url is null
  and o.notes is not null
  and (select count(*)::int from regexp_matches(o.notes, '(?in)^[ \t]*pay:[ \t]+\S+', 'g')) = 1
  and (regexp_match(o.notes, '(?in)^[ \t]*pay:[ \t]+(https?://\S+)[ \t]*$'))[1] is not null;

-- Recurring bills: copy onto the template only when every instance that has a pay: line
-- agrees on the same single http(s) URL. Disagreeing or messy notes are left alone.
with extracted as (
  select b.template_id,
         (select count(*)::int from regexp_matches(b.notes, '(?in)^[ \t]*pay:[ \t]+\S+', 'g')) as pay_lines,
         (regexp_match(b.notes, '(?in)^[ \t]*pay:[ \t]+(https?://\S+)[ \t]*$'))[1] as url
  from public.bill_instances b
  where b.notes is not null
    and exists (select 1 from regexp_matches(b.notes, '(?in)^[ \t]*pay:[ \t]+\S+', 'g'))
),
agreed as (
  select template_id, min(url) as url
  from extracted
  group by template_id
  having bool_and(pay_lines = 1)
     and bool_and(url is not null)
     and count(distinct url) = 1
)
update public.bill_templates t
set payment_url = a.url
from agreed a
where t.id = a.template_id
  and t.payment_url is null;

-- Snapshot: fixed bills pick up the template fields. one_offs are the whole row (to_jsonb),
-- so autopay, payment_url and payment_instructions appear there without being listed.
create or replace function public.dashboard_snapshot(p_month date)
returns jsonb language sql stable security invoker set search_path = '' as $$
select jsonb_build_object(
 'month', p_month,
 'summary', (select to_jsonb(s) from public.monthly_summary s where s.month=p_month),
 'balances', (select value from public.settings where key='balances'),
 'snowball', (select value from public.settings where key='snowball'),
 'income_sources', (select coalesce(jsonb_agg(to_jsonb(i) order by i.expected_amount desc),'[]') from public.income_sources i where active),
 'income_events', (select coalesce(jsonb_agg(to_jsonb(e) order by e.received_date),'[]') from public.income_events e where e.month=p_month),
 'bills', (select coalesce(jsonb_agg(jsonb_build_object(
    'kind','fixed','id',b.template_id,'name',t.name,'category',t.category,'due_date',b.due_date,
    'amount',b.amount,'paid_amount',b.paid_amount,'status',b.status,'unverified',t.unverified,
    'estimated',b.estimated,'notes',b.notes,'autopay',t.autopay,'payment_url',t.payment_url,
    'payment_instructions',t.payment_instructions
  ) order by b.due_date, t.name),'[]') from public.bill_instances b join public.bill_templates t on t.id=b.template_id where b.month=p_month),
 'one_offs', (select coalesce(jsonb_agg(to_jsonb(o) order by o.due_date),'[]') from public.one_off_bills o where o.month=p_month or (o.status='unpaid' and o.month<p_month)),
 'budgets', (select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'planned',m.planned,'spent',m.spent) order by s.sort),'[]') from public.budget_months m join public.spending_budgets s on s.id=m.budget_id where m.month=p_month),
 'transfers', (select coalesce(jsonb_agg(to_jsonb(x) order by x.date),'[]') from public.transfers x where x.month=p_month),
 'transactions', (select coalesce(jsonb_agg(jsonb_build_object('date',t.date,'amount',t.amount,'description',t.description,'category',t.category,'pending',t.pending,'matched',coalesce(bt.name,o.payee)) order by t.date desc, t.id),'[]')
    from public.transactions t left join public.bill_instances bi on bi.id=t.matched_bill_instance left join public.bill_templates bt on bt.id=bi.template_id left join public.one_off_bills o on o.id=t.matched_one_off
    where t.date >= p_month and t.date < (p_month + interval '1 month')),
 'debts', (select coalesce(jsonb_agg(jsonb_build_object('order',d.snowball_order,'name',d.name,'apr',d.apr,'min',d.min_payment,'start',d.starting_balance,
     'paid',(select coalesce(sum(amount),0) from public.debt_payments p where p.debt_id=d.id)) order by d.snowball_order),'[]') from public.debts d where active)
);
$$;
revoke all on function public.dashboard_snapshot(date) from public, anon, authenticated;
