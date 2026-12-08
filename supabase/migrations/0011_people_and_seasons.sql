-- 0011_people_and_seasons.sql
-- Additive only. Safe on a ledger that already has transactions, buckets and vendors.
-- Does not update, delete or rewrite existing rows. Does not change bucket set-aside math.
-- Does not assign a person to any existing transaction.
--
-- People are who a purchase was for (a family member, a gift recipient). That is a
-- different split from transaction_allocations (0005), which divide a charge across
-- bills, one-offs, buckets and debts.
-- One Christmas charge is one bucket and can still be several people. Putting a
-- person on the allocation row would either invent extra bucket rows or count the
-- same dollars twice when bucket spent is added up. Charges that are not split
-- across bills or buckets have no allocation row at all, so a person could not be
-- saved there without turning the charge into a budget split.
-- transaction_people is the who-split. When a transaction has any of those rows,
-- their amounts must add up to abs(transactions.amount). Zero rows means the
-- charge is not for anyone specific.
-- The sum is enforced at commit (a deferred constraint) and inside
-- set_transaction_people, which writes the whole split in one call. A single
-- autocommit insert of one part is rejected, because that part alone does not
-- add up. The bot writes people only after the user answers, through that function.
--
-- Christmas is the first season. settings key `seasons` is a map of season id to
-- year to the answer for that year, so a later season can be another key. This
-- migration does not write that settings row and does not create a Christmas bucket.
-- The bot does that, after a yes, with save_christmas_choice.
-- christmas_person_budgets is an optional per-person amount inside that bucket
-- for one year. Those amounts are a slice of the year total. They do not add to it.

-- 4th Thursday of November. 2024-11-28, 2025-11-27, 2026-11-26, 2027-11-25.
create or replace function public.us_thanksgiving(p_year integer)
returns date
language sql
immutable
strict
security invoker
set search_path = ''
as $$
  select (
    make_date(p_year, 11, 1)
    + ((4 - extract(dow from make_date(p_year, 11, 1))::integer + 7) % 7)
    + 21
  )::date
$$;

comment on function public.us_thanksgiving(integer) is
  'US Thanksgiving: the 4th Thursday of November in the given year.';

-- Season year is the calendar year of p_on. Open from the day after Thanksgiving
-- through December 31. Thanksgiving itself is not open yet.
create or replace function public.christmas_season(p_on date)
returns table (
  season_year integer,
  thanksgiving date,
  starts_on date,
  ends_on date,
  open boolean
)
language sql
immutable
strict
security invoker
set search_path = ''
as $$
  select
    extract(year from p_on)::integer,
    public.us_thanksgiving(extract(year from p_on)::integer),
    (public.us_thanksgiving(extract(year from p_on)::integer) + 1),
    make_date(extract(year from p_on)::integer, 12, 31),
    p_on >= (public.us_thanksgiving(extract(year from p_on)::integer) + 1)
      and p_on <= make_date(extract(year from p_on)::integer, 12, 31)
$$;

comment on function public.christmas_season(date) is
  'Christmas season for the calendar year of p_on. open is true from the day after US Thanksgiving through December 31.';

-- True when the season is open and this year has no saved answer yet
-- (offered, declined or accepted). One offer per season.
create or replace function public.christmas_prompt_due(p_on date)
returns boolean
language sql
stable
strict
security invoker
set search_path = ''
as $$
  select coalesce(
    cs.open
    and not exists (
      select 1
      from public.settings s
      where s.key = 'seasons'
        and s.value #>> array['christmas', cs.season_year::text, 'answer']
            in ('offered', 'declined', 'accepted')
    ),
    false
  )
  from public.christmas_season(p_on) cs
$$;

comment on function public.christmas_prompt_due(date) is
  'True when today is in the Christmas season and settings.seasons.christmas.<year>.answer is not offered, declined or accepted. The Daily huddle offers once, then saves the answer so it does not ask again that season.';

