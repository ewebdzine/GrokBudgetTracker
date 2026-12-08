-- 0012_connections_and_order_items.sql
-- Additive only. Safe on a ledger that already has transactions, people and vendors.
-- Does not update, delete or rewrite existing transaction rows.
-- Does not assign a person, a category or a vendor to any existing charge.
--
-- Two additions:
-- 1. settings key `connections` is written by save_connection_choice, not by this
--    file. It records which read-only sources the user picked, including a browser
--    portal (name and URL only). The function refuses a password, PIN, card number,
--    CVV, one-time code or security answer. Credentials stay in the Grok vault or
--    1Password. This migration does not insert that settings row.
-- 2. order_items holds the merchandise lines behind one charge (Amazon, Walmart,
--    Target, or a Shop / Shopify order). Tax, shipping and discounts are spread
--    across those lines in proportion to item prices, rounded so the lines add up
--    to the charge to the cent. Person rows are still transaction_people. They are
--    written only after the user answers, and they still have to sum to the charge.
--
-- transactions.source gains x_money, robinhood, webull and browser so those
-- imports can dedupe on (account_id, source, external_id). Existing rows stay valid.
-- Cash App has no source of its own; a CSV import stays source = csv.

alter table public.transactions drop constraint if exists transactions_source_chk;
alter table public.transactions
  add constraint transactions_source_chk
  check (source in (
    'plaid', 'venmo', 'paypal', 'csv', 'manual',
    'x_money', 'robinhood', 'webull', 'browser'
  ));

comment on column public.transactions.source is
  'Where the row came from: plaid (Finance connector), venmo, paypal, csv, manual, x_money, robinhood, webull, or browser (a portal the user taught). Cash App CSV imports use csv. Shop and Gmail do not create transactions; they supply order_items.';

-- True when a 13 to 19 digit run, spaces and dashes allowed, passes the Luhn check.
-- Order ids and last-4 masks do not. Used to refuse a card number in text we store.
create or replace function public.text_has_card_number(p_text text)
returns boolean
language plpgsql
immutable
security invoker
set search_path = ''
as $fn$
declare
  v_match text;
  v_digits text;
  v_len integer;
  v_i integer;
  v_d integer;
  v_sum integer;
  v_alt boolean;
begin
  if p_text is null or p_text = '' then
    return false;
  end if;

  for v_match in
    select m[1]
    from regexp_matches(p_text, '[0-9](?:[ -]?[0-9]){12,18}', 'g') as m
  loop
    v_digits := regexp_replace(v_match, '[^0-9]', '', 'g');
    v_len := length(v_digits);
    if v_len < 13 or v_len > 19 then
      continue;
    end if;

    v_sum := 0;
    v_alt := false;
    for v_i in reverse v_len..1 loop
      v_d := substr(v_digits, v_i, 1)::integer;
      if v_alt then
        v_d := v_d * 2;
        if v_d > 9 then
          v_d := v_d - 9;
        end if;
      end if;
      v_sum := v_sum + v_d;
      v_alt := not v_alt;
    end loop;

    if v_sum % 10 = 0 then
      return true;
    end if;
  end loop;

  return false;
end;
$fn$;

comment on function public.text_has_card_number(text) is
  'True when the text contains a 13 to 19 digit run that passes the Luhn check. Spaces and single dashes between digits count. A last-4 and a normal order id do not.';

-- True when the text looks like a stored secret: a password, PIN, CVV, one-time
-- code or security answer written as a value, or a URL with userinfo or a secret query.
create or replace function public.text_has_secret(p_text text)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $fn$
  select coalesce(p_text, '') ~* '(password|passcode|passphrase)\s*[:=]'
    or coalesce(p_text, '') ~* '\mpin\s*[:=]\s*\S+'
    or coalesce(p_text, '') ~* '\m(cvv|cvc)\s*[:=]?\s*[0-9]{3,4}'
    or coalesce(p_text, '') ~* '(one[- ]time code|otp|security answer|secret answer)\s*[:=]'
    or coalesce(p_text, '') ~* '^https?://[^[:space:]/]+@'
    or coalesce(p_text, '') ~* '[?&](password|pin|cvv|cvc|otp|secret)='
$fn$;

comment on function public.text_has_secret(text) is
  'True when text holds a password, PIN, CVV, one-time code or security answer as a value, or a URL that embeds credentials. Naming a vault item is not a secret.';

-- Walk a jsonb value. Returns secret_field, card_number, secret_value, or null.
create or replace function public.connection_detail_problem(p_detail jsonb)
returns text
language plpgsql
immutable
security invoker
set search_path = ''
as $fn$
declare
  v_key text;
  v_val jsonb;
  v_text text;
  v_problem text;
begin
  if p_detail is null or jsonb_typeof(p_detail) = 'null' then
    return null;
  end if;

  if jsonb_typeof(p_detail) = 'object' then
    for v_key, v_val in select * from jsonb_each(p_detail)
    loop
      if lower(v_key) ~ '(password|passcode|passphrase|pin|cvv|cvc|otp|one_time|onetime|security_answer|secret_answer|card_number|cardnumber|ssn|credential)' then
        return 'secret_field';
      end if;
      v_problem := public.connection_detail_problem(v_val);
      if v_problem is not null then
        return v_problem;
      end if;
    end loop;
    return null;
  end if;

  if jsonb_typeof(p_detail) = 'array' then
    for v_val in select value from jsonb_array_elements(p_detail)
    loop
      v_problem := public.connection_detail_problem(v_val);
      if v_problem is not null then
        return v_problem;
      end if;
    end loop;
    return null;
  end if;

  if jsonb_typeof(p_detail) = 'string' then
    v_text := p_detail #>> '{}';
    if public.text_has_card_number(v_text) then
      return 'card_number';
    end if;
    if public.text_has_secret(v_text) then
      return 'secret_value';
    end if;
  end if;

  return null;
end;
$fn$;

comment on function public.connection_detail_problem(jsonb) is
  'Null when a jsonb value is safe to store. secret_field, card_number or secret_value when it is not. The connections record and order item text both use this.';

-- Largest-remainder split of p_total cents across weights. Ties go to the earlier index.
-- A zero weight sum splits evenly (each weight becomes 1). Does not write anything.
create or replace function public.spread_cents(p_weights bigint[], p_total bigint)
returns bigint[]
language plpgsql
immutable
security invoker
set search_path = ''
as $fn$
declare
  v_n integer;
  v_w bigint[];
  v_sum bigint := 0;
  v_i integer;
  v_j integer;
  v_exact numeric;
  v_floor bigint[] := array[]::bigint[];
  v_frac numeric[] := array[]::numeric[];
  v_floor_sum bigint := 0;
  v_left bigint;
  v_order integer[] := array[]::integer[];
  v_best integer;
  v_tmp integer;
