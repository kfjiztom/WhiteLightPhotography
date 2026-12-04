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
  v_email  text;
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
declare v_customer uuid; v_email text; v_tpl text;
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
