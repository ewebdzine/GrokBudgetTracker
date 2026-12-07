-- 0010_vendors.sql
-- Additive only. Adds vendors and the description patterns that identify them.
-- Optional vendor_id on transactions, bill_templates and one_off_bills (null until set).
-- Does not drop, rewrite or delete existing rows. Does not change categories,
-- expense_type, review_status, payee, payee_hint or notes.
--
-- Everyday transactions are never assigned a vendor here. A bank description is only
-- a suggestion until the user confirms it (see assign_vendor_for_description).
--
-- Backfill, and only where it is unambiguous:
--   * bill_templates.payee_hint -> a vendor named from the template, plus a prefix
--     pattern, when that hint belongs to one template name.
--   * one_off_bills.payee -> link an existing vendor when the payee names exactly
--     one, otherwise create a vendor with no bank-description pattern.
-- A hint shared by two different template names is left alone. A one-off payee is
-- not turned into a bank pattern.
--
-- The bot writes settings key vendors_backfill after the user picks how to fill
-- history (backfill now, or let it self-heal). This migration does not write that row.

-- Shared normalizer. Patterns, suggestions, the history queue and the look-back
-- all use this, so "the same description" means the same key.
-- Lowercase, trim, turn # and * into spaces, drop other punctuation, collapse
-- whitespace, then peel trailing store numbers (digit groups), dates, card masks
-- (xxxx1234) and a trailing word "ending" that only sat in front of those.
-- A blank or digits-only result is null.
create or replace function public.vendor_description_key(p_description text)
returns text
language plpgsql
immutable
security invoker
set search_path = ''
as $$
declare
  s text;
  parts text[];
  i int;
  token text;
begin
  s := lower(btrim(coalesce(p_description, '')));
  if s = '' then
    return null;
  end if;
  s := replace(s, '#', ' ');
  s := replace(s, '*', ' ');
  s := regexp_replace(s, '[^a-z0-9/.-]+', ' ', 'g');
  s := regexp_replace(s, '\s+', ' ', 'g');
  s := btrim(s);
  if s = '' then
    return null;
  end if;

  parts := regexp_split_to_array(s, ' ');
  i := cardinality(parts);
  while i >= 1 loop
    token := parts[i];
    if token ~ '^[0-9]+$'
       or token ~ '^[0-9]{1,2}[/-][0-9]{1,2}([/-][0-9]{2,4})?$'
       or token ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
       or token ~ '^x+[0-9]{2,}$'
       or token ~ '^[0-9]{2,}x+$'
       or token ~ '^x{2,}$'
       or (token = 'ending' and i < cardinality(parts)) then
      i := i - 1;
    else
      exit;
    end if;
  end loop;

  if i < 1 then
    return null;
  end if;
  s := btrim(array_to_string(parts[1:i], ' '));
  if s = '' or s ~ '^[0-9 ]+$' then
    return null;
  end if;
  return s;
end;
$$;

comment on function public.vendor_description_key(text) is
  'Canonical vendor-matching key for a bank description: case, punctuation, and trailing store numbers, dates and card digits removed. Null when nothing meaningful is left.';

create or replace function public.vendor_slug(p_name text)
returns text
language sql
immutable
security invoker
set search_path = ''
as $$
  select nullif(
    trim(both '-' from regexp_replace(lower(btrim(coalesce(p_name, ''))), '[^a-z0-9]+', '-', 'g')),
    '')
$$;

comment on function public.vendor_slug(text) is
  'Short id stem for a vendor display name (example-grocery). The bot appends -2, -3 when that id is already taken.';

revoke all on function public.vendor_description_key(text) from public, anon, authenticated;
revoke all on function public.vendor_slug(text) from public, anon, authenticated;

create table if not exists public.vendors (
  id text primary key,
  name text not null,
  default_category_id text references public.categories(id) on update cascade on delete set null,
  website text,
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint vendors_name_chk check (name = btrim(name) and length(name) > 0)
);

comment on table public.vendors is
  'A store, biller or other payee. One vendor can have several bank-description patterns. Display name is what the user calls it.';
comment on column public.vendors.id is
  'Short stable id, usually vendor_slug(name). Chosen by the bot when the vendor is created.';
comment on column public.vendors.name is
  'Display name the user confirmed. Unique ignoring case.';
comment on column public.vendors.default_category_id is
  'Optional category to suggest for this vendor. A suggestion only; categorization is still one transaction at a time.';
