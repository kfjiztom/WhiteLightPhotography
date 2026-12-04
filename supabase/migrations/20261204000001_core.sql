-- White Light Photo Works: core schema
-- Catalog, image provenance, editions, customers, orders, studio fulfilment,
-- shipping, issues and email log. Access is enforced with row level security.

create extension if not exists pgcrypto;
create extension if not exists citext;

-- ---------------------------------------------------------------- enums
create type app_role          as enum ('owner','artist','studio','customer');
create type photo_status      as enum ('draft','published','archived');
create type asset_kind        as enum ('master','preview','print_file');
create type wm_scope          as enum ('artist','order');
create type image_job_kind    as enum ('make_preview','sign_master','make_print_file','verify');
create type job_status        as enum ('queued','running','done','failed');
create type edition_status    as enum ('open','sold_out','closed');
create type edition_print_status as enum ('available','reserved','sold','artist_proof');
create type order_status      as enum ('pending_payment','paid','in_production','partially_shipped','shipped','delivered','cancelled','refunded');
create type signing_route     as enum ('none','artist_ships','artist_at_studio','presigned_stock');
create type print_job_status  as enum ('queued','accepted','printing','printed','awaiting_signature','signed','packed','shipped','on_hold','cancelled');
create type shipment_leg      as enum ('studio_to_customer','studio_to_artist','artist_to_customer');
create type shipment_status   as enum ('label_created','in_transit','out_for_delivery','delivered','exception','returned','voided');
create type issue_kind        as enum ('damaged','lost','wrong_item','print_quality','other');
create type issue_status      as enum ('open','awaiting_customer','approved_reprint','approved_refund','resolved','rejected');
create type email_status      as enum ('queued','sent','failed','bounced');

-- ---------------------------------------------------------------- people
create table profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  role        app_role not null default 'customer',
  full_name   text,
  phone       text,
  created_at  timestamptz not null default now()
);

create table studios (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  city        text,
  region      text,
  ship_from   jsonb,                       -- return address used on labels
  is_default  boolean not null default false,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);
create unique index studios_one_default on studios (is_default) where is_default;

create table studio_members (
  studio_id   uuid not null references studios(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (studio_id, user_id)
);

create table artists (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid unique references auth.users(id) on delete set null,
  display_name  text not null,
  slug          text not null unique,
  bio           text,
  share_bps     integer not null default 10000 check (share_bps between 0 and 10000),
  created_at    timestamptz not null default now()
);

create table settings (
  key         text primary key,
  value       jsonb not null,
  updated_at  timestamptz not null default now()
);
-- How signed originals travel. Change the value, no code change needed.
insert into settings (key, value) values ('signed_original_route', '"artist_ships"');

-- ---------------------------------------------------------------- helpers
create function is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'owner');
$$;

create function my_studio_ids() returns setof uuid
language sql stable security definer set search_path = public as $$
  select studio_id from studio_members where user_id = auth.uid();
$$;

create function my_artist_ids() returns setof uuid
language sql stable security definer set search_path = public as $$
  select id from artists where user_id = auth.uid();
$$;

-- Nobody but an owner (or the server) may change a role.
create function guard_profile_role() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.role is distinct from old.role and auth.uid() is not null and not is_owner() then
    raise exception 'only an owner can change a role';
  end if;
  return new;
end $$;
create trigger profiles_guard_role before update on profiles
  for each row execute function guard_profile_role();

-- ---------------------------------------------------------------- catalog
create table sections (
  id        uuid primary key default gen_random_uuid(),
  slug      text not null unique,
  name      text not null,
  sort      integer not null default 0,
  is_mature boolean not null default false
);

create table collections (
  id          uuid primary key default gen_random_uuid(),
  slug        text not null unique,
  name        text not null,
  kind        text not null default 'region' check (kind in ('region','shoot','series')),
  description text
);

create table photographs (
  id            uuid primary key default gen_random_uuid(),
  artist_id     uuid not null references artists(id),
  slug          text not null unique,
  title         text not null,
  story         text,
  location      text,
  taken_on      date,
  orientation   text check (orientation in ('landscape','portrait','square','panoramic')),
  is_bw         boolean not null default false,
  is_mature     boolean not null default false,
  status        photo_status not null default 'draft',
  created_at    timestamptz not null default now(),
  published_at  timestamptz
);
create index photographs_artist on photographs (artist_id);

