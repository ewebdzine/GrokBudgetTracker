-- FAKE sample data for trying the tracker. Run after all migrations (0001-0012) and seed_categories.sql. Every name, amount, and image URL is invented.
insert into public.accounts (id,name,nickname,institution,account_type,last4,mask,kind,owner_name,funding_role) values
 ('chk-bills','Bills checking','Bills checking','Example Community Bank','checking','1111','1111','checking','Alex Sample','bills'),
 ('card-spend','Spending debit card','Spending card','Example Fintech','checking','2222','2222','checking','Alex Sample','spending'),
 ('cc-payoff','Rewards credit card','Payoff card','Example Card Co','credit_card','3333','3333','credit_card','Alex Sample','debt');
insert into public.income_sources (id,name,expected_amount,due_day,account_id,active,frequency,next_expected_date) values
 ('client-a','Client A retainer',3000,1,'chk-bills',true,'monthly','2026-02-01'),
 ('client-b','Client B retainer',1500,1,'chk-bills',true,'monthly','2026-02-01'),
 ('paycheck','Part-time paycheck',620,null,'chk-bills',true,'biweekly','2026-01-16');
insert into public.income_events (id,source_id,month,received_date,amount,account_id,kind,notes) values
 ('client-a-2026-01','client-a','2026-01-01','2026-01-02',3000,'chk-bills','income','January retainer'),
 ('paycheck-2026-01-02','paycheck','2026-01-01','2026-01-02',620,'chk-bills','income','Paycheck');
insert into public.bill_templates (id,name,default_amount,due_day,category,payee_hint) values
 ('mortgage','Mortgage',1200,1,'Housing','EXAMPLE MORTGAGE'),('electric','Electric',140,12,'Utilities','EXAMPLE POWER'),
 ('internet','Internet',70,18,'Utilities','EXAMPLE ISP'),('auto-ins','Auto insurance',110,20,'Insurance','EXAMPLE INS'),('streaming','Streaming',16,5,'Subscriptions','STREAMCO');
insert into public.bill_instances (template_id,month,due_date,amount,status,paid_amount,paid_date,paid_from)
 select id,'2026-01-01',make_date(2026,1,due_day),default_amount,case when due_day<=12 then 'cleared' else 'unpaid' end,
        case when due_day<=12 then default_amount end, case when due_day<=12 then make_date(2026,1,due_day) end, case when due_day<=12 then 'chk-bills' end
 from public.bill_templates;
insert into public.one_off_bills (id,payee,amount,month,due_date,status) values ('dentist-2026-01','Example Dental',180,'2026-01-01','2026-01-25','unpaid');
-- Fake payment pages only (example.com). The user only says where to go.
-- payment_instructions is what Grok wrote after a payment, and it holds no password, PIN, card number, CVV, or one-time code.
update public.bill_templates set autopay = true,
  payment_url = 'https://example.com/pay/electric'
  where id = 'electric';
update public.bill_templates set autopay = true where id = 'streaming';
update public.bill_templates set
  payment_url = 'https://example.com/pay/internet',
  payment_instructions = E'1. Open https://example.com/pay/internet\n2. Sign in with the password-manager item "Example ISP"\n3. Open Pay bill\n4. Choose the bills account ending 1111 and the amount due\n5. Confirm and submit\n6. Done when the page says Payment received and shows a confirmation number'
  where id = 'internet';
update public.one_off_bills set
  payment_url = 'https://example.com/pay/dental'
  where id = 'dentist-2026-01';

-- Made-up vendors. Patterns are canonical description keys (see vendor_description_key).
-- Example Dental has a pattern taken from the sample bill text. Example Grocery is
-- intentionally not a vendor yet: two charges below share that description and stay
-- in vendor_review_groups until someone confirms them. The uncategorized transfer
-- stays in that view too, until it is marked a transfer or "No vendor".
insert into public.vendors (id, name, website, notes) values
 ('example-mortgage','Example Mortgage','https://example.com/mortgage',null),
 ('example-power','Example Power','https://example.com/power','Sample autopay utility'),
 ('example-isp','Example ISP','https://example.com/pay/internet',null),
 ('example-ins','Example Insurance',null,null),
 ('streamco','Streamco','https://example.com/stream',null),
 ('example-dental','Example Dental','https://example.com/pay/dental',null),
 ('corner-cafe','Corner Cafe',null,'Sample neighborhood cafe');