begin
  if p_weights is null then
    raise exception 'spread_needs_lines';
  end if;
  v_n := cardinality(p_weights);
  if v_n = 0 then
    raise exception 'spread_needs_lines';
  end if;
  if p_total is null or p_total < 0 then
    raise exception 'spread_total_negative';
  end if;

  v_w := p_weights;
  for v_i in 1..v_n loop
    if v_w[v_i] is null or v_w[v_i] < 0 then
      raise exception 'spread_weight_invalid';
    end if;
    v_sum := v_sum + v_w[v_i];
  end loop;

  if v_sum = 0 then
    for v_i in 1..v_n loop
      v_w[v_i] := 1;
    end loop;
    v_sum := v_n;
  end if;

  for v_i in 1..v_n loop
    v_exact := (p_total::numeric * v_w[v_i]) / v_sum;
    v_floor := v_floor || trunc(v_exact)::bigint;
    v_frac := v_frac || (v_exact - trunc(v_exact));
    v_floor_sum := v_floor_sum + trunc(v_exact)::bigint;
    v_order := v_order || v_i;
  end loop;

  v_left := p_total - v_floor_sum;
  if v_left < 0 or v_left > v_n then
    raise exception 'spread_remainder_invalid';
  end if;

  for v_i in 1..v_n loop
    v_best := v_i;
    for v_j in (v_i + 1)..v_n loop
      if v_frac[v_order[v_j]] > v_frac[v_order[v_best]]
         or (
           v_frac[v_order[v_j]] = v_frac[v_order[v_best]]
           and v_order[v_j] < v_order[v_best]
         ) then
        v_best := v_j;
      end if;
    end loop;
    v_tmp := v_order[v_i];
    v_order[v_i] := v_order[v_best];
    v_order[v_best] := v_tmp;
  end loop;

  for v_i in 1..v_left loop
    v_floor[v_order[v_i]] := v_floor[v_order[v_i]] + 1;
  end loop;

  return v_floor;
end;
$fn$;

comment on function public.spread_cents(bigint[], bigint) is
  'Split a cent total across weights by the largest-remainder method. Equal fractional parts give the extra cent to the earlier index. A zero weight sum splits evenly. Writes nothing.';

create or replace function public.money_cents(p_amount numeric)
returns bigint
language plpgsql
immutable
security invoker
set search_path = ''
as $fn$
begin
  if p_amount is null or p_amount <> round(p_amount, 2) then
    raise exception 'money_not_cents';
  end if;
  return (round(p_amount, 2) * 100)::bigint;
end;
$fn$;

comment on function public.money_cents(numeric) is
  'Dollars to integer cents. Rejects a null or a value that is not already whole cents.';

-- Preview only. Items keep their merchandise amount. Tax, shipping and discount
-- are spread in proportion to those prices. allocated_amount is what counts
-- toward the charge. The caller checks that merchandise + tax + shipping - discount
-- equals the charge before saving.
create or replace function public.spread_order_adjustments(
  p_items jsonb,
  p_tax numeric,
  p_shipping numeric,
  p_discount numeric
)
returns jsonb
language plpgsql
immutable
security invoker
set search_path = ''
as $fn$
declare
  v_item jsonb;
  v_n integer;
  v_i integer;
  v_line integer;
  v_lines integer[] := array[]::integer[];
  v_desc text[] := array[]::text[];
  v_qty numeric[] := array[]::numeric[];
  v_unit numeric[] := array[]::numeric[];
  v_item_cents bigint[] := array[]::bigint[];
  v_tax bigint;
  v_ship bigint;
  v_disc bigint;
  v_tax_shares bigint[];
  v_ship_shares bigint[];
  v_disc_shares bigint[];
  v_alloc bigint;
  v_price numeric(12,2);
  v_result jsonb := '[]'::jsonb;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'items_must_be_array';
  end if;
  v_n := jsonb_array_length(p_items);
  if v_n = 0 then
    raise exception 'items_required';
  end if;

  v_tax := public.money_cents(coalesce(p_tax, 0));
  v_ship := public.money_cents(coalesce(p_shipping, 0));
  v_disc := public.money_cents(coalesce(p_discount, 0));
  if v_tax < 0 or v_ship < 0 or v_disc < 0 then
    raise exception 'adjustment_must_be_positive';
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    if jsonb_typeof(v_item) <> 'object' then
      raise exception 'item_must_be_object';
    end if;
    if v_item->>'line_no' is null or btrim(v_item->>'line_no') = '' then
      raise exception 'line_no_required';
    end if;
    begin
      v_line := (v_item->>'line_no')::integer;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'line_no_invalid';
    end;
    if v_line <= 0 then
      raise exception 'line_no_invalid';
    end if;
    if v_line = any (v_lines) then
      raise exception 'duplicate_line';
    end if;

    if public.connection_detail_problem(v_item) is not null then
      raise exception 'item_not_storable';
    end if;

    v_lines := v_lines || v_line;
    v_desc := v_desc || btrim(coalesce(v_item->>'description', ''));
    if btrim(coalesce(v_item->>'description', '')) = '' then
      raise exception 'item_description_required';
    end if;
    if length(btrim(v_item->>'description')) > 200 then
      raise exception 'item_description_too_long';
    end if;

    if v_item->>'quantity' is null or btrim(v_item->>'quantity') = '' then
      v_qty := v_qty || 1::numeric;
    else
      begin
        v_qty := v_qty || round((v_item->>'quantity')::numeric, 3);
      exception when invalid_text_representation or numeric_value_out_of_range then
        raise exception 'quantity_invalid';
      end;
      if (v_item->>'quantity')::numeric <> round((v_item->>'quantity')::numeric, 3)
         or (v_item->>'quantity')::numeric <= 0 then
        raise exception 'quantity_invalid';
      end if;
    end if;

    if v_item->>'unit_price' is null or btrim(v_item->>'unit_price') = '' then
      v_unit := array_append(v_unit, null);
    else
      begin
        v_unit := array_append(v_unit, (v_item->>'unit_price')::numeric);
      exception when invalid_text_representation or numeric_value_out_of_range then
        raise exception 'unit_price_invalid';
      end;
      if v_unit[cardinality(v_unit)] < 0
         or v_unit[cardinality(v_unit)] <> round(v_unit[cardinality(v_unit)], 2) then
        raise exception 'unit_price_invalid';
      end if;
    end if;

    if v_item->>'item_amount' is null or btrim(v_item->>'item_amount') = '' then
      raise exception 'item_amount_required';
    end if;
    begin
      v_item_cents := v_item_cents || public.money_cents((v_item->>'item_amount')::numeric);
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'item_amount_invalid';
    end;
    if v_item_cents[cardinality(v_item_cents)] < 0 then
      raise exception 'item_amount_invalid';
    end if;
  end loop;

  -- Stable order is the order the caller sent. spread_cents breaks ties toward
  -- the earlier index, so the bot should send lines in line_no order.
  v_tax_shares := public.spread_cents(v_item_cents, v_tax);
  v_ship_shares := public.spread_cents(v_item_cents, v_ship);
  v_disc_shares := public.spread_cents(v_item_cents, v_disc);

  for v_i in 1..v_n loop
    v_alloc := v_item_cents[v_i] + v_tax_shares[v_i] + v_ship_shares[v_i] - v_disc_shares[v_i];
    if v_alloc < 0 then
      raise exception 'line_allocation_negative';
    end if;
    v_price := v_unit[v_i];
    if v_price is null then
      v_price := round((v_item_cents[v_i]::numeric / 100) / v_qty[v_i], 2);
    end if;
    v_result := v_result || jsonb_build_array(jsonb_build_object(
      'line_no', v_lines[v_i],
      'description', v_desc[v_i],
      'quantity', v_qty[v_i],
      'unit_price', v_price,
      'item_amount', (v_item_cents[v_i]::numeric / 100),
      'tax_share', (v_tax_shares[v_i]::numeric / 100),
      'shipping_share', (v_ship_shares[v_i]::numeric / 100),
      'discount_share', (v_disc_shares[v_i]::numeric / 100),
      'allocated_amount', (v_alloc::numeric / 100)
    ));
  end loop;

  return v_result;