create table photograph_sections (
  photograph_id uuid not null references photographs(id) on delete cascade,
  section_id    uuid not null references sections(id) on delete cascade,
  primary key (photograph_id, section_id)
);

create table photograph_collections (
  photograph_id uuid not null references photographs(id) on delete cascade,
  collection_id uuid not null references collections(id) on delete cascade,
  primary key (photograph_id, collection_id)
);

-- ---------------------------------------------------------------- options and prices
create table print_sizes (
  id        uuid primary key default gen_random_uuid(),
  label     text not null unique,
  width_in  numeric(6,2) not null,
  height_in numeric(6,2) not null,
  sort      integer not null default 0,
  active    boolean not null default true
);

create table materials (
  id               uuid primary key default gen_random_uuid(),
  slug             text not null unique,
  name             text not null,
  price_multiplier numeric(6,3) not null default 1 check (price_multiplier > 0),
  active           boolean not null default true
);

create table frame_options (
  id     uuid primary key default gen_random_uuid(),
  slug   text not null unique,
  name   text not null,
  active boolean not null default true
);

create table frame_prices (
  frame_id    uuid not null references frame_options(id) on delete cascade,
  size_id     uuid not null references print_sizes(id) on delete cascade,
  price_cents integer not null check (price_cents >= 0),
  primary key (frame_id, size_id)
);

-- The owner sets one base price per photograph and size.
create table photograph_prices (
  photograph_id    uuid not null references photographs(id) on delete cascade,
  size_id          uuid not null references print_sizes(id),
  base_price_cents integer not null check (base_price_cents >= 0),
  active           boolean not null default true,
  primary key (photograph_id, size_id)
);

-- ---------------------------------------------------------------- editions
create table editions (
  id                uuid primary key default gen_random_uuid(),
  photograph_id     uuid not null references photographs(id),
  name              text not null default 'Signed edition',
  edition_size      integer not null check (edition_size between 1 and 2000),
  signed_multiplier numeric(6,3) not null default 2 check (signed_multiplier > 0),
  -- e.g. [{"after_sold":100,"multiplier":1.25}] raises the price as the edition sells
  price_tiers       jsonb not null default '[]',
  status            edition_status not null default 'open',
  created_at        timestamptz not null default now()
);
create index editions_photo on editions (photograph_id);

create table customers (
  id                  uuid primary key default gen_random_uuid(),
  user_id             uuid unique references auth.users(id) on delete set null,
  email               citext not null unique,
  full_name           text,
  phone               text,
  marketing_opt_in    boolean not null default false,
  stripe_customer_id  text unique,
  created_at          timestamptz not null default now()
);

create table edition_prints (
  id                uuid primary key default gen_random_uuid(),
  edition_id        uuid not null references editions(id) on delete cascade,
  number            integer not null check (number > 0),
  status            edition_print_status not null default 'available',
  reserved_until    timestamptz,
  owner_customer_id uuid references customers(id),
  certificate_path  text,
  sold_at           timestamptz,
  unique (edition_id, number)
);

create function fill_edition_prints() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into edition_prints (edition_id, number)
  select new.id, g from generate_series(1, new.edition_size) g;
  return new;
end $$;
create trigger editions_fill after insert on editions
  for each row execute function fill_edition_prints();

-- Hold the lowest free number for a checkout. Safe under concurrent buyers.
create function reserve_edition_print(p_edition uuid, p_minutes integer default 20)
returns edition_prints
language plpgsql security definer set search_path = public as $$
declare r edition_prints;
begin
  update edition_prints set status = 'available', reserved_until = null
   where edition_id = p_edition and status = 'reserved' and reserved_until < now();

  select * into r from edition_prints
   where edition_id = p_edition and status = 'available'
   order by number
   for update skip locked
   limit 1;

  if not found then
    raise exception 'edition is sold out' using errcode = 'P0002';
  end if;

  update edition_prints
     set status = 'reserved', reserved_until = now() + make_interval(mins => p_minutes)
   where id = r.id
   returning * into r;
  return r;