insert into public.vendor_patterns (vendor_id, pattern, match_kind) values
 ('example-mortgage', public.vendor_description_key('EXAMPLE MORTGAGE'), 'prefix'),
 ('example-power', public.vendor_description_key('EXAMPLE POWER'), 'prefix'),
 ('example-power', public.vendor_description_key('EXAMPLE POWER AUTOPAY'), 'exact'),
 ('example-isp', public.vendor_description_key('EXAMPLE ISP'), 'prefix'),
 ('example-ins', public.vendor_description_key('EXAMPLE INS'), 'prefix'),
 ('streamco', public.vendor_description_key('STREAMCO'), 'prefix'),
 ('example-dental', public.vendor_description_key('EXAMPLE DENTAL'), 'exact'),
 ('corner-cafe', public.vendor_description_key('CORNER CAFE'), 'exact');
update public.bill_templates set vendor_id = 'example-mortgage' where id = 'mortgage';
update public.bill_templates set vendor_id = 'example-power' where id = 'electric';
update public.bill_templates set vendor_id = 'example-isp' where id = 'internet';
update public.bill_templates set vendor_id = 'example-ins' where id = 'auto-ins';
update public.bill_templates set vendor_id = 'streamco' where id = 'streaming';
update public.one_off_bills set vendor_id = 'example-dental' where id = 'dentist-2026-01';
insert into public.spending_budgets values ('groceries','Groceries',500,'card-spend',1),('fuel','Fuel',250,'card-spend',2),('dining','Food (eating out)',150,'card-spend',3),('shopping','Shopping',100,'card-spend',4);
insert into public.budget_months (budget_id,month,planned,spent) values ('groceries','2026-01-01',500,310),('fuel','2026-01-01',250,120),('dining','2026-01-01',150,95),('shopping','2026-01-01',100,40);
insert into public.transfers values ('budget-2026-01','2026-01-01','chk-bills','card-spend',1000,1000,'2026-01-02',null,'done','Monthly spending budget');
insert into public.transactions (plaid_id,external_id,account_id,date,amount,description,category,bank_status) values
 ('sample-1','sample-1','chk-bills','2026-01-02',3000,'CLIENT A ACH DEPOSIT','Income','posted'),
 ('sample-2','sample-2','chk-bills','2026-01-01',-1200,'EXAMPLE MORTGAGE PMT','Housing','posted'),
 ('sample-3','sample-3','chk-bills','2026-01-02',-1000,'TRANSFER TO SPENDING CARD','Transfer','posted'),
 ('sample-4','sample-4','chk-bills','2026-01-12',-140,'EXAMPLE POWER AUTOPAY','Utilities','posted'),
 ('sample-5','sample-5','chk-bills','2026-01-14',-22.50,'CORNER CAFE','Food (eating out)','pending'),
 ('sample-7','sample-7','card-spend','2026-01-16',-18.40,'CORNER CAFE #1842',null,'posted'),
 ('sample-8','sample-8','card-spend','2026-01-04',-42.18,'EXAMPLE GROCERY 100',null,'posted'),
 ('sample-9','sample-9','card-spend','2026-01-11',-16.40,'EXAMPLE GROCERY #204',null,'posted');
update public.transactions t set matched_bill_instance=b.id from public.bill_instances b join public.bill_templates bt on bt.id=b.template_id
 where t.description like bt.payee_hint||'%' and b.month='2026-01-01';
insert into public.debts (snowball_order,name,apr,min_payment,starting_balance,as_of,account_id) values
 (1,'Store card',24.99,35,900,'2026-01-01',null),(2,'Payoff card',21.5,90,4200,'2026-01-01','cc-payoff'),(3,'Auto loan',6.9,320,11000,'2026-01-01',null);
insert into public.settings values ('snowball','{"extra_per_month":200}'),('balances','{"chk-bills":{"available":2450.00,"as_of":"2026-01-14"}}');

-- link income rows to their deposits
insert into public.transactions (plaid_id,external_id,account_id,date,amount,description,category,bank_status) values ('sample-6','sample-6','chk-bills','2026-01-02',620,'EXAMPLE EMPLOYER PAYROLL','Income','posted');
update public.income_events e set transaction_id = t.id from public.transactions t where (e.id,t.external_id) in (('client-a-2026-01','sample-1'),('paycheck-2026-01-02','sample-6'));
update public.transactions t set expense_type='income', review_status='categorized', matched_income_event=e.id from public.income_events e where e.transaction_id=t.id;
update public.transactions set vendor_id = 'example-mortgage' where external_id = 'sample-2';
update public.transactions set vendor_id = 'example-power' where external_id = 'sample-4';
update public.transactions set vendor_id = 'corner-cafe' where external_id in ('sample-5','sample-7');