comment on column public.vendors.website is
  'Optional site or URL the user gave. Not a payment instruction and not a secret.';
comment on column public.vendors.notes is
  'Optional reminder. Never a password, PIN, full card number, CVV, one-time code or security answer.';
comment on column public.vendors.active is
  'False hides the vendor from suggestions. Existing links stay.';
comment on column public.vendors.created_at is
  'When this vendor row was created.';

create unique index if not exists vendors_name_lower_idx on public.vendors (lower(name));
create index if not exists vendors_category_idx on public.vendors (default_category_id);

create table if not exists public.vendor_patterns (
  id bigint generated always as identity primary key,
  vendor_id text not null references public.vendors(id) on update cascade on delete cascade,
  pattern text not null,
  match_kind text not null default 'exact',
  created_at timestamptz not null default now(),
  constraint vendor_patterns_kind_chk check (match_kind in ('exact', 'prefix')),
  constraint vendor_patterns_canonical_chk check (
    pattern = public.vendor_description_key(pattern) and length(pattern) >= 2
  )
);

comment on table public.vendor_patterns is
  'Bank-description patterns for one vendor. exact: the normalized description equals pattern. prefix: the normalized description equals pattern or continues after a space (a payee_hint). One pattern string belongs to one vendor.';
comment on column public.vendor_patterns.id is
  'Identity primary key.';
comment on column public.vendor_patterns.vendor_id is
  'Vendor this pattern identifies.';
comment on column public.vendor_patterns.pattern is
  'Canonical description key (see vendor_description_key). Stored already normalized.';
comment on column public.vendor_patterns.match_kind is
  'exact = whole normalized description. prefix = that key, or a longer key that continues after a space.';
comment on column public.vendor_patterns.created_at is
  'When this pattern was saved.';

create unique index if not exists vendor_patterns_pattern_uniq on public.vendor_patterns (pattern);
create index if not exists vendor_patterns_vendor_idx on public.vendor_patterns (vendor_id);

-- Descriptions the user said are not a vendor. The review queue skips these.
-- Rows already given a vendor_id are left as they are.
create table if not exists public.vendor_description_ignores (
  description_key text primary key,
  created_at timestamptz not null default now(),
  notes text,
  constraint vendor_description_ignores_key_chk check (
    description_key = public.vendor_description_key(description_key)
  )
);

comment on table public.vendor_description_ignores is
  'Normalized descriptions the user marked as not a vendor. Stops the vendor question and the history walk for that description. Does not clear a vendor_id already set.';
comment on column public.vendor_description_ignores.description_key is
  'vendor_description_key of the description the user declined.';
comment on column public.vendor_description_ignores.created_at is
  'When the user said this description is not a vendor.';
comment on column public.vendor_description_ignores.notes is
  'Optional. Why it was skipped, in the user''s words.';

alter table public.transactions
  add column if not exists vendor_id text references public.vendors(id) on update cascade on delete set null;
alter table public.bill_templates
  add column if not exists vendor_id text references public.vendors(id) on update cascade on delete set null;
alter table public.one_off_bills
  add column if not exists vendor_id text references public.vendors(id) on update cascade on delete set null;

comment on column public.transactions.vendor_id is
  'Vendor the user confirmed for this transaction. Null until then. Matching a pattern does not set this.';
comment on column public.bill_templates.vendor_id is
  'Vendor for this recurring bill, when the user has confirmed one. payee_hint stays the bill-matching hint.';
comment on column public.one_off_bills.vendor_id is
  'Vendor for this one-off. payee stays the free-text name on the bill.';

create index if not exists transactions_vendor_idx on public.transactions (vendor_id, date);
create index if not exists bill_templates_vendor_idx on public.bill_templates (vendor_id);
create index if not exists one_off_bills_vendor_idx on public.one_off_bills (vendor_id);

-- Unambiguous template hints. A hint used by more than one display name is skipped.
-- Same display name with several exclusive hints becomes one vendor with several prefix patterns.
do $backfill$
declare
  g record;
  h text;
  v_id text;
  v_slug text;
  n int;