end $$;

-- ---------------------------------------------------------------- customers (cont.)
create table addresses (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid not null references customers(id) on delete cascade,
  label       text,
  name        text not null,
  line1       text not null,
  line2       text,
  city        text not null,
  region      text,
  postal_code text not null,
  country     char(2) not null default 'US',
  is_default  boolean not null default false
);
create index addresses_customer on addresses (customer_id);

create table customer_notes (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid not null references customers(id) on delete cascade,
  author_id   uuid references auth.users(id),
  body        text not null,
  created_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------- orders
create sequence order_number_seq start 1001;

create table orders (
  id                          uuid primary key default gen_random_uuid(),
  order_number                text not null unique default ('WL-' || nextval('order_number_seq')),
  customer_id                 uuid not null references customers(id),
  status                      order_status not null default 'pending_payment',
  currency                    char(3) not null default 'usd',
  subtotal_cents              integer not null default 0,
  shipping_cents              integer not null default 0,
  tax_cents                   integer not null default 0,
  total_cents                 integer not null default 0,
  stripe_checkout_session_id  text unique,
  stripe_payment_intent_id    text unique,
  ship_to                     jsonb not null,
  adult_confirmed             boolean not null default false,
  created_at                  timestamptz not null default now(),
  paid_at                     timestamptz
);
create index orders_customer on orders (customer_id);
create index orders_status on orders (status);

create table order_items (
  id                uuid primary key default gen_random_uuid(),
  order_id          uuid not null references orders(id) on delete cascade,
  photograph_id     uuid not null references photographs(id),
  artist_id         uuid not null references artists(id),
  size_id           uuid not null references print_sizes(id),
  material_id       uuid not null references materials(id),
  frame_id          uuid references frame_options(id),
  edition_print_id  uuid unique references edition_prints(id),
  quantity          integer not null default 1 check (quantity > 0),
  unit_price_cents  integer not null check (unit_price_cents >= 0),
  title_snapshot    text not null,
  options_snapshot  jsonb not null default '{}',
  check (edition_print_id is null or quantity = 1)
);
create index order_items_order on order_items (order_id);
create index order_items_artist on order_items (artist_id);

-- Append-only history of everything that happens to an order.
create table order_events (
  id         bigint generated always as identity primary key,
  order_id   uuid not null references orders(id) on delete cascade,
  at         timestamptz not null default now(),
  actor_id   uuid,
  type       text not null,
  data       jsonb not null default '{}'
);
create index order_events_order on order_events (order_id, at);

-- ---------------------------------------------------------------- images and provenance
create table image_assets (
  id             uuid primary key default gen_random_uuid(),
  photograph_id  uuid not null references photographs(id) on delete cascade,
  kind           asset_kind not null,
  bucket         text not null,
  path           text not null,
  sha256         text,
  width          integer,
  height         integer,
  bytes          bigint,
  order_item_id  uuid references order_items(id) on delete set null,  -- print files are made per order
  created_at     timestamptz not null default now(),
  unique (bucket, path),
  check (kind = 'print_file' or order_item_id is null)
);
create index image_assets_photo on image_assets (photograph_id, kind);

-- Layer 1: signed provenance record (C2PA Content Credentials).
create table asset_credentials (
  asset_id           uuid primary key references image_assets(id) on delete cascade,
  standard           text not null default 'c2pa',
  manifest_path      text,
  signer_fingerprint text not null,
  claim_generator    text,
  signed_at          timestamptz not null default now()
);

-- Layer 2: invisible watermark woven into the pixels.
-- 'artist' marks identify the photographer; 'order' marks identify one sale.
create table asset_watermarks (
  id             uuid primary key default gen_random_uuid(),
  asset_id       uuid not null references image_assets(id) on delete cascade,
  scope          wm_scope not null,
  algorithm      text not null,
  payload        text not null unique,
  order_item_id  uuid references order_items(id) on delete set null,
  embedded_at    timestamptz not null default now(),
  check ((scope = 'order') = (order_item_id is not null))
);

-- Work queue for the image worker (previews, signing, per-order print files).
create table image_jobs (
  id               uuid primary key default gen_random_uuid(),
  kind             image_job_kind not null,
  photograph_id    uuid references photographs(id) on delete cascade,
  source_asset_id  uuid references image_assets(id) on delete cascade,
  order_item_id    uuid references order_items(id) on delete cascade,
  status           job_status not null default 'queued',
  attempts         integer not null default 0,
  last_error       text,
  locked_at        timestamptz,
  created_at       timestamptz not null default now(),
  finished_at      timestamptz
);
create index image_jobs_queue on image_jobs (status, created_at);

create function claim_image_job() returns image_jobs
language plpgsql security definer set search_path = public as $$
declare j image_jobs;
begin
  update image_jobs set status = 'running', locked_at = now(), attempts = attempts + 1
   where id = (select id from image_jobs
                where status = 'queued'
                   or (status = 'running' and locked_at < now() - interval '15 minutes')
                order by created_at
                for update skip locked
                limit 1)
  returning * into j;
  return j;
end $$;

-- ---------------------------------------------------------------- studio fulfilment
create table print_jobs (
  id             uuid primary key default gen_random_uuid(),
  order_item_id  uuid not null references order_items(id) on delete cascade,
  studio_id      uuid not null references studios(id),
  status         print_job_status not null default 'queued',
  signing_route  signing_route not null default 'none',
  print_asset_id uuid references image_assets(id),
  due_by         date,
  studio_notes   text,
  reprint_of     uuid references print_jobs(id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index print_jobs_studio on print_jobs (studio_id, status);
create index print_jobs_item on print_jobs (order_item_id);

create table shipments (
  id                    uuid primary key default gen_random_uuid(),
  order_id              uuid not null references orders(id) on delete cascade,
  studio_id             uuid references studios(id),
  leg                   shipment_leg not null default 'studio_to_customer',
  status                shipment_status not null default 'label_created',
  carrier               text,
  service               text,
  tracking_number       text,
  tracking_url          text,
  label_bucket          text,
  label_path            text,
  provider              text,            -- e.g. shippo, easypost
  provider_shipment_id  text,
  cost_cents            integer,
  created_at            timestamptz not null default now(),
  shipped_at            timestamptz,
  delivered_at          timestamptz,
  unique (provider, provider_shipment_id)
);
create index shipments_order on shipments (order_id);
create index shipments_tracking on shipments (tracking_number);

create table shipment_jobs (
  shipment_id  uuid not null references shipments(id) on delete cascade,
  print_job_id uuid not null references print_jobs(id) on delete cascade,
  primary key (shipment_id, print_job_id)
);

create table tracking_events (
  id           bigint generated always as identity primary key,
  shipment_id  uuid not null references shipments(id) on delete cascade,
  status       shipment_status not null,
  description  text,
  location     text,
  occurred_at  timestamptz not null,
  raw          jsonb
);
create index tracking_events_shipment on tracking_events (shipment_id, occurred_at);

-- ---------------------------------------------------------------- issues and email
create table issues (
  id              uuid primary key default gen_random_uuid(),
  order_id        uuid not null references orders(id) on delete cascade,
  order_item_id   uuid references order_items(id) on delete set null,
  customer_id     uuid not null references customers(id),
  kind            issue_kind not null,
  status          issue_status not null default 'open',
  description     text not null,
  resolution      text,
  refund_cents    integer,
  reprint_job_id  uuid references print_jobs(id),
  created_at      timestamptz not null default now(),
  resolved_at     timestamptz
);
create index issues_order on issues (order_id);

create table issue_attachments (
  id         uuid primary key default gen_random_uuid(),
  issue_id   uuid not null references issues(id) on delete cascade,
  bucket     text not null,
  path       text not null,
  created_at timestamptz not null default now()
);

create table email_log (
  id                   uuid primary key default gen_random_uuid(),
  customer_id          uuid references customers(id) on delete set null,
  order_id             uuid references orders(id) on delete cascade,
  template             text not null,
  dedupe_key           text not null default '',
  to_email             citext not null,
  status               email_status not null default 'queued',
  provider_message_id  text,
  error                text,
  created_at           timestamptz not null default now(),
  sent_at              timestamptz,
  unique (order_id, template, dedupe_key)      -- one of each email per order
);

-- ---------------------------------------------------------------- pricing
-- The server calls this at checkout. Prices are never trusted from the browser.
create function quote_unit_price(p_photo uuid, p_size uuid, p_material uuid,
                                 p_frame uuid default null, p_edition uuid default null)
returns integer
language plpgsql stable security definer set search_path = public as $$
declare
  v_base   integer;
  v_mult   numeric;
  v_frame  integer := 0;
  v_signed numeric := 1;
  v_tier   numeric := 1;
  v_tiers  jsonb;
  v_sold   integer;
  t        jsonb;
begin
  select base_price_cents into v_base from photograph_prices
   where photograph_id = p_photo and size_id = p_size and active;
  if v_base is null then raise exception 'this size is not offered for this photograph'; end if;

  select price_multiplier into v_mult from materials where id = p_material and active;
  if v_mult is null then raise exception 'this material is not available'; end if;

  if p_frame is not null then
    select fp.price_cents into v_frame from frame_prices fp
      join frame_options f on f.id = fp.frame_id and f.active
     where fp.frame_id = p_frame and fp.size_id = p_size;
    if v_frame is null then raise exception 'this frame is not available in this size'; end if;
  end if;

  if p_edition is not null then
    select signed_multiplier, price_tiers into v_signed, v_tiers from editions
     where id = p_edition and photograph_id = p_photo and status = 'open';
    if v_signed is null then raise exception 'this edition is not open'; end if;
    select count(*) into v_sold from edition_prints where edition_id = p_edition and status = 'sold';
    for t in select * from jsonb_array_elements(v_tiers) loop
      if v_sold >= (t->>'after_sold')::integer then
        v_tier := greatest(v_tier, (t->>'multiplier')::numeric);
      end if;
    end loop;
  end if;

  return round((v_base * v_mult + v_frame) * v_signed * v_tier)::integer;
end $$;

-- ---------------------------------------------------------------- automation
create function log_order_event(p_order uuid, p_type text, p_data jsonb default '{}')
returns void
language sql security definer set search_path = public as $$
  insert into order_events (order_id, actor_id, type, data) values (p_order, auth.uid(), p_type, p_data);
$$;

-- When Stripe confirms payment the server sets status = 'paid'. Everything else follows.
create function on_order_paid() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_studio uuid;
  v_route  signing_route;
  v_email  citext;
  it       order_items;
begin
  if not (new.status = 'paid' and old.status = 'pending_payment') then
    return new;
  end if;

  select id into v_studio from studios where is_default and active;
  if v_studio is null then raise exception 'no default studio is configured'; end if;
  select (value #>> '{}')::signing_route into v_route from settings where key = 'signed_original_route';

  for it in select * from order_items where order_id = new.id loop
    insert into print_jobs (order_item_id, studio_id, signing_route)
    values (it.id, v_studio, case when it.edition_print_id is null then 'none' else coalesce(v_route, 'artist_ships') end);

    insert into image_jobs (kind, photograph_id, order_item_id)
    values ('make_print_file', it.photograph_id, it.id);

    if it.edition_print_id is not null then
      update edition_prints
         set status = 'sold', reserved_until = null, owner_customer_id = new.customer_id, sold_at = now()
       where id = it.edition_print_id;
    end if;
  end loop;

  update editions e set status = 'sold_out'
   where e.status = 'open'
     and e.id in (select ep.edition_id from edition_prints ep
                   join order_items oi on oi.edition_print_id = ep.id where oi.order_id = new.id)
     and not exists (select 1 from edition_prints ep
                      where ep.edition_id = e.id and ep.status in ('available','reserved'));

  select email into v_email from customers where id = new.customer_id;
  insert into email_log (customer_id, order_id, template, to_email)
  values (new.customer_id, new.id, 'order_confirmation', v_email)
  on conflict do nothing;

  new.paid_at := coalesce(new.paid_at, now());
  perform log_order_event(new.id, 'order_paid', jsonb_build_object('total_cents', new.total_cents));
  return new;
end $$;
create trigger orders_paid before update of status on orders
  for each row execute function on_order_paid();

-- Who may move a print job from one step to the next.
create function guard_print_job() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_owner  boolean := is_owner();
  v_studio boolean := new.studio_id in (select my_studio_ids());
  v_artist boolean := exists (select 1 from order_items oi
                               where oi.id = new.order_item_id and oi.artist_id in (select my_artist_ids()));
  v_order  uuid;
  ok       boolean := false;
begin
  new.updated_at := now();
  if new.status is not distinct from old.status then
    if auth.uid() is not null and not v_owner
       and (new.studio_id, new.order_item_id, new.signing_route, new.print_asset_id, new.reprint_of)
           is distinct from (old.studio_id, old.order_item_id, old.signing_route, old.print_asset_id, old.reprint_of) then
      raise exception 'only an owner can reassign a print job';
    end if;
    return new;
  end if;

  if auth.uid() is null then
    ok := true;                                           -- trusted server code
  elsif old.status in ('shipped','cancelled') then
    ok := false;
  elsif new.status in ('on_hold','cancelled') or old.status = 'on_hold' then
    ok := v_owner;
  elsif (old.status, new.status) in (('queued','accepted'),('accepted','printing'),('printing','printed')) then
    ok := v_owner or v_studio;
  elsif old.status = 'printed' and new.status = 'packed' then
    ok := (v_owner or v_studio) and new.signing_route = 'none';
  elsif old.status = 'printed' and new.status = 'awaiting_signature' then
    ok := (v_owner or v_studio) and new.signing_route <> 'none';
  elsif old.status = 'awaiting_signature' and new.status = 'signed' then
    ok := v_owner or v_artist;
  elsif old.status = 'signed' and new.status = 'packed' then
    ok := v_owner
       or (v_artist and new.signing_route = 'artist_ships')
       or (v_studio and new.signing_route in ('artist_at_studio','presigned_stock'));
  elsif old.status = 'packed' and new.status = 'shipped' then
    ok := v_owner;                                        -- normally set by the carrier scan
  end if;

  if not ok then
    raise exception 'print job cannot move from % to % for this user', old.status, new.status;
  end if;

  select order_id into v_order from order_items where id = new.order_item_id;
  perform log_order_event(v_order, 'print_job_' || new.status::text,
                          jsonb_build_object('print_job_id', new.id, 'from', old.status));
  return new;
end $$;
create trigger print_jobs_guard before update on print_jobs
  for each row execute function guard_print_job();

-- Keep the order's own status in step with its jobs and shipments.
create function refresh_order_status(p_order uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_status order_status;
  v_total integer; v_shipped integer; v_started integer; v_legs integer; v_delivered integer;
  v_new order_status;
begin
  select status into v_status from orders where id = p_order for update;
  if v_status in ('pending_payment','cancelled','refunded') then return; end if;

  select count(*) filter (where pj.status <> 'cancelled'),
         count(*) filter (where pj.status = 'shipped'),
         count(*) filter (where pj.status not in ('queued','cancelled','on_hold'))
    into v_total, v_shipped, v_started
    from print_jobs pj join order_items oi on oi.id = pj.order_item_id
   where oi.order_id = p_order and pj.reprint_of is null;

  select count(*) filter (where status <> 'voided'), count(*) filter (where status = 'delivered')
    into v_legs, v_delivered
    from shipments where order_id = p_order and leg in ('studio_to_customer','artist_to_customer');

  v_new := case
    when v_total > 0 and v_shipped = v_total and v_legs > 0 and v_delivered = v_legs then 'delivered'
    when v_total > 0 and v_shipped = v_total then 'shipped'
    when v_shipped > 0 then 'partially_shipped'
    when v_started > 0 then 'in_production'
    else 'paid' end;

  if v_new <> v_status then
    update orders set status = v_new where id = p_order;
    perform log_order_event(p_order, 'order_' || v_new::text);
  end if;
end $$;

create function print_jobs_after() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform refresh_order_status((select order_id from order_items where id = new.order_item_id));
  return null;
end $$;
create trigger print_jobs_rollup after insert or update of status on print_jobs
  for each row execute function print_jobs_after();

-- A carrier update moves the jobs and queues the customer email, once.
create function shipments_after() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_customer uuid; v_email citext; v_tpl text;
begin
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then return null; end if;

  if new.status in ('in_transit','out_for_delivery','delivered') and new.leg <> 'studio_to_artist' then
    update print_jobs set status = 'shipped'
     where status = 'packed' and id in (select print_job_id from shipment_jobs where shipment_id = new.id);
  end if;

  if new.leg <> 'studio_to_artist' then
    v_tpl := case new.status when 'in_transit' then 'order_shipped'
                             when 'delivered' then 'order_delivered'
                             when 'exception' then 'delivery_problem' end;
    if v_tpl is not null then
      select c.id, c.email into v_customer, v_email
        from orders o join customers c on c.id = o.customer_id where o.id = new.order_id;
      insert into email_log (customer_id, order_id, template, dedupe_key, to_email)
      values (v_customer, new.order_id, v_tpl, new.id::text, v_email)
      on conflict do nothing;
    end if;
  end if;

  perform log_order_event(new.order_id, 'shipment_' || new.status::text,
                          jsonb_build_object('shipment_id', new.id, 'tracking', new.tracking_number));
  perform refresh_order_status(new.order_id);
  return null;
end $$;
create trigger shipments_rollup after insert or update of status on shipments
  for each row execute function shipments_after();

-- ---------------------------------------------------------------- studio and public views
-- What a studio sees. No customer name, email, address or price:
-- the system buys the label, so the studio never needs them.
create function studio_queue()
returns table (
  print_job_id uuid, status print_job_status, signing_route signing_route, order_number text,
  title text, size_label text, material text, frame text, quantity integer,
  edition_number integer, edition_size integer, due_by date, studio_notes text,
  print_bucket text, print_path text, label_bucket text, label_path text, tracking_number text,
  created_at timestamptz
)
language sql stable security definer set search_path = public as $$
  select pj.id, pj.status, pj.signing_route, o.order_number,
         oi.title_snapshot, ps.label, m.name, f.name, oi.quantity,
         ep.number, e.edition_size, pj.due_by, pj.studio_notes,
         ia.bucket, ia.path, sh.label_bucket, sh.label_path, sh.tracking_number,
         pj.created_at
    from print_jobs pj
    join order_items oi on oi.id = pj.order_item_id
    join orders o       on o.id = oi.order_id
    join print_sizes ps on ps.id = oi.size_id
    join materials m    on m.id = oi.material_id
    left join frame_options f  on f.id = oi.frame_id
    left join edition_prints ep on ep.id = oi.edition_print_id
    left join editions e        on e.id = ep.edition_id
    left join image_assets ia   on ia.id = pj.print_asset_id
    left join lateral (
      select s.label_bucket, s.label_path, s.tracking_number
        from shipment_jobs sj join shipments s on s.id = sj.shipment_id
       where sj.print_job_id = pj.id and s.status <> 'voided'
       order by s.created_at desc limit 1) sh on true
   where pj.studio_id in (select my_studio_ids()) or is_owner()
   order by pj.created_at;
$$;

-- Public "12 of 200 left" counts without exposing who owns what.
create view edition_availability as
  select e.id as edition_id, e.photograph_id, e.edition_size, e.status,
         count(*) filter (where ep.status = 'sold')      as sold,
         count(*) filter (where ep.status = 'available') as available
    from editions e join edition_prints ep on ep.edition_id = e.id
   group by e.id;

-- ---------------------------------------------------------------- row level security
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- owners can do everything
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('create policy owner_all on public.%I for all using (is_owner()) with check (is_owner())', t);
  end loop;
end $$;

-- people
create policy self_read   on profiles for select using (id = auth.uid());
create policy self_update on profiles for update using (id = auth.uid()) with check (id = auth.uid());
create policy member_read on studios for select using (id in (select my_studio_ids()));
create policy member_read on studio_members for select using (user_id = auth.uid());
create policy public_read on artists for select using (true);

-- catalog: anyone can read what is published
create policy public_read on sections       for select using (true);
create policy public_read on collections    for select using (true);
create policy public_read on print_sizes    for select using (active);
create policy public_read on materials      for select using (active);
create policy public_read on frame_options  for select using (active);
create policy public_read on frame_prices   for select using (true);
create policy public_read on photographs    for select using (status = 'published');
create policy artist_read on photographs    for select using (artist_id in (select my_artist_ids()));
create policy artist_write on photographs   for update using (artist_id in (select my_artist_ids()))
                                             with check (artist_id in (select my_artist_ids()));
create policy artist_insert on photographs  for insert with check (artist_id in (select my_artist_ids()));
create policy public_read on photograph_sections for select
  using (exists (select 1 from photographs p where p.id = photograph_id));
create policy public_read on photograph_collections for select
  using (exists (select 1 from photographs p where p.id = photograph_id));
create policy public_read on photograph_prices for select
  using (active and exists (select 1 from photographs p where p.id = photograph_id));
create policy public_read on editions for select
  using (exists (select 1 from photographs p where p.id = photograph_id));

-- images: previews of published work are public, masters never are
create policy public_preview on image_assets for select
  using (kind = 'preview' and exists (select 1 from photographs p where p.id = photograph_id and p.status = 'published'));
create policy artist_read on image_assets for select
  using (exists (select 1 from photographs p where p.id = photograph_id and p.artist_id in (select my_artist_ids())));
create policy studio_print_files on image_assets for select
  using (kind = 'print_file' and exists (select 1 from print_jobs pj
          where pj.print_asset_id = image_assets.id and pj.studio_id in (select my_studio_ids())));
create policy visible_asset on asset_credentials for select
  using (exists (select 1 from image_assets a where a.id = asset_id));

-- customers see only themselves
create policy self_read   on customers for select using (user_id = auth.uid());
create policy self_update on customers for update using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy self_all    on addresses for all
  using (customer_id in (select id from customers where user_id = auth.uid()))
  with check (customer_id in (select id from customers where user_id = auth.uid()));
create policy collector_read on edition_prints for select
  using (owner_customer_id in (select id from customers where user_id = auth.uid()));

-- orders
create policy customer_read on orders for select
  using (customer_id in (select id from customers where user_id = auth.uid()));
create policy customer_read on order_items for select
  using (exists (select 1 from orders o where o.id = order_id));
create policy artist_read on order_items for select using (artist_id in (select my_artist_ids()));

-- fulfilment
create policy studio_read on print_jobs for select using (studio_id in (select my_studio_ids()));
create policy studio_step on print_jobs for update
  using (studio_id in (select my_studio_ids())) with check (studio_id in (select my_studio_ids()));
create policy artist_read on print_jobs for select
  using (exists (select 1 from order_items oi where oi.id = order_item_id and oi.artist_id in (select my_artist_ids())));
create policy artist_step on print_jobs for update
  using (exists (select 1 from order_items oi where oi.id = order_item_id and oi.artist_id in (select my_artist_ids())))
  with check (exists (select 1 from order_items oi where oi.id = order_item_id and oi.artist_id in (select my_artist_ids())));
create policy studio_read on shipments for select using (studio_id in (select my_studio_ids()));
create policy customer_read on shipments for select
  using (leg <> 'studio_to_artist' and exists (select 1 from orders o where o.id = order_id));
create policy visible_shipment on shipment_jobs for select
  using (exists (select 1 from shipments s where s.id = shipment_id));
create policy visible_shipment on tracking_events for select
  using (exists (select 1 from shipments s where s.id = shipment_id));

-- issues
create policy customer_read on issues for select
  using (customer_id in (select id from customers where user_id = auth.uid()));
create policy customer_open on issues for insert
  with check (status = 'open' and refund_cents is null and reprint_job_id is null
              and customer_id in (select id from customers where user_id = auth.uid())
              and exists (select 1 from orders o where o.id = order_id and o.customer_id = issues.customer_id));
create policy customer_read on issue_attachments for select
  using (exists (select 1 from issues i where i.id = issue_id));
create policy customer_add on issue_attachments for insert
  with check (exists (select 1 from issues i where i.id = issue_id and i.status in ('open','awaiting_customer')));

-- server-only functions
revoke execute on function claim_image_job()                    from public, anon, authenticated;
revoke execute on function reserve_edition_print(uuid, integer) from public, anon, authenticated;
revoke execute on function refresh_order_status(uuid)           from public, anon, authenticated;
revoke execute on function log_order_event(uuid, text, jsonb)   from public, anon, authenticated;
revoke execute on function studio_queue()                       from public, anon;
