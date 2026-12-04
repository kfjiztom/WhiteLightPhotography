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