begin
  for g in
    with raw as (
      select id,
             btrim(name) as name,
             lower(btrim(name)) as name_key,
             public.vendor_description_key(payee_hint) as hint_key,
             category_id
      from public.bill_templates
      where vendor_id is null
        and payee_hint is not null
        and length(public.vendor_description_key(payee_hint)) >= 4
    ),
    bad_hints as (
      select hint_key
      from raw
      group by hint_key
      having count(distinct name_key) > 1
    ),
    good as (
      select * from raw where hint_key not in (select hint_key from bad_hints)
    )
    select name_key,
           (array_agg(name order by (name ~ '[a-z]') desc, length(name), name))[1] as name,
           array_agg(distinct hint_key) as hints,
           array_agg(id) as template_ids,
           case
             when count(distinct category_id) = 1 and bool_and(category_id is not null)
             then min(category_id)
           end as category_id
    from good
    group by name_key
  loop
    v_id := null;
    select v.id into v_id
    from public.vendors v
    where lower(v.name) = g.name_key;

    if v_id is null then
      v_slug := coalesce(public.vendor_slug(g.name), 'vendor');
      v_id := v_slug;
      n := 2;
      while exists (select 1 from public.vendors v where v.id = v_id) loop
        v_id := v_slug || '-' || n;
        n := n + 1;
      end loop;
      insert into public.vendors (id, name, default_category_id)
      values (v_id, g.name, g.category_id);
    end if;

    foreach h in array g.hints loop
      insert into public.vendor_patterns (vendor_id, pattern, match_kind)
      select v_id, h, 'prefix'
      where not exists (select 1 from public.vendor_patterns p where p.pattern = h);
    end loop;

    update public.bill_templates t
    set vendor_id = v_id
    where t.id = any (g.template_ids)
      and t.vendor_id is null
      and exists (
        select 1 from public.vendor_patterns p
        where p.vendor_id = v_id
          and p.pattern = public.vendor_description_key(t.payee_hint)
      );
  end loop;

  -- One-offs: link only when the payee names exactly one vendor (same display
  -- name, or a pattern equal to the payee key). Do not prefix-match.
  with raw as (
    select o.id,
           lower(btrim(o.payee)) as name_key,
           public.vendor_description_key(o.payee) as payee_key
    from public.one_off_bills o
    where o.vendor_id is null
      and o.payee is not null
      and length(btrim(o.payee)) >= 2
      and btrim(o.payee) ~ '[A-Za-z]'
  ),
  hits as (
    select r.id, v.id as vendor_id
    from raw r
    join public.vendors v
      on lower(v.name) = r.name_key
      or (
        r.payee_key is not null
        and exists (
          select 1 from public.vendor_patterns p
          where p.vendor_id = v.id and p.pattern = r.payee_key
        )
      )
  ),
  unique_hits as (
    select id, min(vendor_id) as vendor_id
    from hits
    group by id
    having count(distinct vendor_id) = 1
  )
  update public.one_off_bills o
  set vendor_id = u.vendor_id
  from unique_hits u
  where o.id = u.id
    and o.vendor_id is null;

  for g in
    select lower(btrim(payee)) as name_key,
           (array_agg(btrim(payee) order by (btrim(payee) ~ '[a-z]') desc, length(btrim(payee)), btrim(payee)))[1] as name,
           array_agg(id) as bill_ids,
           case
             when count(distinct category_id) = 1 and bool_and(category_id is not null)
             then min(category_id)
           end as category_id
    from public.one_off_bills
    where vendor_id is null
      and payee is not null
      and length(btrim(payee)) >= 2
      and btrim(payee) ~ '[A-Za-z]'
      and not exists (
        select 1 from public.vendors v where lower(v.name) = lower(btrim(payee))
      )
    group by lower(btrim(payee))
  loop
    v_slug := coalesce(public.vendor_slug(g.name), 'vendor');
    v_id := v_slug;
    n := 2;
    while exists (select 1 from public.vendors v where v.id = v_id) loop
      v_id := v_slug || '-' || n;
      n := n + 1;
    end loop;
    insert into public.vendors (id, name, default_category_id)
    values (v_id, g.name, g.category_id);
    update public.one_off_bills o
    set vendor_id = v_id
    where o.id = any (g.bill_ids)
      and o.vendor_id is null;
  end loop;
end
$backfill$;

alter table public.vendors enable row level security;
alter table public.vendor_patterns enable row level security;
alter table public.vendor_description_ignores enable row level security;
revoke all on public.vendors from anon, authenticated;
revoke all on public.vendor_patterns from anon, authenticated;
revoke all on public.vendor_description_ignores from anon, authenticated;