end;
$fn$;

comment on function public.spread_order_adjustments(jsonb, numeric, numeric, numeric) is
  'Preview the cent split. Tax, shipping and discount are spread in proportion to item_amount, each with the largest-remainder method, so each one sums to the number passed in. allocated_amount is item + tax share + shipping share - discount share. Writes nothing. A line that would go below zero is rejected.';

-- Bank description only. A guess that this charge is a store whose order we can look up.
-- It does not categorize the charge and it does not write anything.
create or replace function public.order_lookup_merchant(p_description text)
returns text
language sql
immutable
security invoker
set search_path = ''
as $fn$
  select case
    when p_description is null or btrim(p_description) = '' then null
    when lower(p_description) ~ '(^|[^a-z])(amazon|amzn)([^a-z]|$)' then 'amazon'
    when lower(p_description) ~ '(^|[^a-z])wal[- ]?mart([^a-z]|$)' then 'walmart'
    when lower(p_description) ~ '(^|[^a-z])target([^a-z]|$)' then 'target'
    when lower(p_description) ~ '(shopify|(^|[^a-z])shoppay([^a-z]|$)|(^|[^a-z])shop[[:space:]]+pay([^a-z]|$))' then 'shop'
    else null
  end
$fn$;

comment on function public.order_lookup_merchant(text) is
  'amazon, walmart, target, or shop when the bank description looks like that merchant. Null otherwise. A word inside another word does not match (targeted is not target). Shop is Shop Pay or Shopify, not the word shop by itself. This is a hint for order lookup, not a category.';

