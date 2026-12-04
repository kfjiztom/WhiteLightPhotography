-- White Light Photo Works: core schema
-- Catalog, image provenance, editions, customers, orders, studio fulfilment,
-- shipping, issues and email log. Access is enforced with row level security.

-- Supabase keeps extensions in their own schema.
create extension if not exists pgcrypto with schema extensions;
create extension if not exists citext   with schema extensions;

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