-- Spend by vendor and month. Money out is positive in `spend`. Transfers and
-- income are excluded. Pending rows are included (a pending charge is the same
-- row once it posts). Null vendor_id is omitted.
create or replace view public.vendor_spend_by_month
with (security_invoker = true) as
select
  date_trunc('month', t.date)::date as month,
  v.id as vendor_id,
  v.name as vendor_name,
  count(*)::int as transactions,
  count(*) filter (where t.amount < 0)::int as charges,
  coalesce(sum(-t.amount) filter (where t.amount < 0), 0)::numeric(12,2) as spend,
  coalesce(sum(t.amount) filter (where t.amount > 0), 0)::numeric(12,2) as money_in,
  coalesce(sum(-t.amount), 0)::numeric(12,2) as net
from public.transactions t
join public.vendors v on v.id = t.vendor_id
where coalesce(t.expense_type, '') not in ('transfer', 'income')
group by date_trunc('month', t.date)::date, v.id, v.name;

comment on view public.vendor_spend_by_month is
  'Spend by vendor and month. spend is money out as a positive number. net is money out minus money in (refunds). Transfers and income are excluded.';

revoke all on public.vendor_spend_by_month from anon, authenticated;

-- One row per normalized description that still has transactions with no vendor.
-- Most frequent, then most spend, so a history walk asks in that order.
-- Top-level `select * from vendor_review_groups` keeps this order.
create or replace view public.vendor_review_groups
with (security_invoker = true) as
select
  public.vendor_description_key(t.description) as description_key,
  (array_agg(t.description order by t.date desc, t.id desc))[1] as latest_description,
  count(*)::int as transactions,
  count(*) filter (where t.review_status in ('needs_review', 'skipped'))::int as needs_review,
  min(t.date) as first_seen,
  max(t.date) as last_seen,
  coalesce(sum(-t.amount) filter (where t.amount < 0), 0)::numeric(12,2) as spend
from public.transactions t
where t.vendor_id is null
  and coalesce(t.expense_type, '') not in ('transfer', 'income')
  and public.vendor_description_key(t.description) is not null
  and length(public.vendor_description_key(t.description)) >= 2
  and not exists (
    select 1 from public.vendor_description_ignores i
    where i.description_key = public.vendor_description_key(t.description)
  )
group by public.vendor_description_key(t.description)
order by count(*) desc,
         coalesce(sum(-t.amount) filter (where t.amount < 0), 0) desc,
         max(t.date) desc;

comment on view public.vendor_review_groups is
  'Descriptions that still need a vendor, one row per normalized key, most frequent then most spend. Transfers, income and ignored descriptions are omitted. Asking once per row covers every transaction in the group.';

revoke all on public.vendor_review_groups from anon, authenticated;

-- Suggestion only. Writes nothing.
-- exact / prefix come from saved patterns. close is an existing vendor whose
-- name sits on a word boundary inside the key (or the other way around).
-- new is a title-cased guess, and only when no pattern matched; it is not a row
-- in vendors until the user confirms it.
create or replace function public.vendor_suggestions(p_description text)
returns table (
  vendor_id text,
  vendor_name text,
  match_kind text,
  pattern text,
  sort_rank int
)
language sql
stable
security invoker
set search_path = ''
as $$
  with k as (
    select public.vendor_description_key(p_description) as description_key
  ),
  pattern_hits as (
    select distinct on (v.id)
      v.id as vendor_id,
      v.name as vendor_name,
      p.match_kind,
      p.pattern,
      case p.match_kind when 'exact' then 1 else 2 end as priority,
      length(p.pattern) as plen
    from k
    join public.vendor_patterns p
      on k.description_key is not null
     and (
          (p.match_kind = 'exact' and p.pattern = k.description_key)
       or (p.match_kind = 'prefix' and (
            k.description_key = p.pattern
            or k.description_key like p.pattern || ' %'
          ))
     )
    join public.vendors v on v.id = p.vendor_id and v.active
    order by v.id, case p.match_kind when 'exact' then 1 else 2 end, length(p.pattern) desc
  ),
  close_hits as (
    select
      v.id as vendor_id,
      v.name as vendor_name,
      'close'::text as match_kind,
      null::text as pattern,
      3 as priority,
      length(public.vendor_description_key(v.name)) as plen
    from k
    join public.vendors v on v.active
    where k.description_key is not null
      and public.vendor_description_key(v.name) is not null
      and length(public.vendor_description_key(v.name)) >= 4
      and not exists (select 1 from pattern_hits h where h.vendor_id = v.id)
      and (
        k.description_key = public.vendor_description_key(v.name)
        or k.description_key like public.vendor_description_key(v.name) || ' %'
        or k.description_key like '% ' || public.vendor_description_key(v.name)
        or k.description_key like '% ' || public.vendor_description_key(v.name) || ' %'
        or public.vendor_description_key(v.name) like k.description_key || ' %'
      )
  ),
  new_hit as (
    select
      null::text as vendor_id,
      pg_catalog.initcap(k.description_key) as vendor_name,
      'new'::text as match_kind,
      k.description_key as pattern,
      0 as priority,
      0 as plen
    from k
    where k.description_key is not null
      and length(k.description_key) >= 2
      and not exists (select 1 from pattern_hits)
  ),
  ranked as (
    select s.vendor_id, s.vendor_name, s.match_kind, s.pattern,
           row_number() over (order by s.priority, s.plen desc, s.vendor_name) as sort_rank
    from (
      select * from new_hit
      union all
      select * from pattern_hits
      union all
      select * from close_hits
    ) s
  )
  select vendor_id, vendor_name, match_kind, pattern, sort_rank
  from ranked
  where sort_rank <= 8
  order by sort_rank