revoke all on function public.text_has_card_number(text) from public, anon, authenticated;
revoke all on function public.text_has_secret(text) from public, anon, authenticated;
revoke all on function public.connection_detail_problem(jsonb) from public, anon, authenticated;
revoke all on function public.spread_cents(bigint[], bigint) from public, anon, authenticated;
revoke all on function public.money_cents(numeric) from public, anon, authenticated;
revoke all on function public.spread_order_adjustments(jsonb, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function public.order_lookup_merchant(text) from public, anon, authenticated;

-- One merchandise line on one charge. Several charges can share an order_key when
-- one order ships in parts. Lines already saved on another charge are that
-- shipment; the bot does not offer them again.
create table if not exists public.order_items (
  id bigint generated always as identity primary key,
  transaction_id bigint not null references public.transactions(id) on delete cascade,
  order_key text not null,
  line_no integer not null,
  description text not null,
  quantity numeric(12,3) not null default 1,
  unit_price numeric(12,2) not null,
  item_amount numeric(12,2) not null,
  tax_share numeric(12,2) not null default 0,
  shipping_share numeric(12,2) not null default 0,
  discount_share numeric(12,2) not null default 0,
  allocated_amount numeric(12,2) not null,
  person_id text references public.people(id) on update cascade on delete restrict,
  source text not null,
  retailer text not null,
  order_number text,
  image_url text,
  product_url text,
  image_path text,
  shipment_note text,
  created_at timestamptz not null default now(),
  constraint order_items_line_uniq unique (transaction_id, line_no),
  constraint order_items_line_chk check (line_no > 0),
  constraint order_items_qty_chk check (quantity > 0),
  constraint order_items_unit_chk check (unit_price >= 0),
  constraint order_items_item_chk check (item_amount >= 0),
  constraint order_items_tax_chk check (tax_share >= 0),
  constraint order_items_ship_chk check (shipping_share >= 0),
  constraint order_items_disc_chk check (discount_share >= 0),
  constraint order_items_alloc_chk check (allocated_amount >= 0),
  constraint order_items_alloc_math_chk check (
    allocated_amount = item_amount + tax_share + shipping_share - discount_share
  ),
  constraint order_items_source_chk check (source in ('gmail', 'shop', 'browser')),
  constraint order_items_desc_chk check (description = btrim(description) and length(description) > 0 and length(description) <= 200),
  constraint order_items_retailer_chk check (retailer = btrim(retailer) and length(retailer) > 0 and length(retailer) <= 80),
  constraint order_items_order_no_chk check (
    order_number is null
    or (order_number = btrim(order_number) and length(order_number) > 0 and length(order_number) <= 40)
  ),
  constraint order_items_image_url_chk check (
    image_url is null or (image_url = btrim(image_url) and length(image_url) between 12 and 500)
  ),
  constraint order_items_product_url_chk check (
    product_url is null or (product_url = btrim(product_url) and length(product_url) between 12 and 500)
  ),
  constraint order_items_image_path_chk check (
    image_path is null or (image_path = btrim(image_path) and length(image_path) between 8 and 200)
  ),
  constraint order_items_key_chk check (order_key = btrim(order_key) and length(order_key) > 0 and length(order_key) <= 120),
  constraint order_items_note_chk check (shipment_note is null or (shipment_note = btrim(shipment_note) and length(shipment_note) <= 200))
);

comment on table public.order_items is
  'Merchandise lines for one charge. Tax, shipping and discounts are already spread into allocated_amount, and those amounts sum to abs(transactions.amount). No card number and no account credentials. Person assignment is optional until the user answers; transaction_people is still the who-split and must sum to the charge.';
comment on column public.order_items.transaction_id is
  'The charge these lines belong to. A partial shipment is a different charge with the same order_key.';
comment on column public.order_items.order_key is
  'Groups one merchant order across charges. The merchant order id when the user confirmed it is not a card number, otherwise a key the bot made from merchant, date and amount.';
comment on column public.order_items.line_no is
  'Line number within this charge, starting at 1. Unique per transaction.';
comment on column public.order_items.description is
  'Item name the user was shown. Not a card number.';
comment on column public.order_items.quantity is
  'How many of this item.';
comment on column public.order_items.unit_price is
  'Price each, before tax, shipping and discounts. When the lookup did not name one, it is item_amount divided by quantity, rounded to the cent.';
comment on column public.order_items.item_amount is
  'Merchandise dollars for this line, before tax, shipping and discounts. The spread uses this, not unit_price times quantity, so a rounded unit price cannot move the total.';
comment on column public.order_items.tax_share is
  'This line''s cents of the tax that belongs to this charge.';
comment on column public.order_items.shipping_share is
  'This line''s cents of the shipping that belongs to this charge.';
comment on column public.order_items.discount_share is
  'This line''s cents of the discount that belongs to this charge, as a positive number.';
comment on column public.order_items.allocated_amount is
  'Line amount after tax, shipping and discounts are spread in. item_amount + tax_share + shipping_share - discount_share. Lines on one charge sum to abs(transactions.amount). This is the amount a person purchase uses. It is not added again on top of transaction_people.';
comment on column public.order_items.person_id is
  'Who this line is for, after the user answers. Null when the whole charge is not for anyone specific. Deleting a person who still has lines is refused; set people.active = false instead.';
comment on column public.order_items.source is
  'Where the lines were read: gmail, shop, or browser. Browser means the user said yes to opening the retailer''s order history. Not a password and not a card.';
comment on column public.order_items.retailer is
  'amazon, walmart, target, shop, or the store name the user confirmed.';
comment on column public.order_items.order_number is
  'The retailer''s order number when the lookup showed one and it is not a card number. Null when it was not shown. Partial shipments of one order share this number.';
comment on column public.order_items.image_url is
  'HTTPS address of the product photo from the receipt email, the Shop order, or the retailer order page. Null when there was no photo. A tracking pixel is refused. The bytes are not stored here.';
comment on column public.order_items.product_url is
  'HTTPS address of the product page, when the lookup showed one. Null otherwise.';
comment on column public.order_items.image_path is
  'Optional path of a copy in the private bill-documents bucket (yyyy/mm/uuid-file). Null when nothing was cached. Not a URL and not a credential.';
comment on column public.order_items.shipment_note is
  'Optional, such as which shipment this charge is. Not a secret.';
comment on column public.order_items.created_at is
  'When these lines were saved.';

create index if not exists order_items_order_key_idx on public.order_items (order_key);
create index if not exists order_items_person_idx on public.order_items (person_id);

alter table public.order_items enable row level security;
revoke all on public.order_items from anon, authenticated;

create or replace function public.enforce_order_items_sum()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $fn$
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

  select count(*)::integer, coalesce(sum(allocated_amount), 0)::numeric(12,2)
    into v_n, v_sum
  from public.order_items
  where transaction_id = v_tx;

  if v_n = 0 then
    return null;
  end if;

  select abs(amount)::numeric(12,2) into v_abs
  from public.transactions
  where id = v_tx;

  if v_abs is null then
    raise exception 'order items remain on missing transaction %', v_tx
      using errcode = '23514';
  end if;

  if v_sum is distinct from v_abs then
    raise exception 'order items for transaction % sum to % but the transaction amount is %',
      v_tx, v_sum, v_abs
      using errcode = '23514';
  end if;
  return null;
end;
$fn$;

comment on function public.enforce_order_items_sum() is
  'Deferred check: order item allocated amounts, when any lines exist, sum to abs(transactions.amount). Zero lines is allowed (no lookup saved).';

revoke all on function public.enforce_order_items_sum() from public, anon, authenticated;

drop trigger if exists order_items_sum_trg on public.order_items;
create constraint trigger order_items_sum_trg
  after insert or update or delete on public.order_items
  deferrable initially deferred
  for each row
  execute function public.enforce_order_items_sum();

drop trigger if exists transactions_order_items_sum_trg on public.transactions;
create constraint trigger transactions_order_items_sum_trg
  after update of amount on public.transactions
  deferrable initially deferred
  for each row
  when (old.amount is distinct from new.amount)
  execute function public.enforce_order_items_sum();

-- Null when an https URL is safe to store. tracking_pixel, url_invalid,
-- card_number or secret_value otherwise. A blank URL is treated as absent.
create or replace function public.order_item_url_problem(p_url text)
returns text
language plpgsql
immutable
security invoker
set search_path = ''
as $fn$
declare
  v_url text := nullif(btrim(coalesce(p_url, '')), '');
begin
  if v_url is null then
    return null;
  end if;
  if v_url !~ '^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}(/[^[:space:]]*)?$'
     or v_url ~ '^https://[^/]*@'
     or length(v_url) > 500
     or v_url ~* '^https?://[^[:space:]/]+@' then
    return 'url_invalid';
  end if;
  if public.text_has_card_number(v_url) then
    return 'card_number';
  end if;
  if public.text_has_secret(v_url) then
    return 'secret_value';
  end if;
  -- Open-tracking pixels and 1x1 beacons. A normal product photo is kept.
  if v_url ~* '(tracking[-_]?pixel|email[-_]?open|/wf/open|spacer\.gif|blank\.gif|clear\.gif|pixel\.gif|beacon\.gif|1x1\.gif)'
     or v_url ~* '[?&](width|w)=1(&[a-z0-9_]+=[^&]*)*&(height|h)=1'
     or v_url ~* '[?&](height|h)=1(&[a-z0-9_]+=[^&]*)*&(width|w)=1' then
    return 'tracking_pixel';
  end if;
  return null;
end;
$fn$;

comment on function public.order_item_url_problem(text) is
  'Null when a product or image URL is safe to store. tracking_pixel for an open-tracker or a 1x1 beacon. url_invalid when it is not a plain https URL. A blank value is absent, not an error.';

revoke all on function public.order_item_url_problem(text) from public, anon, authenticated;

-- Replace the lines on one charge. Always saves the lines once the user confirms
-- they are the right items, including before anyone is chosen. Does not write
-- transaction_people. Refuses when person rows already exist. Clear people first
-- to redo the items. Refuses a transfer or income row.
create or replace function public.save_order_items(
  p_transaction_id bigint,
  p_order_key text,
  p_retailer text,
  p_source text,
  p_items jsonb,
  p_tax numeric,
  p_shipping numeric,
  p_discount numeric,
  p_order_number text default null,
  p_shipment_note text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_tx public.transactions%rowtype;
  v_key text;
  v_retailer text;
  v_order_no text;
  v_note text;
  v_lines jsonb;
  v_line jsonb;
  v_src jsonb;
  v_image text;
  v_product text;
  v_path text;
  v_url_problem text;
  v_sum numeric(12,2);
  v_merch numeric(12,2);
  v_expected numeric(12,2);
begin
  if p_source is null or p_source not in ('gmail', 'shop', 'browser') then
    raise exception 'source_invalid';
  end if;

  v_key := btrim(coalesce(p_order_key, ''));
  v_retailer := btrim(coalesce(p_retailer, ''));
  v_order_no := nullif(btrim(coalesce(p_order_number, '')), '');
  v_note := nullif(btrim(coalesce(p_shipment_note, '')), '');

  if v_key = '' or length(v_key) > 120 then
    raise exception 'order_key_invalid';
  end if;
  if v_retailer = '' or length(v_retailer) > 80 then
    raise exception 'retailer_invalid';
  end if;
  if v_order_no is not null and length(v_order_no) > 40 then
    raise exception 'order_number_invalid';
  end if;
  if v_note is not null and length(v_note) > 200 then
    raise exception 'shipment_note_invalid';
  end if;
  if public.text_has_card_number(v_key) or public.text_has_secret(v_key)
     or public.text_has_card_number(v_retailer) or public.text_has_secret(v_retailer)
     or public.text_has_card_number(v_order_no) or public.text_has_secret(v_order_no)
     or public.text_has_card_number(v_note) or public.text_has_secret(v_note) then
    raise exception 'item_not_storable';
  end if;

  select * into v_tx
  from public.transactions
  where id = p_transaction_id
  for update;

  if not found then
    raise exception 'transaction_not_found';
  end if;
  if coalesce(v_tx.expense_type, '') in ('transfer', 'income') then
    raise exception 'not_a_purchase';
  end if;
  if exists (
    select 1 from public.transaction_people tp where tp.transaction_id = p_transaction_id
  ) then
    raise exception 'people_already_set';
  end if;

  v_lines := public.spread_order_adjustments(p_items, p_tax, p_shipping, p_discount);

  select coalesce(sum((elem->>'item_amount')::numeric), 0)::numeric(12,2)
    into v_merch
  from jsonb_array_elements(v_lines) elem;

  v_expected := (v_merch + coalesce(p_tax, 0) + coalesce(p_shipping, 0) - coalesce(p_discount, 0))::numeric(12,2);
  if v_expected is distinct from abs(v_tx.amount)::numeric(12,2) then
    raise exception 'order_does_not_match_charge';
  end if;

  select coalesce(sum((elem->>'allocated_amount')::numeric), 0)::numeric(12,2)
    into v_sum
  from jsonb_array_elements(v_lines) elem;

  if v_sum is distinct from abs(v_tx.amount)::numeric(12,2) then
    raise exception 'order_does_not_match_charge';
  end if;

  delete from public.order_items where transaction_id = p_transaction_id;

  for v_line in select value from jsonb_array_elements(v_lines)
  loop
    select elem into v_src
    from jsonb_array_elements(p_items) elem
    where (elem->>'line_no')::integer = (v_line->>'line_no')::integer
    limit 1;

    v_image := nullif(btrim(coalesce(v_src->>'image_url', '')), '');
    v_product := nullif(btrim(coalesce(v_src->>'product_url', '')), '');
    v_path := nullif(btrim(coalesce(v_src->>'image_path', '')), '');

    v_url_problem := public.order_item_url_problem(v_image);
    if v_url_problem is not null then
      raise exception '%', v_url_problem;
    end if;
    v_url_problem := public.order_item_url_problem(v_product);
    if v_url_problem is not null then
      raise exception '%', v_url_problem;
    end if;
    if v_path is not null and (
      v_path !~ '^[0-9]{4}/[0-9]{2}/[0-9a-f-]{36}-[A-Za-z0-9._-]+$'
      or length(v_path) > 200
      or public.text_has_card_number(v_path)
      or public.text_has_secret(v_path)
    ) then
      raise exception 'image_path_invalid';
    end if;

    insert into public.order_items (
      transaction_id, order_key, line_no, description, quantity, unit_price,
      item_amount, tax_share, shipping_share, discount_share, allocated_amount,
      source, retailer, order_number, image_url, product_url, image_path, shipment_note
    ) values (
      p_transaction_id,
      v_key,
      (v_line->>'line_no')::integer,
      v_line->>'description',
      (v_line->>'quantity')::numeric,
      (v_line->>'unit_price')::numeric,
      (v_line->>'item_amount')::numeric,
      (v_line->>'tax_share')::numeric,
      (v_line->>'shipping_share')::numeric,
      (v_line->>'discount_share')::numeric,
      (v_line->>'allocated_amount')::numeric,
      p_source,
      v_retailer,
      v_order_no,
      v_image,
      v_product,
      v_path,
      v_note
    );
  end loop;

  return jsonb_build_object(
    'ok', true,
    'transaction_id', p_transaction_id,
    'order_key', v_key,
    'retailer', v_retailer,
    'order_number', v_order_no,
    'source', p_source,
    'charge', abs(v_tx.amount),
    'tax', coalesce(p_tax, 0),
    'shipping', coalesce(p_shipping, 0),
    'discount', coalesce(p_discount, 0),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'line_no', oi.line_no,
        'description', oi.description,
        'quantity', oi.quantity,
        'unit_price', oi.unit_price,
        'allocated_amount', oi.allocated_amount,
        'image_url', oi.image_url,
        'product_url', oi.product_url,
        'image_path', oi.image_path
      ) order by oi.line_no), '[]'::jsonb)
      from public.order_items oi
      where oi.transaction_id = p_transaction_id
    ),
    'items_total', v_sum
  );
