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
create function edition_availability(p_photograph uuid default null)
returns table (edition_id uuid, photograph_id uuid, edition_size integer, status edition_status,
               sold bigint, available bigint)
language sql stable security definer set search_path = public as $$
  select e.id, e.photograph_id, e.edition_size, e.status,
         count(*) filter (where ep.status = 'sold'),
         count(*) filter (where ep.status = 'available')
    from editions e
    join edition_prints ep on ep.edition_id = e.id
    join photographs p on p.id = e.photograph_id and p.status = 'published'
   where p_photograph is null or e.photograph_id = p_photograph
   group by e.id;
$$;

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