-- Bucket and category ids the Christmas views use. Defaults are christmas / christmas.
-- A year entry written by save_christmas_choice can point at a bucket the user already had.
create or replace function public.season_christmas_ids()
returns table (bucket_id text, category_id text)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    coalesce(
      (
        select nullif(s.value #>> array['christmas', y.year_key, 'bucket_id'], '')
        from public.settings s
        cross join lateral jsonb_object_keys(
          case
            when jsonb_typeof(s.value->'christmas') = 'object' then s.value->'christmas'
            else '{}'::jsonb
          end
        ) as y(year_key)
        where s.key = 'seasons'
          and y.year_key ~ '^[0-9]{4}$'
          and nullif(s.value #>> array['christmas', y.year_key, 'bucket_id'], '') is not null
        order by y.year_key desc
        limit 1
      ),
      'christmas'
    ),
    coalesce(
      (
        select nullif(s.value #>> array['christmas', y.year_key, 'category_id'], '')
        from public.settings s
        cross join lateral jsonb_object_keys(
          case
            when jsonb_typeof(s.value->'christmas') = 'object' then s.value->'christmas'
            else '{}'::jsonb
          end
        ) as y(year_key)
        where s.key = 'seasons'
          and y.year_key ~ '^[0-9]{4}$'
          and nullif(s.value #>> array['christmas', y.year_key, 'category_id'], '') is not null
        order by y.year_key desc
        limit 1
      ),
      'christmas'
    )
  from (select 1) as dummy
  left join public.settings s on s.key = 'seasons'
$$;

comment on function public.season_christmas_ids() is
  'Christmas bucket id and category id from the latest settings.seasons.christmas.<year> entry that recorded them. christmas / christmas when nothing is saved yet.';

create or replace function public.person_slug(p_name text)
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

comment on function public.person_slug(text) is
  'Short id stem for a person display name (jordan-sample). The same folding as vendor_slug. The bot appends -2, -3 when that id is already taken.';

revoke all on function public.us_thanksgiving(integer) from public, anon, authenticated;
revoke all on function public.christmas_season(date) from public, anon, authenticated;
revoke all on function public.christmas_prompt_due(date) from public, anon, authenticated;
revoke all on function public.season_christmas_ids() from public, anon, authenticated;
revoke all on function public.person_slug(text) from public, anon, authenticated;

create table if not exists public.people (
  id text primary key,
  name text not null,
  relationship text,
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint people_name_chk check (name = btrim(name) and length(name) > 0)
);

comment on table public.people is
  'A person a purchase can be for: a family member, a gift recipient, anyone the user names. Optional on any transaction. The review asks automatically only for Christmas spending.';
comment on column public.people.id is
  'Short stable id, usually person_slug(name). Chosen when the person is created.';
comment on column public.people.name is
  'Display name the user confirmed. Unique ignoring case. Stored trimmed.';
comment on column public.people.relationship is
  'Optional, in the user''s words (partner, child, friend). Not required.';
comment on column public.people.notes is
  'Optional reminder. Not a secret.';
comment on column public.people.active is
  'False hides the person from the review options. Splits already saved stay.';
comment on column public.people.created_at is
  'When this person row was created.';

create unique index if not exists people_name_lower_idx on public.people (lower(name));

-- Who a transaction was for. One row per person. Amounts are positive portions of
-- abs(transactions.amount). The deferred trigger below rejects a committed set
-- that does not add up. No rows means not for anyone specific.
create table if not exists public.transaction_people (
  id bigint generated always as identity primary key,
  transaction_id bigint not null references public.transactions(id) on delete cascade,
  person_id text not null references public.people(id) on update cascade on delete restrict,
  amount numeric(12,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  constraint transaction_people_person_uniq unique (transaction_id, person_id)
);

comment on table public.transaction_people is
  'Who a transaction was for, and how much of it. Rows for one transaction must sum to abs(transactions.amount). This is not a budget allocation; bucket spent still comes from matched_budget, transaction_allocations and budget_months.';
comment on column public.transaction_people.id is
  'Identity primary key.';
comment on column public.transaction_people.transaction_id is
  'The charge or deposit these dollars belong to.';
comment on column public.transaction_people.person_id is
  'The person this portion is for. Deleting a person who still has rows is refused; set people.active = false instead.';
comment on column public.transaction_people.amount is
  'Positive dollars (and cents) of this transaction for this person. The portions add up to the whole transaction.';
comment on column public.transaction_people.created_at is
  'When this portion was saved.';

create index if not exists transaction_people_person_idx
  on public.transaction_people (person_id);

alter table public.people enable row level security;
alter table public.transaction_people enable row level security;
revoke all on public.people from anon, authenticated;
revoke all on public.transaction_people from anon, authenticated;

-- A person's own amount inside one Christmas bucket for one season year.
-- This is a slice of that year's Christmas total. It does not raise the total.
-- A person with no row has no sub-budget. Their Christmas spending still counts
-- toward the total, and so does spending that is not assigned to anyone.
create table if not exists public.christmas_person_budgets (
  person_id text not null references public.people(id) on update cascade on delete restrict,
  season_year integer not null,
  bucket_id text not null references public.spending_budgets(id) on update cascade on delete cascade,
  amount numeric(12,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  primary key (person_id, season_year, bucket_id)
);

comment on table public.christmas_person_budgets is
  'Optional per-person amount inside a Christmas bucket for one season year. The sum of these amounts is a slice of the year total. It never adds to budget_months.planned. Missing row means that person has no sub-budget.';
comment on column public.christmas_person_budgets.person_id is
  'Person this sub-budget is for.';
comment on column public.christmas_person_budgets.season_year is
  'Calendar year of the Christmas season (the year of Thanksgiving).';
comment on column public.christmas_person_budgets.bucket_id is
  'The Christmas spending bucket this amount sits inside.';
comment on column public.christmas_person_budgets.amount is
  'Positive dollars for this person this season. Not added to the Christmas total.';
comment on column public.christmas_person_budgets.created_at is
  'When this sub-budget was saved.';

create index if not exists christmas_person_budgets_bucket_idx
  on public.christmas_person_budgets (bucket_id, season_year);

alter table public.christmas_person_budgets enable row level security;
revoke all on public.christmas_person_budgets from anon, authenticated;

-- Who they are buying for this Christmas, even when that person has no sub-budget.
-- A sub-budget row is optional and still lives in christmas_person_budgets.
create table if not exists public.christmas_bucket_people (
  person_id text not null references public.people(id) on update cascade on delete restrict,
  season_year integer not null,
  bucket_id text not null references public.spending_budgets(id) on update cascade on delete cascade,
  created_at timestamptz not null default now(),
  primary key (person_id, season_year, bucket_id)
);

comment on table public.christmas_bucket_people is
  'People the user is buying for in one Christmas season. Membership only. A sub-budget, when they set one, is christmas_person_budgets and is not required.';
comment on column public.christmas_bucket_people.person_id is
  'Person on this year''s Christmas list.';
comment on column public.christmas_bucket_people.season_year is
  'Calendar year of that Christmas season.';
comment on column public.christmas_bucket_people.bucket_id is
  'The Christmas spending bucket this list belongs to.';
comment on column public.christmas_bucket_people.created_at is
  'When they were added to the list.';

create index if not exists christmas_bucket_people_bucket_idx
  on public.christmas_bucket_people (bucket_id, season_year);

alter table public.christmas_bucket_people enable row level security;
revoke all on public.christmas_bucket_people from anon, authenticated;

-- True when a bank description or vendor name looks like a store where gifts are bought:
-- Amazon, Walmart, Target, other department stores, online retailers, gift shops.
-- A suggestion only. The bot asks. It does not categorize the charge.
create or replace function public.looks_like_shopping(p_description text, p_vendor_name text default null)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$
  select exists (
    select 1
    from unnest(array[
      'amazon', 'amzn', 'walmart', 'wal mart', 'target',
      'ebay', 'etsy', 'costco', 'kohl', 'macys', 'macy',
      'nordstrom', 'best buy', 'bestbuy',
      'department store', 'gift shop', 'giftshop',
      'homegoods', 'tj maxx', 'tjmaxx', 'marshalls'
    ]) as kw(word)
    where replace(replace(
            coalesce(public.vendor_description_key(concat_ws(' ', p_description, p_vendor_name)), ''),
            '.', ' '), '/', ' ')
          ~ ('(^| )' || kw.word || '( |$)')
  )
$$;

comment on function public.looks_like_shopping(text, text) is
  'True when the description or vendor name looks like a shopping merchant (Amazon, Walmart, Target, department stores, online retailers, gift shops). The Daily huddle uses this only to decide whether to ask if the charge belongs in the Christmas bucket. It does not write a category.';

revoke all on function public.looks_like_shopping(text, text) from public, anon, authenticated;

-- Checked at commit, so several inserts in one transaction can add up together.
-- An autocommit insert of a single part that is not the whole amount is rejected.
create or replace function public.enforce_transaction_people_sum()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_tx bigint;
  v_n integer;
  v_sum numeric(12,2);
  v_abs numeric(12,2);
begin
  if tg_table_name = 'transactions' then
    v_tx := new.id;
  else
    v_tx := coalesce(new.transaction_id, old.transaction_id);
  end if;

  select count(*)::integer, coalesce(sum(amount), 0)::numeric(12,2)
    into v_n, v_sum
  from public.transaction_people
  where transaction_id = v_tx;

  if v_n = 0 then
    return null;
  end if;

  select abs(amount)::numeric(12,2) into v_abs
  from public.transactions
  where id = v_tx;

  if v_abs is null then
    raise exception 'person splits remain on missing transaction %', v_tx
      using errcode = '23514';
  end if;

  if v_sum is distinct from v_abs then
    raise exception 'person splits for transaction % sum to % but the transaction amount is %',
      v_tx, v_sum, v_abs
      using errcode = '23514';
  end if;
  return null;
end;
$$;

comment on function public.enforce_transaction_people_sum() is
  'Deferred check: person portions on a transaction, when any exist, sum to abs(amount). Zero rows is allowed (not for anyone specific).';

revoke all on function public.enforce_transaction_people_sum() from public, anon, authenticated;

drop trigger if exists transaction_people_sum_trg on public.transaction_people;
create constraint trigger transaction_people_sum_trg
  after insert or update or delete on public.transaction_people
  deferrable initially deferred
  for each row
  execute function public.enforce_transaction_people_sum();

drop trigger if exists transactions_person_sum_trg on public.transactions;
create constraint trigger transactions_person_sum_trg
  after update of amount on public.transactions
  deferrable initially deferred
  for each row
  when (old.amount is distinct from new.amount)
  execute function public.enforce_transaction_people_sum();

-- Replace the whole who-split for one transaction. Empty array clears it
-- (not for anyone specific). One person with no amount gets the whole charge.
-- A new name is inserted as a person in the same call; a failed sum rolls that
-- insert back. Does not change category, expense_type, vendor, allocations or
-- budget_months.spent.
create or replace function public.set_transaction_people(p_transaction_id bigint, p_splits jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_tx public.transactions%rowtype;
  v_item jsonb;
  v_person_id text;
  v_name text;
  v_rel text;
  v_notes text;
  v_slug text;
  v_amount numeric(12,2);
  v_sum numeric(12,2);
  v_ids text[] := array[]::text[];
  v_amts numeric(12,2)[] := array[]::numeric(12,2)[];
  v_n integer;
  v_i integer;
  v_assigned jsonb;
begin
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' then
    raise exception 'splits_must_be_array';
  end if;

  select * into v_tx
  from public.transactions
  where id = p_transaction_id
  for update;

  if not found then
    raise exception 'transaction_not_found';
  end if;

  if jsonb_array_length(p_splits) = 0 then
    delete from public.transaction_people where transaction_id = p_transaction_id;
    return jsonb_build_object(
      'ok', true,
      'cleared', true,
      'transaction_id', p_transaction_id,
      'amount', v_tx.amount,
      'assigned', '[]'::jsonb,
      'assigned_total', 0,
      'remainder', abs(v_tx.amount)
    );
  end if;

  for v_item in select value from jsonb_array_elements(p_splits)
  loop
    if jsonb_typeof(v_item) <> 'object' then
      raise exception 'split_must_be_object';
    end if;

    v_person_id := nullif(btrim(v_item->>'person_id'), '');
    if v_person_id is not null then
      if not exists (select 1 from public.people p where p.id = v_person_id) then
        raise exception 'person_not_found';
      end if;
    else
      v_name := btrim(coalesce(v_item->>'name', ''));
      if v_name = '' then
        raise exception 'person_name_required';
      end if;
      select p.id into v_person_id
      from public.people p
      where lower(p.name) = lower(v_name);

      if v_person_id is null then
        v_rel := nullif(btrim(coalesce(v_item->>'relationship', '')), '');
        v_notes := nullif(btrim(coalesce(v_item->>'notes', '')), '');
        v_slug := coalesce(public.person_slug(v_name), 'person');
        v_person_id := v_slug;
        v_n := 2;
        while exists (select 1 from public.people p where p.id = v_person_id) loop
          v_person_id := v_slug || '-' || v_n::text;
          v_n := v_n + 1;
        end loop;
        insert into public.people (id, name, relationship, notes)
        values (v_person_id, v_name, v_rel, v_notes);
      end if;
    end if;

    if v_person_id = any (v_ids) then
      raise exception 'duplicate_person';
    end if;

    if v_item->>'amount' is null or btrim(v_item->>'amount') = '' then
      if jsonb_array_length(p_splits) = 1 then
        v_amount := abs(v_tx.amount)::numeric(12,2);
      else
        raise exception 'amount_required';
      end if;
    else
      begin
        v_amount := (v_item->>'amount')::numeric(12,2);
      exception when invalid_text_representation then
        raise exception 'amount_invalid';
      end;
    end if;

    if v_amount is null or v_amount <= 0 then
      raise exception 'amount_must_be_positive';
    end if;

    v_ids := v_ids || v_person_id;
    v_amts := v_amts || v_amount;
  end loop;

  select coalesce(sum(a), 0)::numeric(12,2) into v_sum
  from unnest(v_amts) as a;

  if v_sum is distinct from abs(v_tx.amount)::numeric(12,2) then
    raise exception 'person splits for transaction % sum to % but the transaction amount is %',
      p_transaction_id, v_sum, abs(v_tx.amount)
      using errcode = '23514';
  end if;

  delete from public.transaction_people where transaction_id = p_transaction_id;
  for v_i in 1..cardinality(v_ids) loop
    insert into public.transaction_people (transaction_id, person_id, amount)
    values (p_transaction_id, v_ids[v_i], v_amts[v_i]);
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object(
           'person_id', p.id,
           'name', p.name,
           'relationship', p.relationship,
           'amount', tp.amount
         ) order by tp.id), '[]'::jsonb)
    into v_assigned
  from public.transaction_people tp
  join public.people p on p.id = tp.person_id
  where tp.transaction_id = p_transaction_id;

  return jsonb_build_object(
    'ok', true,
    'cleared', false,
    'transaction_id', p_transaction_id,
    'amount', v_tx.amount,
    'assigned', v_assigned,
    'assigned_total', v_sum,
    'remainder', 0
  );
end;
$$;

comment on function public.set_transaction_people(bigint, jsonb) is
  'Replace who a transaction is for. Pass a json array of {person_id or name, amount}. Amounts must sum to abs(transaction amount). [] clears the split. One person and no amount uses the whole charge. A new name is created in this same call and rolls back if the amounts do not add up. Does not change the category, the vendor, allocations or bucket spent.';

revoke all on function public.set_transaction_people(bigint, jsonb) from public, anon, authenticated;

-- True when this row is Christmas spending or is drawn against the Christmas bucket.
-- The review uses the user's pick before anything is written; this is for rows
-- already categorized, and for the season views. Transfers and income are never Christmas.
create or replace function public.transaction_is_christmas(p_transaction_id bigint)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select exists (
    select 1
    from public.transactions t
    cross join public.season_christmas_ids() c
    where t.id = p_transaction_id
      and coalesce(t.expense_type, '') not in ('transfer', 'income')
      and (
        t.category_id = c.category_id
        or lower(btrim(coalesce(t.category, ''))) in ('christmas', 'christmas spending')
        or t.matched_budget = c.bucket_id
        or exists (
          select 1
          from public.transaction_allocations a
          where a.transaction_id = t.id
            and a.target_type = 'bucket'
            and a.spending_budget_id = c.bucket_id
        )
        or exists (
          select 1
          from public.categories cat
          where cat.id = t.category_id
            and lower(btrim(cat.name)) in ('christmas', 'christmas spending')
        )
        or exists (
          select 1
          from public.spending_budgets b
          where b.id = t.matched_budget
            and lower(btrim(b.name)) in ('christmas', 'christmas spending')
        )
        or exists (
          select 1
          from public.transaction_allocations a
          join public.spending_budgets b on b.id = a.spending_budget_id
          where a.transaction_id = t.id
            and a.target_type = 'bucket'
            and lower(btrim(b.name)) in ('christmas', 'christmas spending')
        )
      )
  )
$$;

comment on function public.transaction_is_christmas(bigint) is
  'True when the transaction is categorized as Christmas or drawn against the Christmas bucket (matched_budget, a bucket allocation, the Christmas category, or a bucket/category named Christmas). Transfers and income are excluded.';

revoke all on function public.transaction_is_christmas(bigint) from public, anon, authenticated;

-- Record the once-per-season Christmas answer, and on an accepted whole-dollar
-- amount create the seasonal bucket without turning it into a monthly set-aside.
-- monthly_amount stays 0 on a new bucket. The season total is budget_months.planned
-- for December of that year only. An existing bucket whose monthly_amount is not 0
-- is left exactly as it is (kept_existing_monthly_bucket). Declining does not
-- delete a bucket. Calling offered again after accepted or declined does not
-- downgrade that answer.
create or replace function public.save_christmas_choice(
  p_answer text,
  p_on date,
  p_amount numeric default null,
  p_funded_by text default null,
  p_amount_skipped boolean default false
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_year integer;
  v_year_key text;
  v_existing text;
  v_bucket text;
  v_monthly numeric(12,2);
  v_cat text;
  v_funded text;
  v_sort integer;
  v_month date;
  v_created boolean := false;
  v_kept boolean := false;
  v_skipped boolean := coalesce(p_amount_skipped, false);
  v_amount numeric(12,2);
  v_obj jsonb;
  v_seasons jsonb;
  v_christmas jsonb;
begin
  if p_on is null then
    raise exception 'christmas_date_required';
  end if;
  if p_answer is null or p_answer not in ('offered', 'declined', 'accepted') then
    raise exception 'christmas_answer_invalid';
  end if;

  select cs.season_year into v_year from public.christmas_season(p_on) cs;
  v_year_key := v_year::text;
  v_month := make_date(v_year, 12, 1);

  insert into public.settings (key, value)
  values ('seasons', '{}'::jsonb)
  on conflict (key) do nothing;

  select s.value into v_seasons
  from public.settings s
  where s.key = 'seasons'
  for update;

  v_existing := v_seasons #>> array['christmas', v_year_key, 'answer'];
  if p_answer = 'offered' and v_existing in ('accepted', 'declined') then
    return jsonb_build_object(
      'ok', true,
      'unchanged', true,
      'year', v_year,
      'answer', v_existing
    );
  end if;

  v_amount := null;
  if p_answer = 'accepted' and not v_skipped then
    if p_amount is null then
      raise exception 'christmas_amount_required';
    end if;
    if p_amount <= 0 or p_amount <> trunc(p_amount) then
      raise exception 'christmas_amount_must_be_whole_dollars';
    end if;
    v_amount := trunc(p_amount)::numeric(12,2);
  end if;

  if p_answer = 'accepted' then
    select c.id into v_cat
    from public.categories c
    where c.id = 'christmas' or lower(btrim(c.name)) = 'christmas'
    order by (c.id = 'christmas') desc, c.id
    limit 1;

    if v_cat is null then
      insert into public.categories (id, name, parent_group, default_expense_type, sort, active)
      values ('christmas', 'Christmas', 'Seasonal', 'budget_bucket', 582, true);
      v_cat := 'christmas';
    else
      update public.categories
      set active = true
      where id = v_cat and active = false;
    end if;

    if not v_skipped then
      select b.id, b.monthly_amount
        into v_bucket, v_monthly
      from public.spending_budgets b
      where b.id = 'christmas'
         or lower(btrim(b.name)) in ('christmas', 'christmas spending')
      order by (b.id = 'christmas') desc, b.id
      limit 1;

      if v_bucket is null then
        v_bucket := 'christmas';
        v_sort := 2;
        while exists (select 1 from public.spending_budgets b where b.id = v_bucket) loop
          v_bucket := 'christmas-' || v_sort::text;
          v_sort := v_sort + 1;
        end loop;

        if p_funded_by is not null then
          if not exists (select 1 from public.accounts a where a.id = p_funded_by) then
            raise exception 'funding_account_not_found';
          end if;
          v_funded := p_funded_by;
        else
          select a.id into v_funded
          from public.accounts a
          where a.active and a.funding_role = 'spending'
          order by a.id
          limit 1;
          if v_funded is null then
            select a.id into v_funded
            from public.accounts a
            where a.active and a.account_type = 'checking'
            order by a.id
            limit 1;
          end if;
        end if;

        select coalesce(max(b.sort), 0) + 1 into v_sort
        from public.spending_budgets b;

        insert into public.spending_budgets (id, name, monthly_amount, funded_by, sort, category_id)
        values (v_bucket, 'Christmas', 0, v_funded, v_sort, v_cat);
        v_created := true;
        v_monthly := 0;
      end if;

      if v_monthly = 0 then
        insert into public.budget_months (budget_id, month, planned, spent)
        values (v_bucket, v_month, v_amount, 0)
        on conflict (budget_id, month) do update
          set planned = excluded.planned;
      else
        v_kept := true;
      end if;
    end if;
  elsif p_answer = 'declined' then
    select b.id into v_bucket
    from public.spending_budgets b
    where b.id = 'christmas'
       or lower(btrim(b.name)) in ('christmas', 'christmas spending')
    order by (b.id = 'christmas') desc, b.id
    limit 1;
  end if;

  v_obj := jsonb_strip_nulls(jsonb_build_object(
    'answer', p_answer,
    'asked_at', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'amount', v_amount,
    'amount_skipped', case when p_answer = 'accepted' and v_skipped then true else null end,
    'bucket_id', v_bucket,
    'category_id', v_cat,
    'budget_month', case
      when p_answer = 'accepted' and not v_skipped and not v_kept then to_char(v_month, 'YYYY-MM-DD')
      else null
    end,
    'kept_existing_monthly_bucket', case when v_kept then true else null end
  ));

  v_christmas := v_seasons->'christmas';
  if v_christmas is null or jsonb_typeof(v_christmas) <> 'object' then
    v_christmas := '{}'::jsonb;
  end if;
  v_christmas := v_christmas || jsonb_build_object(v_year_key, v_obj);
  v_seasons := jsonb_set(v_seasons, '{christmas}', v_christmas, true);

  update public.settings
  set value = v_seasons
  where key = 'seasons';

  return jsonb_build_object(
    'ok', true,
    'unchanged', false,
    'year', v_year,
    'answer', p_answer,
    'amount', v_amount,
    'amount_skipped', p_answer = 'accepted' and v_skipped,
    'bucket_id', v_bucket,
    'category_id', v_cat,
    'budget_month', case
      when p_answer = 'accepted' and not v_skipped and not v_kept then to_char(v_month, 'YYYY-MM-DD')
      else null
    end,
    'bucket_created', v_created,
    'kept_existing_monthly_bucket', v_kept,
    'monthly_amount', v_monthly
  );
end;
$$;

comment on function public.save_christmas_choice(text, date, numeric, text, boolean) is
  'Save this year''s Christmas answer (offered, declined, accepted) under settings.seasons.christmas.<year>. Accepted with a positive whole-dollar amount creates a Christmas category and a spending bucket whose monthly_amount is 0, and sets December planned to that amount, so later months do not keep setting the pot aside. An existing bucket with a non-zero monthly amount is not changed. Declining does not delete anything. offered does not downgrade an answer already saved for that year.';

revoke all on function public.save_christmas_choice(text, date, numeric, text, boolean) from public, anon, authenticated;

-- Spend by person and month. spend is money out as a positive number.
-- The portion is transaction_people.amount. Transfers and income are excluded.
create or replace view public.spend_by_person
with (security_invoker = true) as
select
  date_trunc('month', t.date)::date as month,
  p.id as person_id,
  p.name as person_name,
  p.relationship,
  p.active,
  count(*)::integer as transactions,
  coalesce(sum(tp.amount) filter (where t.amount < 0), 0)::numeric(12,2) as spend,
  coalesce(sum(tp.amount) filter (where t.amount > 0), 0)::numeric(12,2) as money_in,
  (
    coalesce(sum(tp.amount) filter (where t.amount < 0), 0)
    - coalesce(sum(tp.amount) filter (where t.amount > 0), 0)
  )::numeric(12,2) as net
from public.transaction_people tp
join public.people p on p.id = tp.person_id
join public.transactions t on t.id = tp.transaction_id
where coalesce(t.expense_type, '') not in ('transfer', 'income')
group by date_trunc('month', t.date)::date, p.id, p.name, p.relationship, p.active;

comment on view public.spend_by_person is
  'Spend by person and month. spend is that person''s portion of money out. net is spend minus their portion of money in. Transfers and income are excluded. Any transaction can appear here, not only Christmas.';

revoke all on public.spend_by_person from anon, authenticated;

-- One row per Christmas transaction, with its season year. A charge with no
-- person rows is included, so the season total can count spending that was not
-- assigned to anyone. Season year Y: date in the season, a December bucket
-- allocation, or a January charge matched to the Christmas bucket (year Y-1).
create or replace view public.christmas_transactions
with (security_invoker = true) as
select
  t.id as transaction_id,
  t.date,
  t.amount,
  case
    when cs.open then cs.season_year
    when alloc.season_year is not null then alloc.season_year
    when t.matched_budget = c.bucket_id and extract(month from t.date)::integer = 1
      then extract(year from t.date)::integer - 1
    else null
  end as season_year
from public.transactions t
cross join public.season_christmas_ids() c
left join lateral public.christmas_season(t.date) cs on true
left join lateral (
  select extract(year from a.budget_month)::integer as season_year
  from public.transaction_allocations a
  where a.transaction_id = t.id
    and a.target_type = 'bucket'
    and a.spending_budget_id = c.bucket_id
    and a.budget_month is not null
    and extract(month from a.budget_month)::integer = 12
  order by a.budget_month desc
  limit 1
) alloc on true
where public.transaction_is_christmas(t.id);

comment on view public.christmas_transactions is
  'Christmas transactions and the season year they count in. Includes charges with no person rows. season_year is null when the charge is Christmas but falls outside a season window and has no December budget month.';

revoke all on public.christmas_transactions from anon, authenticated;

create or replace view public.christmas_spend_by_person
with (security_invoker = true) as
select
  h.season_year,
  p.id as person_id,
  p.name as person_name,
  p.relationship,
  count(*)::integer as transactions,
  coalesce(sum(tp.amount) filter (where h.amount < 0), 0)::numeric(12,2) as spend,
  coalesce(sum(tp.amount) filter (where h.amount > 0), 0)::numeric(12,2) as money_in,
  (
    coalesce(sum(tp.amount) filter (where h.amount < 0), 0)
    - coalesce(sum(tp.amount) filter (where h.amount > 0), 0)
  )::numeric(12,2) as net
from public.transaction_people tp
join public.christmas_transactions h on h.transaction_id = tp.transaction_id
join public.people p on p.id = tp.person_id
where h.season_year is not null
group by h.season_year, p.id, p.name, p.relationship;

-- The whole Christmas pot for a season, once per charge. Person portions are not
-- added on top of this. A charge with no person still counts.
create or replace view public.christmas_season_spend
with (security_invoker = true) as
select
  h.season_year,
  count(*)::integer as transactions,
  coalesce(sum(-h.amount) filter (where h.amount < 0), 0)::numeric(12,2) as spend,
  coalesce(sum(h.amount) filter (where h.amount > 0), 0)::numeric(12,2) as money_in,
  (
    coalesce(sum(-h.amount) filter (where h.amount < 0), 0)
    - coalesce(sum(h.amount) filter (where h.amount > 0), 0)
  )::numeric(12,2) as net
from public.christmas_transactions h
where h.season_year is not null
group by h.season_year;

comment on view public.christmas_season_spend is
  'Christmas spending for one season year, each charge once. Includes charges with no person and charges for a person who has no sub-budget.';

revoke all on public.christmas_season_spend from anon, authenticated;

-- Everyone with Christmas spend this season, or a sub-budget, or both.
-- budget and remaining are null when that person has no sub-budget.
create or replace view public.christmas_person_status
with (security_invoker = true) as
select
  coalesce(s.season_year, b.season_year) as season_year,
  coalesce(b.bucket_id, ids.bucket_id) as bucket_id,
  coalesce(s.person_id, b.person_id) as person_id,
  coalesce(s.person_name, p.name) as person_name,
  coalesce(s.relationship, p.relationship) as relationship,
  b.amount as budget,
  coalesce(s.transactions, 0)::integer as transactions,
  coalesce(s.spend, 0)::numeric(12,2) as spend,
  coalesce(s.money_in, 0)::numeric(12,2) as money_in,
  coalesce(s.net, 0)::numeric(12,2) as net,
  case
    when b.person_id is null then null
    else (b.amount - coalesce(s.net, 0))::numeric(12,2)
  end as remaining
from public.christmas_spend_by_person s
full join public.christmas_person_budgets b
  on b.person_id = s.person_id and b.season_year = s.season_year
left join public.people p on p.id = coalesce(b.person_id, s.person_id)
cross join public.season_christmas_ids() ids;

comment on view public.christmas_person_status is
  'Christmas spend and optional sub-budget for each person and season. remaining is null when budget is null. Spend still counts toward the season total either way.';

revoke all on public.christmas_person_status from anon, authenticated;

comment on view public.christmas_spend_by_person is
  'Christmas spending by person for one season year: charges in the season (day after Thanksgiving through December 31), December bucket allocations, and January charges matched to the Christmas bucket (counted in the year before).';

revoke all on public.christmas_spend_by_person from anon, authenticated;

-- Same shape as allocation_check. Committed rows have remainder 0 because of
-- enforce_transaction_people_sum. The view is how to read the portions.
create or replace view public.person_split_check
with (security_invoker = true) as
select
  t.id as transaction_id,
  t.date,
  t.amount,
  sum(tp.amount) as assigned,
  abs(t.amount) - sum(tp.amount) as remainder,
  count(*)::integer as parts
from public.transactions t
join public.transaction_people tp on tp.transaction_id = t.id
group by t.id, t.date, t.amount;

comment on view public.person_split_check is
  'Person portions versus the transaction amount. remainder is 0 on committed rows. A transaction with no person rows is omitted (not for anyone specific).';

revoke all on public.person_split_check from anon, authenticated;

-- Year total is the amount they named (settings), else December planned for the
-- Christmas bucket. Sub-budgets are not part of this number.
create or replace function public.christmas_year_total(p_year integer)
returns numeric
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (
      select (s.value #>> array['christmas', p_year::text, 'amount'])::numeric(12,2)
      from public.settings s
      where s.key = 'seasons'
        and (s.value #>> array['christmas', p_year::text, 'amount']) ~ '^[0-9]+(\.[0-9]+)?$'
    ),
    (
      select bm.planned
      from public.budget_months bm
      cross join public.season_christmas_ids() c
      where bm.budget_id = c.bucket_id
        and bm.month = make_date(p_year, 12, 1)
    ),
    0
  )
$$;

comment on function public.christmas_year_total(integer) is
  'The Christmas total for a season year. The amount saved for that year, otherwise December planned on the Christmas bucket. Person sub-budgets are not added in.';

-- Totals for the season, and one person when p_person_id is set.
-- remaining on a person is null when they have no sub-budget.
-- over_total is true when sub-budgets add up to more than the total. That is a
-- warning for the bot to say. It does not reject the save.
create or replace function public.christmas_budget_status(p_year integer, p_person_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_bucket text;
  v_planned numeric(12,2);
  v_spent numeric(12,2);
  v_in numeric(12,2);
  v_net numeric(12,2);
  v_subs numeric(12,2);
  v_person jsonb;
begin
  select c.bucket_id into v_bucket from public.season_christmas_ids() c;
  v_planned := coalesce(public.christmas_year_total(p_year), 0)::numeric(12,2);

  select coalesce(s.spend, 0), coalesce(s.money_in, 0), coalesce(s.net, 0)
    into v_spent, v_in, v_net
  from public.christmas_season_spend s
  where s.season_year = p_year;
  v_spent := coalesce(v_spent, 0);
  v_in := coalesce(v_in, 0);
  v_net := coalesce(v_net, 0);

  select coalesce(sum(b.amount), 0)::numeric(12,2) into v_subs
  from public.christmas_person_budgets b
  where b.season_year = p_year
    and b.bucket_id = v_bucket;

  if p_person_id is not null then
    select jsonb_build_object(
      'person_id', st.person_id,
      'name', st.person_name,
      'relationship', st.relationship,
      'budget', st.budget,
      'spent', st.spend,
      'remaining', st.remaining,
      'has_budget', st.budget is not null
    )
    into v_person
    from public.christmas_person_status st
    where st.season_year = p_year
      and st.person_id = p_person_id;

    if v_person is null then
      select jsonb_build_object(
        'person_id', p.id,
        'name', p.name,
        'relationship', p.relationship,
        'budget', null,
        'spent', 0,
        'remaining', null,
        'has_budget', false
      )
      into v_person
      from public.people p
      where p.id = p_person_id;
    end if;
  end if;

  return jsonb_build_object(
    'season_year', p_year,
    'bucket_id', v_bucket,
    'planned', v_planned,
    'spent', v_spent,
    'money_in', v_in,
    'remaining', (v_planned - v_net)::numeric(12,2),
    'sub_budgets', v_subs,
    'unassigned', (v_planned - v_subs)::numeric(12,2),
    'over_total', v_subs > v_planned,
    'over_by', greatest(v_subs - v_planned, 0)::numeric(12,2),
    'person', v_person
  );
end;
$$;

comment on function public.christmas_budget_status(integer, text) is
  'Christmas total (planned, spent, remaining) and, when a person id is passed, that person''s sub-budget, spent and remaining. remaining is null when they have no sub-budget. over_total means the sub-budgets add up to more than the total; the total itself is unchanged.';

-- Save one person's sub-budget inside this year's Christmas total.
-- Does not change the total. A sum of sub-budgets past the total is saved and
-- reported as over_total so the bot can warn. p_clear removes that person's row.
create or replace function public.set_christmas_person_budget(
  p_on date,
  p_amount numeric,
  p_person_id text default null,
  p_name text default null,
  p_relationship text default null,
  p_clear boolean default false
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_year integer;
  v_bucket text;
  v_person text;
  v_name text;
  v_rel text;
  v_slug text;
  v_n integer;
  v_amount numeric(12,2);
  v_status jsonb;
  v_lines jsonb;
begin
  if p_on is null then
    raise exception 'christmas_date_required';
  end if;
  select cs.season_year into v_year from public.christmas_season(p_on) cs;
  select c.bucket_id into v_bucket from public.season_christmas_ids() c;

  if not exists (select 1 from public.spending_budgets b where b.id = v_bucket) then
    raise exception 'christmas_bucket_missing';
  end if;

  v_person := nullif(btrim(coalesce(p_person_id, '')), '');
  if v_person is not null then
    if not exists (select 1 from public.people p where p.id = v_person) then
      raise exception 'person_not_found';
    end if;
  else
    v_name := btrim(coalesce(p_name, ''));
    if v_name = '' then
      raise exception 'person_name_required';
    end if;
    select p.id into v_person from public.people p where lower(p.name) = lower(v_name);
    if v_person is null then
      v_rel := nullif(btrim(coalesce(p_relationship, '')), '');
      v_slug := coalesce(public.person_slug(v_name), 'person');
      v_person := v_slug;
      v_n := 2;
      while exists (select 1 from public.people p where p.id = v_person) loop
        v_person := v_slug || '-' || v_n::text;
        v_n := v_n + 1;
      end loop;
      insert into public.people (id, name, relationship)
      values (v_person, v_name, v_rel);
    end if;
  end if;

  insert into public.christmas_bucket_people (person_id, season_year, bucket_id)
  values (v_person, v_year, v_bucket)
  on conflict (person_id, season_year, bucket_id) do nothing;

  if coalesce(p_clear, false) or p_amount is null then
    delete from public.christmas_person_budgets
    where person_id = v_person and season_year = v_year and bucket_id = v_bucket;
  else
    if p_amount <= 0 then
      raise exception 'amount_must_be_positive';
    end if;
    v_amount := p_amount::numeric(12,2);
    insert into public.christmas_person_budgets (person_id, season_year, bucket_id, amount)
    values (v_person, v_year, v_bucket, v_amount)
    on conflict (person_id, season_year, bucket_id) do update
      set amount = excluded.amount;
  end if;

  v_status := public.christmas_budget_status(v_year, v_person);

  select coalesce(jsonb_agg(jsonb_build_object(
           'person_id', b.person_id,
           'name', p.name,
           'amount', b.amount
         ) order by p.name), '[]'::jsonb)
    into v_lines
  from public.christmas_person_budgets b
  join public.people p on p.id = b.person_id
  where b.season_year = v_year and b.bucket_id = v_bucket;

  return v_status || jsonb_build_object(
    'ok', true,
    'cleared', coalesce(p_clear, false) or p_amount is null,
    'lines', v_lines,
    'warning', case
      when coalesce((v_status->>'over_total')::boolean, false)
      then 'Sub-budgets add up to more than the Christmas total. They still sit inside that total. The total is unchanged.'
      else null
    end
  );
end;
$$;

comment on function public.set_christmas_person_budget(date, numeric, text, text, text, boolean) is
  'Set one person''s Christmas sub-budget for the season year of p_on. Also puts them on christmas_bucket_people. Does not change the Christmas total or budget_months.planned. Saves the row even when the sub-budgets add up to more than the total, and returns over_total plus a warning. Pass p_clear or a null amount to remove that person''s sub-budget. They stay on the Christmas list.';

-- Add someone they are buying for. p_amount null means no sub-budget.
-- A positive amount also saves the sub-budget. Does not change the Christmas total.
create or replace function public.save_christmas_bucket_person(
  p_on date,
  p_name text default null,
  p_person_id text default null,
  p_relationship text default null,
  p_amount numeric default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_year integer;
  v_bucket text;
  v_person text;
  v_name text;
  v_rel text;
  v_slug text;
  v_n integer;
  v_status jsonb;
begin
  if p_on is null then
    raise exception 'christmas_date_required';
  end if;
  if p_amount is not null and p_amount <= 0 then
    raise exception 'amount_must_be_positive';
  end if;

  select cs.season_year into v_year from public.christmas_season(p_on) cs;
  select c.bucket_id into v_bucket from public.season_christmas_ids() c;
  if not exists (select 1 from public.spending_budgets b where b.id = v_bucket) then
    raise exception 'christmas_bucket_missing';
  end if;

  v_person := nullif(btrim(coalesce(p_person_id, '')), '');
  if v_person is not null then
    if not exists (select 1 from public.people p where p.id = v_person) then
      raise exception 'person_not_found';
    end if;
  else
    v_name := btrim(coalesce(p_name, ''));
    if v_name = '' then
      raise exception 'person_name_required';
    end if;
    select p.id into v_person from public.people p where lower(p.name) = lower(v_name);
    if v_person is null then
      v_rel := nullif(btrim(coalesce(p_relationship, '')), '');
      v_slug := coalesce(public.person_slug(v_name), 'person');
      v_person := v_slug;
      v_n := 2;
      while exists (select 1 from public.people p where p.id = v_person) loop
        v_person := v_slug || '-' || v_n::text;
        v_n := v_n + 1;
      end loop;
      insert into public.people (id, name, relationship)
      values (v_person, v_name, v_rel);
    end if;
  end if;

  insert into public.christmas_bucket_people (person_id, season_year, bucket_id)
  values (v_person, v_year, v_bucket)
  on conflict (person_id, season_year, bucket_id) do nothing;

  if p_amount is not null then
    v_status := public.set_christmas_person_budget(p_on, p_amount, v_person, null, null, false);
  else
    v_status := public.christmas_budget_status(v_year, v_person);
  end if;

  return v_status || jsonb_build_object('ok', true, 'on_christmas_list', true);
end;
$$;

comment on function public.save_christmas_bucket_person(date, text, text, text, numeric) is
  'Put a person on this year''s Christmas list. p_amount null saves them with no sub-budget. A positive amount also sets the sub-budget and does not change the Christmas total.';

-- Clickable names for the Christmas who-for question. Active people on this
-- year's list, by name. Add another person is not a row. The bot puts that
-- option last itself.
create or replace function public.list_christmas_bucket_people(p_year integer)
returns table (
  person_id text,
  person_name text,
  relationship text,
  budget numeric,
  spent numeric,
  remaining numeric,
  has_budget boolean
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    p.id,
    p.name,
    p.relationship,
    b.amount,
    coalesce(s.spend, 0)::numeric(12,2),
    case when b.amount is null then null else (b.amount - coalesce(s.net, 0))::numeric(12,2) end,
    b.amount is not null
  from public.christmas_bucket_people m
  join public.people p on p.id = m.person_id
  left join public.christmas_person_budgets b
    on b.person_id = m.person_id and b.season_year = m.season_year and b.bucket_id = m.bucket_id
  left join public.christmas_spend_by_person s
    on s.person_id = m.person_id and s.season_year = m.season_year
  where m.season_year = p_year
    and p.active
  order by p.name
$$;

comment on function public.list_christmas_bucket_people(integer) is
  'Active people on the Christmas list for a season year, in name order, with sub-budget and spent when they have them. The who-for question lists these first. Add another person stays last and is not returned here.';

revoke all on function public.save_christmas_bucket_person(date, text, text, text, numeric) from public, anon, authenticated;
revoke all on function public.list_christmas_bucket_people(integer) from public, anon, authenticated;

-- Last season's plan and what was actually spent. Read only. The new year's
-- offer shows this receipt before anything is copied.
create or replace function public.christmas_last_year(p_on date)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_this integer;
  v_last integer;
  v_status jsonb;
  v_people jsonb;
  v_has boolean;
begin
  if p_on is null then
    raise exception 'christmas_date_required';
  end if;
  select cs.season_year into v_this from public.christmas_season(p_on) cs;
  v_last := v_this - 1;
  v_status := public.christmas_budget_status(v_last, null);
  select coalesce(jsonb_agg(jsonb_build_object(
           'person_id', l.person_id,
           'name', l.person_name,
           'relationship', l.relationship,
           'budget', l.budget,
           'spent', l.spent,
           'remaining', l.remaining,
           'has_budget', l.has_budget
         ) order by l.person_name), '[]'::jsonb)
    into v_people
  from public.list_christmas_bucket_people(v_last) l;

  v_has := coalesce((v_status->>'planned')::numeric, 0) > 0
        or jsonb_array_length(v_people) > 0
        or exists (
          select 1 from public.settings s
          where s.key = 'seasons'
            and s.value #>> array['christmas', v_last::text, 'answer'] = 'accepted'
        );

  return jsonb_build_object(
    'has_last_year', v_has,
    'last_year', v_last,
    'this_year', v_this,
    'planned', coalesce((v_status->>'planned')::numeric, 0),
    'spent', coalesce((v_status->>'spent')::numeric, 0),
    'remaining', coalesce((v_status->>'remaining')::numeric, 0),
    'people', v_people
  );
end;
$$;

comment on function public.christmas_last_year(date) is
  'Read-only picture of the previous Christmas season: the total, each person, each sub-budget, and what was spent. Nothing is copied or changed.';

-- Copy last year's total, people, and sub-budgets into this season as new rows.
-- Last year's rows are not updated or deleted. A second call does not overwrite
-- people already saved for this year.
create or replace function public.copy_christmas_from_last_year(p_on date)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_this integer;
  v_last integer;
  v_prior jsonb;
  v_amount numeric(12,2);
  v_people integer;
  v_budgets integer;
  v_old_people integer;
  v_old_budgets integer;
  v_old_planned numeric(12,2);
begin
  if p_on is null then
    raise exception 'christmas_date_required';
  end if;
  v_prior := public.christmas_last_year(p_on);
  if not coalesce((v_prior->>'has_last_year')::boolean, false) then
    return jsonb_build_object('ok', false, 'reason', 'no_last_year');
  end if;
  v_this := (v_prior->>'this_year')::integer;
  v_last := (v_prior->>'last_year')::integer;
  v_amount := (v_prior->>'planned')::numeric(12,2);
  if v_amount is null or v_amount <= 0 then
    return jsonb_build_object('ok', false, 'reason', 'no_last_year');
  end if;

  select count(*) into v_old_people from public.christmas_bucket_people where season_year = v_last;
  select count(*) into v_old_budgets from public.christmas_person_budgets where season_year = v_last;
  v_old_planned := public.christmas_year_total(v_last);

  if exists (select 1 from public.christmas_bucket_people where season_year = v_this)
     or exists (select 1 from public.christmas_person_budgets where season_year = v_this) then
    return public.christmas_budget_status(v_this, null) || jsonb_build_object(
      'ok', true, 'already_copied', true, 'last_year', v_last, 'this_year', v_this
    );
  end if;

  perform public.save_christmas_choice('accepted', p_on, v_amount, null, false);

  insert into public.christmas_bucket_people (person_id, season_year, bucket_id)
  select person_id, v_this, bucket_id
  from public.christmas_bucket_people
  where season_year = v_last
  on conflict (person_id, season_year, bucket_id) do nothing;

  insert into public.christmas_person_budgets (person_id, season_year, bucket_id, amount)
  select person_id, v_this, bucket_id, amount
  from public.christmas_person_budgets
  where season_year = v_last
  on conflict (person_id, season_year, bucket_id) do nothing;

  select count(*) into v_people from public.christmas_bucket_people where season_year = v_this;
  select count(*) into v_budgets from public.christmas_person_budgets where season_year = v_this;

  perform public.note_christmas_sub_budgets(p_on, 'done');

  if (select count(*) from public.christmas_bucket_people where season_year = v_last) <> v_old_people
     or (select count(*) from public.christmas_person_budgets where season_year = v_last) <> v_old_budgets
     or public.christmas_year_total(v_last) is distinct from v_old_planned then
    raise exception 'last_year_was_changed';
  end if;

  return public.christmas_budget_status(v_this, null) || jsonb_build_object(
    'ok', true,
    'already_copied', false,
    'copied', true,
    'last_year', v_last,
    'this_year', v_this,
    'people_copied', v_people,
    'budgets_copied', v_budgets
  );
end;
$$;

comment on function public.copy_christmas_from_last_year(date) is
  'Insert this season''s Christmas total, people, and sub-budgets as new rows copied from the previous season. Does not update or delete the previous season. Does nothing to people already saved for this season.';

-- Drop someone from this season's Christmas list only. Other years stay.
create or replace function public.remove_christmas_bucket_person(p_on date, p_person_id text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_year integer;
  v_bucket text;
begin
  if p_on is null or p_person_id is null or btrim(p_person_id) = '' then
    raise exception 'person_name_required';
  end if;
  select cs.season_year into v_year from public.christmas_season(p_on) cs;
  select c.bucket_id into v_bucket from public.season_christmas_ids() c;
  delete from public.christmas_person_budgets
  where person_id = p_person_id and season_year = v_year and bucket_id = v_bucket;
  delete from public.christmas_bucket_people
  where person_id = p_person_id and season_year = v_year and bucket_id = v_bucket;
  return public.christmas_budget_status(v_year, null) || jsonb_build_object(
    'ok', true, 'removed', p_person_id, 'season_year', v_year
  );
end;
$$;

comment on function public.remove_christmas_bucket_person(date, text) is
  'Remove one person from this season''s Christmas list and their sub-budget for this season only. Other seasons, and the people row itself, stay.';

revoke all on function public.christmas_last_year(date) from public, anon, authenticated;
revoke all on function public.copy_christmas_from_last_year(date) from public, anon, authenticated;
revoke all on function public.remove_christmas_bucket_person(date, text) from public, anon, authenticated;

-- Remember that the sub-budget offer was asked, skipped, or finished, so the
-- huddle does not ask again that season. Does not change the total or the rows.
create or replace function public.note_christmas_sub_budgets(p_on date, p_status text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_year text;
  v_seasons jsonb;
  v_christmas jsonb;
  v_year_obj jsonb;
begin
  if p_on is null then
    raise exception 'christmas_date_required';
  end if;
  if p_status is null or p_status not in ('offered', 'declined', 'done') then
    raise exception 'christmas_sub_budgets_status_invalid';
  end if;
  select cs.season_year::text into v_year from public.christmas_season(p_on) cs;

  select s.value into v_seasons from public.settings s where s.key = 'seasons' for update;
  if v_seasons is null or jsonb_typeof(v_seasons->'christmas') <> 'object' then
    raise exception 'christmas_year_missing';
  end if;
  v_christmas := v_seasons->'christmas';
  v_year_obj := v_christmas->v_year;
  if v_year_obj is null or jsonb_typeof(v_year_obj) <> 'object' or v_year_obj->>'answer' is null then
    raise exception 'christmas_year_missing';
  end if;
  v_year_obj := v_year_obj || jsonb_build_object('sub_budgets', p_status);
  v_christmas := v_christmas || jsonb_build_object(v_year, v_year_obj);
  v_seasons := jsonb_set(v_seasons, '{christmas}', v_christmas, true);
  update public.settings set value = v_seasons where key = 'seasons';
  return jsonb_build_object('ok', true, 'year', v_year::integer, 'sub_budgets', p_status);
end;
$$;

comment on function public.note_christmas_sub_budgets(date, text) is
  'Save sub_budgets on this year''s Christmas settings as offered, declined, or done. Stops the huddle from offering person amounts again that season.';

create or replace function public.christmas_sub_budgets_due(p_on date)
returns boolean
language sql
stable
strict
security invoker
set search_path = ''
as $$
  select coalesce(
    (s.value #>> array['christmas', cs.season_year::text, 'answer']) = 'accepted'
    and nullif(s.value #>> array['christmas', cs.season_year::text, 'amount'], '') is not null
    and coalesce(s.value #>> array['christmas', cs.season_year::text, 'sub_budgets'], '')
        not in ('offered', 'declined', 'done'),
    false
  )
  from public.christmas_season(p_on) cs
  left join public.settings s on s.key = 'seasons'
$$;

comment on function public.christmas_sub_budgets_due(date) is
  'True when this year''s Christmas total is saved and person sub-budgets have not been offered, declined, or finished.';

revoke all on function public.christmas_year_total(integer) from public, anon, authenticated;
revoke all on function public.christmas_budget_status(integer, text) from public, anon, authenticated;
revoke all on function public.set_christmas_person_budget(date, numeric, text, text, text, boolean) from public, anon, authenticated;
revoke all on function public.note_christmas_sub_budgets(date, text) from public, anon, authenticated;
revoke all on function public.christmas_sub_budgets_due(date) from public, anon, authenticated;

-- Snapshot: same shape as 0010, plus christmas_by_person and christmas_budget
-- for November and December. Other months get an empty list and a null total.
-- Report pages show the list only when it has rows. Sub-budgets are inside the
-- total; they are not extra planned money.
create or replace function public.dashboard_snapshot(p_month date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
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
 'christmas_by_person', (
    select coalesce(jsonb_agg(jsonb_build_object(
      'person_id', c.person_id,
      'name', c.person_name,
      'relationship', c.relationship,
      'season_year', c.season_year,
      'transactions', c.transactions,
      'spend', c.spend,
      'money_in', c.money_in,
      'net', c.net,
      'budget', c.budget,
      'remaining', c.remaining
    ) order by c.spend desc, c.person_name), '[]'::jsonb)
    from public.christmas_person_status c
    where extract(month from p_month)::integer in (11, 12)
      and c.season_year = extract(year from p_month)::integer),
 'christmas_budget', case
    when extract(month from p_month)::integer in (11, 12)
    then public.christmas_budget_status(extract(year from p_month)::integer, null)
    else null
  end,
 'debts', (select coalesce(jsonb_agg(jsonb_build_object('order',d.snowball_order,'name',d.name,'apr',d.apr,'min',d.min_payment,'start',d.starting_balance,
     'paid',(select coalesce(sum(amount),0) from public.debt_payments p where p.debt_id=d.id)) order by d.snowball_order),'[]') from public.debts d where active)
);
$$;

revoke all on function public.dashboard_snapshot(date) from public, anon, authenticated;