end;
$fn$;

comment on function public.save_order_items(bigint, text, text, text, jsonb, numeric, numeric, numeric, text, text) is
  'Replace order_items for one charge. Always call this once the user confirms the lines, before or with the who-for answer. Merchandise + tax + shipping - discount must equal abs(amount). Spreads those three adjustments in proportion to item prices and rounds to the cent. Stores retailer, order number, image_url, product_url and an optional bill-documents image_path. Refuses a tracking pixel, a card number and a credential. Does not write transaction_people. Refuses when person rows already exist, and refuses a transfer or income.';

revoke all on function public.save_order_items(bigint, text, text, text, jsonb, numeric, numeric, numeric, text, text) from public, anon, authenticated;

-- After the user answers item by item, or says the whole charge is one person.
-- Every line is included exactly once. A mix of "a person" and "not for anyone"
-- is rejected, because person rows have to sum to the whole charge or be empty.
-- Groups lines by person and calls set_transaction_people with the allocated sums.
create or replace function public.assign_order_item_people(
  p_transaction_id bigint,
  p_assignments jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_asg jsonb;
  v_line integer;
  v_seen integer[] := array[]::integer[];
  v_none boolean;
  v_any_none boolean := false;
  v_any_person boolean := false;
  v_person_id text;
  v_name text;
  v_rel text;
  v_key text;
  v_amount numeric(12,2);
  v_splits jsonb := '[]'::jsonb;
  v_keys text[] := array[]::text[];
  v_ids text[] := array[]::text[];
  v_names text[] := array[]::text[];
  v_rels text[] := array[]::text[];
  v_amts numeric(12,2)[] := array[]::numeric(12,2)[];
  v_idx integer;
  v_i integer;
  v_line_person text[] := array[]::text[];
  v_line_nos integer[] := array[]::integer[];
  v_result jsonb;
  v_who text;
begin
  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array' then
    raise exception 'assignments_must_be_array';
  end if;
  if not exists (select 1 from public.transactions t where t.id = p_transaction_id) then
    raise exception 'transaction_not_found';
  end if;
  if not exists (select 1 from public.order_items oi where oi.transaction_id = p_transaction_id) then
    raise exception 'order_items_missing';
  end if;

  for v_asg in select value from jsonb_array_elements(p_assignments)
  loop
    if jsonb_typeof(v_asg) <> 'object' then
      raise exception 'assignment_must_be_object';
    end if;
    if public.connection_detail_problem(v_asg) is not null then
      raise exception 'item_not_storable';
    end if;
    begin
      v_line := (v_asg->>'line_no')::integer;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'line_no_invalid';
    end;
    if v_line is null or v_line <= 0 or v_line = any (v_seen) then
      raise exception 'line_no_invalid';
    end if;
    if not exists (
      select 1 from public.order_items oi
      where oi.transaction_id = p_transaction_id and oi.line_no = v_line
    ) then
      raise exception 'line_not_found';
    end if;
    v_seen := v_seen || v_line;

    begin
      v_none := coalesce((v_asg->>'none')::boolean, false);
    exception when invalid_text_representation then
      raise exception 'assignment_conflict';
    end;
    v_person_id := nullif(btrim(coalesce(v_asg->>'person_id', '')), '');
    v_name := nullif(btrim(coalesce(v_asg->>'name', '')), '');
    v_rel := null;
    if v_none and (v_person_id is not null or v_name is not null) then
      raise exception 'assignment_conflict';
    end if;
    if v_none then
      v_any_none := true;
      v_key := null;
    elsif v_person_id is not null then
      if not exists (select 1 from public.people p where p.id = v_person_id) then
        raise exception 'person_not_found';
      end if;
      v_any_person := true;
      v_key := 'id:' || v_person_id;
    elsif v_name is not null then
      v_any_person := true;
      v_key := 'name:' || lower(v_name);
      v_rel := nullif(btrim(coalesce(v_asg->>'relationship', '')), '');
    else
      raise exception 'person_required';
    end if;

    v_line_nos := v_line_nos || v_line;
    v_line_person := v_line_person || coalesce(v_key, '');

    if v_key is not null then
      v_idx := array_position(v_keys, v_key);
      select oi.allocated_amount into v_amount
      from public.order_items oi
      where oi.transaction_id = p_transaction_id and oi.line_no = v_line;

      if v_idx is null then
        v_keys := array_append(v_keys, v_key);
        v_ids := array_append(v_ids, v_person_id);
        v_names := array_append(v_names, v_name);
        v_rels := array_append(v_rels, v_rel);
        v_amts := array_append(v_amts, v_amount);
      else
        v_amts[v_idx] := v_amts[v_idx] + v_amount;
        if v_rels[v_idx] is null and v_rel is not null then
          v_rels[v_idx] := v_rel;
        end if;
      end if;
    end if;
  end loop;

  if exists (
    select 1 from public.order_items oi
    where oi.transaction_id = p_transaction_id
      and not (oi.line_no = any (v_seen))
  ) then
    raise exception 'line_missing';
  end if;

  if v_any_none and v_any_person then
    raise exception 'mixed_assignment';
  end if;

  if not v_any_person then
    update public.order_items
    set person_id = null
    where transaction_id = p_transaction_id;
    v_result := public.set_transaction_people(p_transaction_id, '[]'::jsonb);
    return v_result || jsonb_build_object('order_items', true, 'mixed', false);
  end if;

  for v_i in 1..cardinality(v_keys) loop
    if v_ids[v_i] is not null then
      v_splits := v_splits || jsonb_build_array(jsonb_build_object(
        'person_id', v_ids[v_i],
        'amount', v_amts[v_i]
      ));
    else
      v_splits := v_splits || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
        'name', v_names[v_i],
        'relationship', v_rels[v_i],
        'amount', v_amts[v_i]
      )));
    end if;
  end loop;

  v_result := public.set_transaction_people(p_transaction_id, v_splits);

  for v_i in 1..cardinality(v_line_nos) loop
    v_who := v_line_person[v_i];
    if v_who like 'id:%' then
      update public.order_items
      set person_id = substr(v_who, 4)
      where transaction_id = p_transaction_id and line_no = v_line_nos[v_i];
    elsif v_who like 'name:%' then
      update public.order_items oi
      set person_id = p.id
      from public.people p
      where oi.transaction_id = p_transaction_id
        and oi.line_no = v_line_nos[v_i]
        and lower(p.name) = substr(v_who, 6);
    end if;
  end loop;

  return v_result || jsonb_build_object(
    'order_items', true,
    'mixed', false,
    'lines', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'line_no', oi.line_no,
        'description', oi.description,
        'quantity', oi.quantity,
        'unit_price', oi.unit_price,
        'allocated_amount', oi.allocated_amount,
        'image_url', oi.image_url,
        'product_url', oi.product_url,
        'image_path', oi.image_path,
        'person_id', oi.person_id,
        'person_name', p.name
      ) order by oi.line_no), '[]'::jsonb)
      from public.order_items oi
      left join public.people p on p.id = oi.person_id
      where oi.transaction_id = p_transaction_id
    )
  );
