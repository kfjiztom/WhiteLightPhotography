-- Smoke test for the core schema. Runs against plain Postgres with small stand-ins
-- for the parts Supabase provides (auth schema, anon/authenticated roles).
--   createdb wl_test && psql -v ON_ERROR_STOP=1 -d wl_test -f supabase/tests/smoke.sql
\set ON_ERROR_STOP on
\set QUIET on

do $$ begin
  if not exists (select from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
end $$;
create schema auth;
create schema extensions;
grant usage on schema extensions to anon, authenticated;
set search_path = public, extensions;
create table auth.users (id uuid primary key, email text, email_confirmed_at timestamptz, raw_user_meta_data jsonb);
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
alter default privileges in schema public grant all on tables to anon, authenticated;
alter default privileges in schema public grant all on sequences to anon, authenticated;
alter default privileges in schema public grant execute on functions to anon, authenticated;
grant usage on schema public to anon, authenticated;

\i supabase/migrations/20261204070911_core_1_people_catalog.sql
\i supabase/migrations/20261204070941_core_2_editions_orders_images.sql
\i supabase/migrations/20261204071026_core_3_fulfilment_automation.sql
\i supabase/migrations/20261204071100_core_4_views_access.sql
\i supabase/migrations/20261204071142_licences.sql
\i supabase/migrations/20261204071225_licence_draft_templates.sql
\i supabase/migrations/20261204071424_lock_down_internal_functions.sql
\i supabase/migrations/20261204072330_accounts_and_owners.sql

-- ------------------------------------------------------------------ seed
insert into auth.users values
  ('00000000-0000-0000-0000-0000000000a1'),  -- owner
  ('00000000-0000-0000-0000-0000000000a2'),  -- studio staff
  ('00000000-0000-0000-0000-0000000000a3'),  -- artist
  ('00000000-0000-0000-0000-0000000000a4'),  -- customer one
  ('00000000-0000-0000-0000-0000000000a5');  -- customer two
insert into profiles (id, role) values
  ('00000000-0000-0000-0000-0000000000a1','owner'),
  ('00000000-0000-0000-0000-0000000000a2','studio'),
  ('00000000-0000-0000-0000-0000000000a3','artist'),
  ('00000000-0000-0000-0000-0000000000a4','customer'),
  ('00000000-0000-0000-0000-0000000000a5','customer')
on conflict (id) do update set role = excluded.role;
insert into studios (id, name, is_default) values ('00000000-0000-0000-0000-0000000000b1','Test Studio', true);
insert into studio_members values ('00000000-0000-0000-0000-0000000000b1','00000000-0000-0000-0000-0000000000a2');
insert into artists (id, user_id, display_name, slug) values
  ('00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000a3','Test Artist','test-artist');
insert into photographs (id, artist_id, slug, title, status) values
  ('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000c1','published-one','Published One','published'),
  ('00000000-0000-0000-0000-0000000000d2','00000000-0000-0000-0000-0000000000c1','draft-one','Draft One','draft');
insert into print_sizes (id, label, width_in, height_in) values ('00000000-0000-0000-0000-0000000000e1','16 x 24 in',24,16);
insert into materials (id, slug, name, price_multiplier) values
  ('00000000-0000-0000-0000-0000000000e2','lustre','Lustre',1),
  ('00000000-0000-0000-0000-0000000000e3','metal','Metal',1.5);
insert into frame_options (id, slug, name) values ('00000000-0000-0000-0000-0000000000e4','black','Black');
insert into frame_prices values ('00000000-0000-0000-0000-0000000000e4','00000000-0000-0000-0000-0000000000e1',8400);
insert into photograph_prices values ('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1',24000,true);
insert into editions (id, photograph_id, edition_size, price_tiers) values
  ('00000000-0000-0000-0000-0000000000f1','00000000-0000-0000-0000-0000000000d1',3,'[{"after_sold":1,"multiplier":1.25}]');
insert into customers (id, user_id, email, full_name) values
  ('00000000-0000-0000-0000-000000000101','00000000-0000-0000-0000-0000000000a4','one@example.com','Customer One'),
  ('00000000-0000-0000-0000-000000000102','00000000-0000-0000-0000-0000000000a5','two@example.com','Customer Two');

-- ------------------------------------------------------------------ 1. pricing and editions
do $$
declare r edition_prints; r2 edition_prints;
begin
  assert (select count(*) from edition_prints where edition_id = '00000000-0000-0000-0000-0000000000f1') = 3, 'edition prints not generated';
  assert quote_unit_price('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2') = 24000, 'base price';
  assert quote_unit_price('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e3','00000000-0000-0000-0000-0000000000e4') = 44400, 'metal + frame price';
  assert quote_unit_price('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2',null,'00000000-0000-0000-0000-0000000000f1') = 48000, 'signed price';
  r  := reserve_edition_print('00000000-0000-0000-0000-0000000000f1');
  r2 := reserve_edition_print('00000000-0000-0000-0000-0000000000f1');
  assert r.number = 1 and r2.number = 2, 'reservations should take the lowest free numbers';
  update edition_prints set status = 'available', reserved_until = null where id = r2.id;
  raise notice 'PASS 1 pricing and edition reservation';
end $$;

-- ------------------------------------------------------------------ 2. payment starts the pipeline
insert into orders (id, customer_id, ship_to, subtotal_cents, total_cents) values
  ('00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-000000000101','{"name":"Customer One","line1":"1 Main St","city":"Omaha","region":"NE","postal_code":"68102","country":"US"}',72000,72000),
  ('00000000-0000-0000-0000-000000000202','00000000-0000-0000-0000-000000000102','{"name":"Customer Two"}',24000,24000);
insert into order_items (id, order_id, photograph_id, artist_id, size_id, material_id, edition_print_id, unit_price_cents, title_snapshot) values
  ('00000000-0000-0000-0000-000000000301','00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2',null,24000,'Published One'),
  ('00000000-0000-0000-0000-000000000302','00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2',
     (select id from edition_prints where edition_id='00000000-0000-0000-0000-0000000000f1' and number=1),48000,'Published One (signed)'),
  ('00000000-0000-0000-0000-000000000303','00000000-0000-0000-0000-000000000202','00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2',null,24000,'Published One');
do $$ begin
  assert (select count(*) from licence_templates where status = 'active') = 0, 'draft wording must not be active by default';
end $$;
update licence_templates set status = 'active';
update orders set status = 'paid' where id = '00000000-0000-0000-0000-000000000201';

do $$
begin
  assert (select count(*) from print_jobs) = 2, 'two print jobs expected';
  assert (select signing_route from print_jobs where order_item_id='00000000-0000-0000-0000-000000000302') = 'artist_ships', 'signed item should follow the configured signing route';
  assert (select signing_route from print_jobs where order_item_id='00000000-0000-0000-0000-000000000301') = 'none', 'open print needs no signing';
  assert (select count(*) from image_jobs where kind='make_print_file') = 2, 'print file jobs not queued';
  assert (select status = 'sold' and owner_customer_id = '00000000-0000-0000-0000-000000000101' from edition_prints where edition_id='00000000-0000-0000-0000-0000000000f1' and number=1), 'edition print not marked sold to the buyer';
  assert (select count(*) from email_log where template='order_confirmation') = 1, 'confirmation email not queued';
  assert (select paid_at is not null and status='paid' from orders where id='00000000-0000-0000-0000-000000000201'), 'order not paid';
  assert quote_unit_price('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2',null,'00000000-0000-0000-0000-0000000000f1') = 60000, 'price tier should apply after first sale';
  raise notice 'PASS 2 payment creates jobs, files, edition sale and email';
end $$;

-- ------------------------------------------------------------------ 2b. purchase licences
do $$
declare g licence_grants; failed boolean;
begin
  assert (select count(*) from licence_grants where order_id='00000000-0000-0000-0000-000000000201') = 2, 'one licence per item expected';
  select * into g from licence_grants where order_item_id = '00000000-0000-0000-0000-000000000302';
  assert g.status = 'pending', 'licence starts pending until its document is signed';
  assert g.title like 'Signed Limited Edition%', 'signed item should use the signed edition wording';
  assert g.body like '%Edition number 1 of 3%', 'edition number not written into the licence';
  assert g.body like '%Customer One%' and g.body like '%Published One%' and g.body like '%16 x 24 in%', 'buyer and artwork not written into the licence';
  assert g.body not like '%{{%', 'unfilled placeholder left in the licence';
  assert (select title from licence_grants where order_item_id = '00000000-0000-0000-0000-000000000301') = 'Print Purchase and Use Licence', 'open print should use the open print wording';

  failed := false;
  begin update licence_grants set status = 'issued' where id = g.id; exception when others then failed := true; end;
  assert failed, 'a licence cannot be issued without its signed document';
  failed := false;
  begin update licence_grants set body = 'you may do anything' where id = g.id; exception when others then failed := true; end;
  assert failed, 'licence wording must be frozen';

  update licence_grants set status = 'issued', document_bucket = 'licences', document_path = g.id || '.pdf',
         document_sha256 = 'abc123', signed_by = 'White Light Photo Works' where id = g.id;
  update licence_grants set locked_at = now() where id = g.id;   -- harmless repeat touch
  assert (select count(*) from email_log where template = 'licence_issued') = 1, 'licence email not queued exactly once';
  assert (select issued_at is not null from licence_grants where id = g.id), 'issue time not recorded';

  failed := false;
  begin update licence_grants set document_path = 'other.pdf' where id = g.id; exception when others then failed := true; end;
  assert failed, 'an issued document cannot be swapped';
  failed := false;
  begin delete from licence_grants where id = g.id; exception when others then failed := true; end;
  assert failed, 'licences cannot be deleted';
  failed := false;
  begin update licence_templates set body = 'new words' where key = 'open_print'; exception when others then failed := true; end;
  assert failed, 'a template in use cannot be edited';
  failed := false;
  begin update licence_grants set status = 'revoked' where id = g.id; exception when others then failed := true; end;
  assert failed, 'revoking needs a reason';
  raise notice 'PASS 2b each item gets a frozen, signed licence and the buyer is emailed once';
end $$;

-- ------------------------------------------------------------------ 3. studio login
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a2', true);
do $$
declare j1 uuid; j2 uuid; failed boolean;
begin
  assert (select count(*) from studio_queue()) = 2, 'studio should see its two jobs';
  assert (select count(*) from customers) = 0, 'studio must not see customers';
  assert (select count(*) from orders) = 0, 'studio must not see orders';
  assert (select count(*) from addresses) = 0, 'studio must not see addresses';
  assert (select count(*) from image_jobs) = 0, 'studio must not see the image queue';
  assert (select count(*) from licence_grants) = 0, 'studio must not see licences';
  select id into j1 from print_jobs where signing_route = 'none';
  select id into j2 from print_jobs where signing_route <> 'none';

  failed := false;
  begin update print_jobs set status = 'printing' where id = j1; exception when others then failed := true; end;
  assert failed, 'skipping a step must be refused';

  update print_jobs set status = 'accepted' where id = j1;
  update print_jobs set status = 'printing' where id = j1;
  update print_jobs set status = 'printed'  where id = j1;
  update print_jobs set status = 'packed'   where id = j1;

  update print_jobs set status = 'accepted' where id = j2;
  update print_jobs set status = 'printing' where id = j2;
  update print_jobs set status = 'printed'  where id = j2;
  failed := false;
  begin update print_jobs set status = 'packed' where id = j2; exception when others then failed := true; end;
  assert failed, 'a signed original cannot be packed before signing';
  update print_jobs set status = 'awaiting_signature' where id = j2;
  failed := false;
  begin update print_jobs set status = 'signed' where id = j2; exception when others then failed := true; end;
  assert failed, 'the studio cannot sign for the artist';
  failed := false;
  begin update print_jobs set status = 'shipped' where id = j1; exception when others then failed := true; end;
  assert failed, 'the studio cannot mark shipped by hand';
  failed := false;
  begin update profiles set role = 'owner' where id = auth.uid(); exception when others then failed := true; end;
  assert failed, 'a studio user must not be able to promote itself';
  failed := false;
  begin perform claim_image_job(); exception when insufficient_privilege then failed := true; end;
  assert failed, 'image queue is server only';
  raise notice 'PASS 3 studio sees only its jobs and can only take allowed steps';
end $$;
commit;

do $$ begin
  assert (select status from orders where id='00000000-0000-0000-0000-000000000201') = 'in_production', 'order should be in production';
end $$;

-- ------------------------------------------------------------------ 4. artist signs
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3', true);
do $$
declare j2 uuid;
begin
  assert (select count(*) from print_jobs) = 2, 'artist sees jobs for own work';
  assert (select count(*) from customers) = 0, 'artist must not see customers';
  assert (select count(*) from photographs) = 2, 'artist sees own draft and published work';
  select id into j2 from print_jobs where signing_route <> 'none';
  update print_jobs set status = 'signed' where id = j2;
  update print_jobs set status = 'packed' where id = j2;
  raise notice 'PASS 4 artist signs and packs own signed original';
end $$;
commit;

-- ------------------------------------------------------------------ 5. labels, tracking, emails, order status
insert into shipments (id, order_id, studio_id, tracking_number, provider, provider_shipment_id) values
  ('00000000-0000-0000-0000-000000000401','00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-0000000000b1','1Z-TEST-1','shippo','s1'),
  ('00000000-0000-0000-0000-000000000402','00000000-0000-0000-0000-000000000201',null,'1Z-TEST-2','shippo','s2');
update shipments set leg = 'artist_to_customer' where id = '00000000-0000-0000-0000-000000000402';
insert into shipment_jobs select '00000000-0000-0000-0000-000000000401', id from print_jobs where signing_route = 'none';
insert into shipment_jobs select '00000000-0000-0000-0000-000000000402', id from print_jobs where signing_route <> 'none';

update shipments set status = 'in_transit' where id = '00000000-0000-0000-0000-000000000401';
do $$ begin
  assert (select status from print_jobs where signing_route='none') = 'shipped', 'carrier scan should mark the job shipped';
  assert (select status from orders where id='00000000-0000-0000-0000-000000000201') = 'partially_shipped', 'order should be partially shipped';
  assert (select count(*) from email_log where template='order_shipped') = 1, 'shipped email not queued';
end $$;
update shipments set status = 'in_transit' where id = '00000000-0000-0000-0000-000000000401';  -- duplicate webhook
update shipments set status = 'in_transit' where id = '00000000-0000-0000-0000-000000000402';
do $$ begin
  assert (select status from orders where id='00000000-0000-0000-0000-000000000201') = 'shipped', 'order should be shipped';
  assert (select count(*) from email_log where template='order_shipped') = 2, 'one shipped email per shipment, no duplicates';
end $$;
update shipments set status = 'delivered' where order_id = '00000000-0000-0000-0000-000000000201';
do $$ begin
  assert (select status from orders where id='00000000-0000-0000-0000-000000000201') = 'delivered', 'order should be delivered';
  assert (select count(*) from order_events where order_id='00000000-0000-0000-0000-000000000201') >= 10, 'order history should be recorded';
  raise notice 'PASS 5 tracking updates drive job status, order status and emails';
end $$;

-- ------------------------------------------------------------------ 6. customer login
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4', true);
do $$
declare failed boolean;
begin
  assert (select count(*) from orders) = 1, 'customer sees only own order';
  assert (select count(*) from order_items) = 2, 'customer sees only own items';
  assert (select count(*) from shipments) = 2, 'customer sees own shipments';
  assert (select count(*) from customers) = 1, 'customer sees only own record';
  assert (select count(*) from edition_prints) = 1, 'collector sees the edition print they own';
  assert (select count(*) from print_jobs) = 0, 'customer does not see studio jobs';
  assert (select count(*) from licence_grants) = 2, 'customer sees own licences in their account';
  begin update licence_grants set body = 'x'; exception when others then null; end;
  assert (select count(*) from licence_grants where body = 'x') = 0, 'customer cannot change a licence';
  insert into issues (order_id, customer_id, kind, description)
  values ('00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-000000000101','damaged','Corner crushed in transit');
  failed := false;
  begin
    insert into issues (order_id, customer_id, kind, description, refund_cents)
    values ('00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-000000000101','damaged','x',99999);
  exception when others then failed := true; end;
  assert failed, 'a customer cannot award a refund';
  failed := false;
  begin
    insert into issues (order_id, customer_id, kind, description)
    values ('00000000-0000-0000-0000-000000000202','00000000-0000-0000-0000-000000000101','damaged','not mine');
  exception when others then failed := true; end;
  assert failed, 'a customer cannot open an issue on another order';
  update orders set status = 'refunded' where id = '00000000-0000-0000-0000-000000000201';
  assert (select status from orders where id = '00000000-0000-0000-0000-000000000201') = 'delivered', 'a customer cannot change an order';
  raise notice 'PASS 6 customer sees only own data and can open an issue';
end $$;
commit;

-- ------------------------------------------------------------------ 7. anonymous visitor
begin;
set local role anon;
select set_config('request.jwt.claim.sub','', true);
do $$
begin
  assert (select count(*) from photographs) = 1, 'visitors see published work only';
  assert (select count(*) from customers) = 0, 'visitors see no customers';
  assert (select count(*) from orders) = 0, 'visitors see no orders';
  assert (select count(*) from edition_prints) = 0, 'visitors do not see who owns what';
  assert (select sold = 1 and available = 2 from edition_availability()), 'public edition counts wrong';
  assert (select count(*) from settings) = 0, 'visitors see no settings';
  assert (select count(*) from licence_templates) = 2, 'visitors can read the terms on offer before buying';
  assert (select count(*) from licence_grants) = 0, 'visitors see no licences';
  raise notice 'PASS 7 anonymous visitor sees the published catalog and nothing private';
end $$;
commit;

-- ------------------------------------------------------------------ 8. owner
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1', true);
do $$
begin
  assert (select count(*) from orders) = 2, 'owner sees all orders';
  assert (select count(*) from customers) = 2, 'owner sees all customers';
  update photograph_prices set base_price_cents = 26000 where photograph_id = '00000000-0000-0000-0000-0000000000d1';
  assert quote_unit_price('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2') = 26000, 'owner price change should take effect';
  update settings set value = '"artist_at_studio"' where key = 'signed_original_route';
  raise notice 'PASS 8 owner sees everything, sets prices and changes the signing route';
end $$;
commit;

-- ------------------------------------------------------------------ 9. accounts and owner list
insert into owner_invites (email) values ('Boss@Example.com');
insert into customers (id, email) values ('00000000-0000-0000-0000-000000000103','guest@example.com');
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a6','boss@example.com'),
  ('00000000-0000-0000-0000-0000000000a7','guest@example.com'),
  ('00000000-0000-0000-0000-0000000000a8','nobody@example.com');
do $$ begin
  assert (select count(*) from profiles where id in ('00000000-0000-0000-0000-0000000000a6','00000000-0000-0000-0000-0000000000a7','00000000-0000-0000-0000-0000000000a8') and role = 'customer') = 3, 'every new account starts as a customer';
  assert (select user_id is null from customers where email = 'guest@example.com'), 'unconfirmed email must not claim guest orders';
end $$;
update auth.users set email_confirmed_at = now() where id in ('00000000-0000-0000-0000-0000000000a6','00000000-0000-0000-0000-0000000000a7','00000000-0000-0000-0000-0000000000a8');
do $$ begin
  assert (select role from profiles where id = '00000000-0000-0000-0000-0000000000a6') = 'owner', 'invited email becomes owner once confirmed';
  assert (select role from profiles where id = '00000000-0000-0000-0000-0000000000a8') = 'customer', 'uninvited email stays a customer';
  assert (select user_id from customers where email = 'guest@example.com') = '00000000-0000-0000-0000-0000000000a7', 'guest orders link to the confirmed account';
  raise notice 'PASS 9 accounts start as customers; invited owners are promoted only after confirming their email';
end $$;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a8', true);
do $$ begin
  assert my_role() = 'customer', 'my_role should report customer';
  assert (select count(*) from owner_invites) = 0, 'the owner list is private';
end $$;
commit;

\echo ALL SMOKE TESTS PASSED