-- fake document rows (metadata only; no real files are uploaded)
insert into public.documents (storage_path,file_name,mime_type,size_bytes,sha256,doc_type,one_off_bill_id,ocr_text,notes) values
 ('2026/01/00000000-0000-4000-8000-000000000001-dentist-bill.jpg','dentist-bill.jpg','image/jpeg',245000,repeat('a',64),'bill_photo','dentist-2026-01','EXAMPLE DENTAL  Amount due $180.00  Due 01/25/2026','Sample bill photo');
insert into public.documents (storage_path,file_name,mime_type,size_bytes,sha256,doc_type,transaction_id,notes)
 select '2026/01/00000000-0000-4000-8000-000000000002-cafe-receipt.png','cafe-receipt.png','image/png',88000,repeat('b',64),'receipt',id,'Sample receipt'
 from public.transactions where external_id='sample-5';
insert into public.documents (storage_path,file_name,mime_type,size_bytes,sha256,doc_type,notes) values
 ('2026/01/00000000-0000-4000-8000-000000000003-january-statement.pdf','january-statement.pdf','application/pdf',412000,repeat('c',64),'statement','Sample statement, not linked');

-- Made-up people. Jordan is a single-person assignment on the cafe charge (any
-- transaction can have a person). The $500 marketplace charge is a Christmas
-- split: $200 + $150 + $150. The Christmas total is $800 on December 2025.
-- Riley and Avery each have a $200 sub-budget inside that $800. Jordan does not.
-- 200 + 200 does not raise the total. $400 of the total is not given to a person.
insert into public.people (id, name, relationship, notes) values
 ('jordan-sample','Jordan Sample','partner','Made-up sample person'),
 ('riley-sample','Riley Sample','child','Made-up sample person'),
 ('avery-sample','Avery Sample','child','Made-up sample person');
insert into public.vendors (id, name, website) values
 ('example-marketplace','Example Marketplace','https://example.com/marketplace');
insert into public.vendor_patterns (vendor_id, pattern, match_kind) values
 ('example-marketplace', public.vendor_description_key('EXAMPLE MARKETPLACE'), 'exact');
insert into public.spending_budgets (id, name, monthly_amount, funded_by, sort, category_id) values
 ('christmas','Christmas',0,'card-spend',5,'christmas');
insert into public.budget_months (budget_id, month, planned, spent) values
 ('christmas','2025-12-01',800,500);
insert into public.transactions (plaid_id, external_id, account_id, date, amount, description, category, category_id, expense_type, matched_budget, bank_status, review_status, vendor_id) values
 ('sample-10','sample-10','card-spend','2025-12-10',-500,'EXAMPLE MARKETPLACE','Christmas','christmas','budget_bucket','christmas','posted','categorized','example-marketplace');
select public.set_transaction_people(
  (select id from public.transactions where external_id = 'sample-5'),
  '[{"person_id":"jordan-sample","amount":22.50}]'::jsonb);
-- The $500 marketplace charge is three made-up gifts. In review this is a
-- multi-select of Riley, Avery, and Jordan, then one item card each (blocks,
-- book, scarf). No line is shared. Placeholder photos only (example.com).
select public.save_order_items(
  (select id from public.transactions where external_id = 'sample-10'),
  'example-marketplace-1000',
  'Example Marketplace',
  'gmail',
  '[
    {"line_no":1,"description":"Example blocks","quantity":1,"unit_price":200.00,"item_amount":200.00,"image_url":"https://example.com/images/example-blocks.png","product_url":"https://example.com/shop/example-blocks"},
    {"line_no":2,"description":"Example book","quantity":1,"unit_price":150.00,"item_amount":150.00,"image_url":"https://example.com/images/example-book.png","product_url":"https://example.com/shop/example-book"},
    {"line_no":3,"description":"Example scarf","quantity":1,"unit_price":150.00,"item_amount":150.00,"image_url":"https://example.com/images/example-scarf.png","product_url":"https://example.com/shop/example-scarf"}
  ]'::jsonb,
  0, 0, 0,
  'EX-1000',
  'Sample order confirmation. One charge for the whole order.'
);
select public.assign_order_item_people(
  (select id from public.transactions where external_id = 'sample-10'),
  '[{"line_no":1,"person_id":"riley-sample"},{"line_no":2,"person_id":"avery-sample"},{"line_no":3,"person_id":"jordan-sample"}]'::jsonb);