end;
$fn$;

comment on function public.assign_order_item_people(bigint, jsonb) is
  'Set who each order line is for, then write transaction_people from the allocated amounts grouped by person. Pass one object per line: {line_no, person_id} or {line_no, name, relationship} or {line_no, none: true}. Amounts are the line allocated_amount values, so they sum to the charge. A mix of a person and none is rejected and nothing is written. One person on every line is the whole charge. All none clears people. Does not change category, vendor, allocations or bucket spent.';

revoke all on function public.assign_order_item_people(bigint, jsonb) from public, anon, authenticated;

create or replace view public.order_lines
with (security_invoker = true) as
select
  oi.id,
  oi.transaction_id,
  oi.order_key,
  oi.line_no,
  oi.description,
  oi.quantity,
  oi.unit_price,
  oi.item_amount,
  oi.tax_share,
  oi.shipping_share,
  oi.discount_share,
  oi.allocated_amount,
  oi.person_id,
  p.name as person_name,
  oi.source,
  oi.retailer,
  oi.order_number,
  oi.image_url,
  oi.product_url,
  oi.image_path,
  oi.shipment_note,
  oi.created_at,
  t.date as transaction_date,
  t.amount as transaction_amount,
  t.description as transaction_description,
  t.account_id
from public.order_items oi
join public.transactions t on t.id = oi.transaction_id
left join public.people p on p.id = oi.person_id;