$$;

comment on function public.vendor_suggestions(text) is
  'Read-only vendor guesses for one bank description. sort_rank 1 is the best guess. match_kind is exact, prefix, close or new. Writes nothing.';

-- Look-back the user approved by naming the vendor for this description.
-- Adds the exact pattern when this vendor does not already own it.
-- Sets vendor_id on other rows with the same key and no vendor yet.
-- Does not overwrite a vendor_id, and does not change category, expense_type,
-- review_status or any match column. Skips transfers and income.
-- p_transaction_id, when passed, is the row the user just answered: it is
-- filled in too, and counted in filled_current rather than filled_past.
-- Idempotent: a second call adds nothing and fills 0 rows.
create or replace function public.assign_vendor_for_description(
  p_vendor_id text,
  p_description text,
  p_transaction_id bigint default null
) returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_name text;
  v_key text;
  v_owner text;
  v_added boolean := false;
  v_current boolean := false;
  v_past int := 0;
  v_spend numeric(12,2) := 0;
  v_listed jsonb := '[]'::jsonb;
  v_omitted int := 0;
begin
  select v.name into v_name from public.vendors v where v.id = p_vendor_id;
  if v_name is null then
    return jsonb_build_object('ok', false, 'reason', 'unknown_vendor');
  end if;

  v_key := public.vendor_description_key(p_description);
  if v_key is null or length(v_key) < 2 then
    return jsonb_build_object(
      'ok', false,
      'reason', 'empty_description',
      'vendor_id', p_vendor_id,
      'vendor_name', v_name
    );
  end if;

  select p.vendor_id into v_owner
  from public.vendor_patterns p
  where p.pattern = v_key;

  if v_owner is not null and v_owner <> p_vendor_id then
    return jsonb_build_object(
      'ok', false,
      'reason', 'pattern_owned_by_other_vendor',
      'vendor_id', v_owner,
      'description_key', v_key
    );
  end if;

  if v_owner is null then
    insert into public.vendor_patterns (vendor_id, pattern, match_kind)
    values (p_vendor_id, v_key, 'exact');
    v_added := true;
  end if;

  delete from public.vendor_description_ignores i
  where i.description_key = v_key;

  with updated as (
    update public.transactions t
    set vendor_id = p_vendor_id
    where t.vendor_id is null
      and coalesce(t.expense_type, '') not in ('transfer', 'income')
      and public.vendor_description_key(t.description) = v_key
    returning t.id, t.date, t.amount, t.description, t.account_id
  ),
  numbered as (
    select u.id, u.date, u.amount, u.description, a.nickname as account,
           (p_transaction_id is not null and u.id = p_transaction_id) as is_current,
           row_number() over (
             partition by (p_transaction_id is not null and u.id = p_transaction_id)
             order by u.date desc, u.id desc
           ) as rn
    from updated u
    left join public.accounts a on a.id = u.account_id
  )
  select
    coalesce(bool_or(n.is_current), false),
    count(*) filter (where not n.is_current)::int,
    coalesce(sum(-n.amount) filter (where not n.is_current), 0)::numeric(12,2),
    coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id', n.id,
          'date', n.date,
          'amount', n.amount,
          'description', n.description,
          'account', n.account
        )
        order by n.date desc, n.id desc
      ) filter (where not n.is_current and n.rn <= 8),
      '[]'::jsonb
    ),
    count(*) filter (where not n.is_current and n.rn > 8)::int
  into v_current, v_past, v_spend, v_listed, v_omitted
  from numbered n;

  return jsonb_build_object(
    'ok', true,
    'vendor_id', p_vendor_id,
    'vendor_name', v_name,
    'description_key', v_key,
    'pattern_added', v_added,
    'filled_current', v_current,
    'filled_past', v_past,
    'net_past', v_spend,
    'listed', v_listed,
    'omitted', v_omitted
  );