insert into public.settings (key, value) values (
 'seasons',
 '{"christmas":{"2025":{"answer":"accepted","asked_at":"2025-11-28T15:00:00Z","amount":800,"bucket_id":"christmas","category_id":"christmas","budget_month":"2025-12-01","sub_budgets":"done"}}}'::jsonb
);
select public.set_christmas_person_budget(date '2025-12-01', 200, 'riley-sample');
select public.set_christmas_person_budget(date '2025-12-01', 200, 'avery-sample');
-- Jordan is on the Christmas list with no sub-budget. The Amazon charge is still
-- uncategorized, so a huddle during that season would ask about Christmas first.
-- Next year's offer reads these 2025 rows and, if they keep them, copies them
-- into 2026. The copy does not change these rows.
select public.save_christmas_bucket_person(date '2025-12-01', null, 'jordan-sample');
insert into public.transactions (plaid_id, external_id, account_id, date, amount, description, bank_status, review_status) values
 ('sample-11','sample-11','card-spend','2025-12-16',-86.40,'AMAZON MARKETPLACE','posted','needs_review');

-- January Target charge, already reviewed. Tax, shipping, and a discount are
-- spread across two made-up items so the lines equal $54.17. Not Christmas.
-- In review this is a multi-select of Jordan and Riley, then the kettle card
-- for Jordan and the mug card for Riley. Neither line is shared.
insert into public.transactions (plaid_id, external_id, account_id, date, amount, description, category, category_id, expense_type, matched_budget, bank_status, review_status) values
 ('sample-12','sample-12','card-spend','2026-01-08',-54.17,'TARGET.COM EXAMPLE','Shopping','shopping','budget_bucket','shopping','posted','categorized');
select public.save_order_items(
  (select id from public.transactions where external_id = 'sample-12'),
  'example-target-1002',
  'target',
  'gmail',
  '[
    {"line_no":1,"description":"Example kettle","quantity":1,"unit_price":20.00,"item_amount":20.00,"image_url":"https://example.com/images/example-kettle.png","product_url":"https://example.com/shop/example-kettle"},
    {"line_no":2,"description":"Example mug","quantity":1,"unit_price":30.00,"item_amount":30.00,"image_url":"https://example.com/images/example-mug.png","product_url":"https://example.com/shop/example-mug"}
  ]'::jsonb,
  3.50, 5.00, 4.33,
  'EX-1002',
  'Sample order. Tax, shipping, and a discount are in the line prices.'
);
select public.assign_order_item_people(
  (select id from public.transactions where external_id = 'sample-12'),
  '[{"line_no":1,"person_id":"jordan-sample"},{"line_no":2,"person_id":"riley-sample"}]'::jsonb);

-- A made-up credit union reached through the browser. The login is not stored.
insert into public.accounts (id, name, nickname, institution, account_type, last4, mask, kind, owner_name, funding_role) values
 ('cu-example','Example Credit Union','Example CU','Example Credit Union','other','4444','4444','other','Alex Sample','none');
select public.save_connection_choice('finance', 'connected', '{}'::jsonb);
select public.save_connection_choice('gmail', 'connected', '{}'::jsonb);
select public.save_connection_choice('shop', 'connected', '{}'::jsonb);
select public.save_connection_choice('paypal', 'skipped', '{}'::jsonb);
select public.save_connection_choice('x_money', 'skipped', '{}'::jsonb);
select public.save_connection_choice('robinhood', 'skipped', '{}'::jsonb);
select public.save_connection_choice('webull', 'skipped', '{}'::jsonb);
select public.save_connection_choice('venmo', 'csv', '{}'::jsonb);
select public.save_connection_choice('cash_app', 'skipped', '{}'::jsonb);
select public.save_connection_choice('browser', 'taught', '{
  "id": "example-credit-union",
  "portal_name": "Example Credit Union",
  "url": "https://example.com/credit-union",
  "vault": "grok",
  "schedule": "daily",
  "account_id": "cu-example",
  "steps": "Open Activity. Choose the dates. Export CSV. Columns are date, description, and amount."
}'::jsonb);
insert into public.transactions (external_id, account_id, date, amount, description, source, bank_status) values
 ('browser-example-credit-union-2026-01-09-fee','cu-example','2026-01-09',-3.00,'EXAMPLE CREDIT UNION MONTHLY FEE','browser','posted');