comment on view public.order_lines is
  'Order lines with the charge they belong to. Same order_key on more than one transaction_id is a partial shipment. Lines already listed here are claimed; do not offer them for a later charge.';

revoke all on public.order_lines from anon, authenticated;

create or replace view public.order_item_check
with (security_invoker = true) as
select
  t.id as transaction_id,
  t.date,
  t.amount,
  sum(oi.allocated_amount) as items_total,
  abs(t.amount) - sum(oi.allocated_amount) as remainder,
  count(*)::integer as lines
from public.transactions t
join public.order_items oi on oi.transaction_id = t.id
group by t.id, t.date, t.amount;

comment on view public.order_item_check is
  'Allocated line totals versus the charge. remainder is 0 on committed rows. A transaction with no order lines is omitted.';

revoke all on public.order_item_check from anon, authenticated;

-- Record one source the user picked. Does not connect anything and does not
-- store a credential. Browser portals keep the login in the vault named here
-- (grok or 1password); this row holds the portal name, the URL, and the steps.
create or replace function public.save_connection_choice(
  p_source text,
  p_status text,
  p_detail jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_source text := lower(btrim(coalesce(p_source, '')));
  v_status text := lower(btrim(coalesce(p_status, '')));
  v_detail jsonb := coalesce(p_detail, '{}'::jsonb);
  v_key text;
  v_problem text;
  v_allowed text[];
  v_conn jsonb;
  v_browser jsonb;
  v_id text;
  v_portal text;
  v_url text;
  v_steps text;
  v_schedule text;
  v_vault text;
  v_skill text;
  v_notes text;
  v_account text;
  v_obj jsonb;
  v_now text := to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
begin
  if jsonb_typeof(v_detail) <> 'object' then
    raise exception 'detail_must_be_object';
  end if;

  v_problem := public.connection_detail_problem(v_detail);
  if v_problem is not null then
    raise exception '%', v_problem;
  end if;

  if v_source in ('finance', 'paypal', 'x_money', 'robinhood', 'webull', 'shop', 'gmail') then
    if v_status not in ('connected', 'skipped', 'later') then
      raise exception 'connection_status_invalid';
    end if;
    v_allowed := array['notes'];
  elsif v_source in ('venmo', 'cash_app') then
    if v_status not in ('csv', 'browser', 'skipped', 'later') then
      raise exception 'connection_status_invalid';
    end if;
    v_allowed := array['notes'];
    if v_status = 'browser' then
      if not exists (
        select 1
        from public.settings s
        cross join lateral jsonb_array_elements(
          case
            when jsonb_typeof(s.value->'browser') = 'array' then s.value->'browser'
            else '[]'::jsonb
          end
        ) b
        where s.key = 'connections'
          and (
            (v_source = 'venmo' and (b->>'id' = 'venmo' or lower(b->>'portal_name') = 'venmo'))
            or (v_source = 'cash_app' and (b->>'id' = 'cash-app' or lower(b->>'portal_name') in ('cash app', 'cashapp')))
          )
      ) then
        raise exception 'browser_portal_required';
      end if;
    end if;
  elsif v_source = 'browser' then
    if v_status not in ('pending_teach', 'taught', 'skipped') then
      raise exception 'connection_status_invalid';
    end if;
    v_allowed := array['id', 'portal_name', 'url', 'schedule', 'vault', 'skill_name', 'steps', 'account_id', 'notes'];
  else
    raise exception 'connection_source_invalid';
  end if;

  for v_key in select jsonb_object_keys(v_detail)
  loop
    if not (v_key = any (v_allowed)) then
      raise exception 'unknown_field';
    end if;
  end loop;

  insert into public.settings (key, value)
  values ('connections', '{}'::jsonb)
  on conflict (key) do nothing;

  select s.value into v_conn
  from public.settings s
  where s.key = 'connections'
  for update;

  if v_conn is null or jsonb_typeof(v_conn) <> 'object' then
    v_conn := '{}'::jsonb;
  end if;

  if v_source <> 'browser' then
    v_notes := nullif(btrim(coalesce(v_detail->>'notes', '')), '');
    if v_notes is not null and length(v_notes) > 200 then
      raise exception 'notes_too_long';
    end if;
    v_obj := jsonb_strip_nulls(jsonb_build_object(
      'status', v_status,
      'asked_at', v_now,
      'notes', v_notes
    ));
    v_conn := jsonb_set(v_conn, array[v_source], v_obj, true);
  else
    v_portal := btrim(coalesce(v_detail->>'portal_name', ''));
    v_url := btrim(coalesce(v_detail->>'url', ''));
    v_steps := nullif(btrim(coalesce(v_detail->>'steps', '')), '');
    v_schedule := nullif(lower(btrim(coalesce(v_detail->>'schedule', ''))), '');
    v_vault := nullif(lower(btrim(coalesce(v_detail->>'vault', ''))), '');
    v_skill := nullif(lower(btrim(coalesce(v_detail->>'skill_name', ''))), '');
    v_notes := nullif(btrim(coalesce(v_detail->>'notes', '')), '');
    v_account := nullif(btrim(coalesce(v_detail->>'account_id', '')), '');
    v_id := nullif(lower(btrim(coalesce(v_detail->>'id', ''))), '');

    if v_portal = '' or length(v_portal) > 80 or v_portal <> btrim(v_portal) then
      raise exception 'portal_name_invalid';
    end if;
    if v_url !~ '^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}(/[^[:space:]]*)?$'
       or v_url ~ '^https://[^/]*@'
       or length(v_url) > 300 then
      raise exception 'url_invalid';
    end if;
    if v_notes is not null and length(v_notes) > 200 then
      raise exception 'notes_too_long';
    end if;
    if v_steps is not null and length(v_steps) > 4000 then
      raise exception 'steps_too_long';
    end if;
    if v_id is null then
      v_id := coalesce(public.person_slug(v_portal), 'portal');
    end if;
    if v_id !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_id) > 80 then
      raise exception 'portal_id_invalid';
    end if;
    if v_schedule is not null and v_schedule not in ('daily', 'weekly', 'with_huddle') then
      raise exception 'schedule_invalid';
    end if;
    if v_vault is not null and v_vault not in ('grok', '1password') then
      raise exception 'vault_invalid';
    end if;
    if v_account is not null and not exists (select 1 from public.accounts a where a.id = v_account) then
      raise exception 'account_not_found';
    end if;

    if v_status = 'taught' then
      if v_steps is null then
        raise exception 'steps_required';
      end if;
      if v_schedule is null then
        raise exception 'schedule_required';
      end if;
      if v_vault is null then
        raise exception 'vault_required';
      end if;
      if v_skill is null then
        v_skill := v_id || '-transactions';
      end if;
    elsif v_status = 'pending_teach' then
      if v_vault is null then
        raise exception 'vault_required';
      end if;
    elsif v_status = 'skipped' then
      v_steps := null;
    end if;

    if v_skill is not null and (v_skill !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_skill) > 80) then
      raise exception 'skill_name_invalid';
    end if;

    v_obj := jsonb_strip_nulls(jsonb_build_object(
      'id', v_id,
      'portal_name', v_portal,
      'url', v_url,
      'status', v_status,
      'schedule', v_schedule,
      'vault', v_vault,
      'skill_name', v_skill,
      'steps', v_steps,
      'account_id', v_account,
      'notes', v_notes,
      'asked_at', v_now,
      'taught_at', case when v_status = 'taught' then v_now else null end
    ));

    v_browser := v_conn->'browser';
    if v_browser is null or jsonb_typeof(v_browser) <> 'array' then
      v_browser := '[]'::jsonb;
    end if;

    select coalesce(jsonb_agg(elem), '[]'::jsonb)
      into v_browser
    from jsonb_array_elements(v_browser) elem
    where elem->>'id' is distinct from v_id;

    v_browser := v_browser || jsonb_build_array(v_obj);
    v_conn := jsonb_set(v_conn, '{browser}', v_browser, true);
  end if;

  update public.settings
  set value = v_conn
  where key = 'connections';

  return jsonb_build_object(
    'ok', true,
    'source', v_source,
    'status', v_status,
    'saved', v_obj
  );