end;
$$;

comment on function public.assign_vendor_for_description(text, text, bigint) is
  'After the user names the vendor for a description: save the exact pattern if needed, and set vendor_id on transactions with the same normalized description and no vendor yet. Does not overwrite vendor_id or change categories. Idempotent.';

create or replace function public.ignore_vendor_description(p_description text)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text;
begin
  v_key := public.vendor_description_key(p_description);
  if v_key is null or length(v_key) < 2 then
    return jsonb_build_object('ok', false, 'reason', 'empty_description');
  end if;
  insert into public.vendor_description_ignores (description_key)
  values (v_key)
  on conflict (description_key) do nothing;
  return jsonb_build_object('ok', true, 'description_key', v_key);
end;
$$;

comment on function public.ignore_vendor_description(text) is
  'Remember that this normalized description is not a vendor. Does not change transactions, categories or existing vendor links.';

revoke all on function public.vendor_suggestions(text) from public, anon, authenticated;
revoke all on function public.assign_vendor_for_description(text, text, bigint) from public, anon, authenticated;
revoke all on function public.ignore_vendor_description(text) from public, anon, authenticated;

-- Snapshot: same shape as 0009, plus vendor name on bills, one-offs and
-- transactions, and vendor_spend for the month. Report pages keep reading the
-- fields they already use.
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
    'payment_instructions',t.payment_instructions,'vendor_id',t.vendor_id,'vendor',v.name
  ) order by b.due_date, t.name),'[]') from public.bill_instances b
    join public.bill_templates t on t.id=b.template_id
    left join public.vendors v on v.id=t.vendor_id
    where b.month=p_month),
 'one_offs', (select coalesce(jsonb_agg((to_jsonb(o) || jsonb_build_object('vendor', v.name)) order by o.due_date),'[]')
    from public.one_off_bills o left join public.vendors v on v.id=o.vendor_id
    where o.month=p_month or (o.status='unpaid' and o.month<p_month)),
 'budgets', (select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'planned',m.planned,'spent',m.spent) order by s.sort),'[]') from public.budget_months m join public.spending_budgets s on s.id=m.budget_id where m.month=p_month),
 'transfers', (select coalesce(jsonb_agg(to_jsonb(x) order by x.date),'[]') from public.transfers x where x.month=p_month),
 'transactions', (select coalesce(jsonb_agg(jsonb_build_object(
      'date',t.date,'amount',t.amount,'description',t.description,'category',t.category,
      'pending',t.pending,'matched',coalesce(bt.name,o.payee),'vendor_id',t.vendor_id,'vendor',vn.name
    ) order by t.date desc, t.id),'[]')
    from public.transactions t
    left join public.bill_instances bi on bi.id=t.matched_bill_instance
    left join public.bill_templates bt on bt.id=bi.template_id
    left join public.one_off_bills o on o.id=t.matched_one_off
    left join public.vendors vn on vn.id=t.vendor_id
    where t.date >= p_month and t.date < (p_month + interval '1 month')),
 'vendor_spend', (select coalesce(jsonb_agg(jsonb_build_object(
      'vendor_id',s.vendor_id,'name',s.vendor_name,'transactions',s.transactions,
      'spend',s.spend,'money_in',s.money_in,'net',s.net
    ) order by s.spend desc, s.vendor_name),'[]')
    from public.vendor_spend_by_month s where s.month=p_month),
 'debts', (select coalesce(jsonb_agg(jsonb_build_object('order',d.snowball_order,'name',d.name,'apr',d.apr,'min',d.min_payment,'start',d.starting_balance,
     'paid',(select coalesce(sum(amount),0) from public.debt_payments p where p.debt_id=d.id)) order by d.snowball_order),'[]') from public.debts d where active)
);
$$;

revoke all on function public.dashboard_snapshot(date) from public, anon, authenticated;