end;
$fn$;

comment on function public.save_connection_choice(text, text, jsonb) is
  'Record one source the user picked, under settings.connections. Connector sources (finance, paypal, x_money, robinhood, webull, shop, gmail) take connected, skipped or later. venmo and cash_app take csv, browser, skipped or later; browser requires a browser portal already saved (Venmo, or Cash App). A browser portal takes pending_teach, taught or skipped, and stores portal_name, an https URL, which vault holds the login (grok or 1password), and on taught the steps and schedule. Refuses a password, PIN, card number, CVV, one-time code or security answer. Does not connect an account and does not move money.';

revoke all on function public.save_connection_choice(text, text, jsonb) from public, anon, authenticated;

-- One row per saved line that has a person. amount is allocated_amount, the
-- line after tax, shipping and discounts. It is the same money as
-- transaction_people, not a second copy: summing these lines for one charge
-- equals that person's transaction_people amount when every line has a person.
-- A charge with people but no lines (a coffee, a bill) is not in this view.
create or replace view public.person_purchases
with (security_invoker = true) as
select
  p.id as person_id,
  p.name as person_name,
  p.relationship,
  extract(year from t.date)::integer as year,
  oi.description as item,
  oi.quantity,
  oi.unit_price,
  oi.allocated_amount as amount,
  t.date,
  oi.retailer,
  oi.order_number,
  oi.image_url,
  oi.product_url,
  oi.image_path,
  oi.source,
  t.id as transaction_id,
  oi.line_no,
  public.transaction_is_christmas(t.id) as christmas,
  case
    when public.transaction_is_christmas(t.id) and cs.open then cs.season_year
    when public.transaction_is_christmas(t.id) and extract(month from t.date)::integer = 1
      then extract(year from t.date)::integer - 1
    when public.transaction_is_christmas(t.id) then extract(year from t.date)::integer
    else null
  end as christmas_year
from public.order_items oi
join public.transactions t on t.id = oi.transaction_id
join public.people p on p.id = oi.person_id
left join lateral public.christmas_season(t.date) cs on true
where coalesce(t.expense_type, '') not in ('transfer', 'income')
  and t.amount < 0;

comment on view public.person_purchases is
  'What was bought for each person: item, amount after tax shipping and discounts, date, retailer, and the photo and product links when they were saved. year is the calendar year of the charge. christmas_year is the Christmas season when the charge is Christmas spending, including a January gift counted in the year before. Lines with no person are omitted. These amounts are not added on top of transaction_people.';

revoke all on public.person_purchases from anon, authenticated;

-- Same snapshot as 0011, plus person_purchases for the shareable Page.
-- The monthly PDFs do not read this key. They stay the budget plan and
-- where-the-money-went reports.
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
 'person_purchases', (
    select coalesce(jsonb_agg(jsonb_build_object(
      'person_id', pp.person_id,
      'person', pp.person_name,
      'relationship', pp.relationship,
      'year', pp.year,
      'item', pp.item,
      'quantity', pp.quantity,
      'unit_price', pp.unit_price,
      'amount', pp.amount,
      'date', pp.date,
      'retailer', pp.retailer,
      'order_number', pp.order_number,
      'image_url', pp.image_url,
      'product_url', pp.product_url,
      'image_path', pp.image_path,
      'source', pp.source,
      'christmas', pp.christmas,
      'christmas_year', pp.christmas_year
    ) order by pp.date desc, pp.person_name, pp.line_no), '[]'::jsonb)
    from public.person_purchases pp),
 'debts', (select coalesce(jsonb_agg(jsonb_build_object('order',d.snowball_order,'name',d.name,'apr',d.apr,'min',d.min_payment,'start',d.starting_balance,
     'paid',(select coalesce(sum(amount),0) from public.debt_payments p where p.debt_id=d.id)) order by d.snowball_order),'[]') from public.debts d where active)
);
$$;

revoke all on function public.dashboard_snapshot(date) from public, anon, authenticated;
