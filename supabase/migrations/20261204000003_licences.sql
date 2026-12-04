-- Purchase licences.
-- Every item bought gets a written document stating what was purchased and how the
-- image may be used. The wording comes from a versioned template. The buyer agrees to
-- it at checkout, the text is frozen at the moment of payment, and the signed document
-- is emailed and kept in the buyer's account.

create type licence_template_status as enum ('draft','active','retired');
create type licence_grant_status    as enum ('pending','issued','revoked');

-- The legal wording. A new version is a new row; old versions are kept so that every
-- past purchase can always be shown the exact terms it was sold under.
create table licence_templates (
  id          uuid primary key default gen_random_uuid(),
  key         text not null,                 -- 'open_print' or 'signed_edition'
  version     integer not null check (version > 0),
  title       text not null,
  body        text not null,                 -- uses {{placeholders}} filled in at purchase
  status      licence_template_status not null default 'draft',
  created_at  timestamptz not null default now(),
  activated_at timestamptz,
  unique (key, version)
);
create unique index licence_templates_one_active on licence_templates (key) where status = 'active';

-- Proof that the buyer agreed to the terms before paying. Written by the checkout server.
create table licence_acceptances (
  id           uuid primary key default gen_random_uuid(),
  order_id     uuid not null references orders(id) on delete cascade,
  customer_id  uuid not null references customers(id),
  template_id  uuid not null references licence_templates(id),
  accepted_at  timestamptz not null default now(),
  ip           inet,
  user_agent   text,
  unique (order_id, template_id)
);

create sequence licence_number_seq start 5001;

-- One licence per item bought.
create table licence_grants (
  id                uuid primary key default gen_random_uuid(),
  licence_number    text not null unique,
  order_id          uuid not null references orders(id),
  order_item_id     uuid not null unique references order_items(id),
  customer_id       uuid not null references customers(id),
  photograph_id     uuid not null references photographs(id),
  artist_id         uuid not null references artists(id),
  template_id       uuid not null references licence_templates(id),
  title             text not null,
  body              text not null,            -- the full wording, frozen at payment
  fields            jsonb not null,           -- buyer, artwork, size, edition number, date
  status            licence_grant_status not null default 'pending',
  signed_by         text,                     -- who signed for the seller
  document_bucket   text,
  document_path     text,                     -- the signed PDF
  document_sha256   text,                     -- fingerprint of that PDF
  locked_at         timestamptz,
  created_at        timestamptz not null default now(),
  issued_at         timestamptz,
  revoked_at        timestamptz,
  revoke_reason     text
);
create index licence_grants_customer on licence_grants (customer_id);
create index licence_grants_order on licence_grants (order_id);

create function render_licence(p_body text, p_fields jsonb) returns text
language plpgsql immutable as $$
declare k text; v text; result text := p_body;
begin
  for k, v in select key, value from jsonb_each_text(p_fields) loop
    result := replace(result, '{{' || k || '}}', coalesce(v, ''));
  end loop;
  return result;
end $$;

-- Payment freezes the wording into one licence per item.
create function issue_licences_on_paid() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  it      record;
  tpl     licence_templates;
  v_num   text;
  v_buyer text;
  v_fields jsonb;
begin
  if not (new.status = 'paid' and old.status = 'pending_payment') then return null; end if;

  select coalesce(nullif(c.full_name, ''), new.ship_to->>'name', c.email::text) into v_buyer
    from customers c where c.id = new.customer_id;

  for it in
    select oi.*, p.title as photo_title, a.display_name as artist_name, ps.label as size_label,
           m.name as material_name, f.name as frame_name, ep.number as edition_number, e.edition_size
      from order_items oi
      join photographs p  on p.id = oi.photograph_id
      join artists a      on a.id = oi.artist_id
      join print_sizes ps on ps.id = oi.size_id
      join materials m    on m.id = oi.material_id
      left join frame_options f   on f.id = oi.frame_id
      left join edition_prints ep on ep.id = oi.edition_print_id
      left join editions e        on e.id = ep.edition_id
     where oi.order_id = new.id
  loop
    select * into tpl from licence_templates
     where status = 'active'
       and key = case when it.edition_print_id is null then 'open_print' else 'signed_edition' end;

    if not found then
      -- Never block a sale over paperwork. Record it so the owner can issue it afterwards.
      perform log_order_event(new.id, 'licence_template_missing', jsonb_build_object('order_item_id', it.id));
      continue;
    end if;

    v_num := 'WLL-' || nextval('licence_number_seq');
    v_fields := jsonb_build_object(
      'licence_number', v_num,
      'date',           to_char(now(), 'FMMonth FMDD, YYYY'),
      'buyer_name',     v_buyer,
      'order_number',   new.order_number,
      'artwork_title',  it.photo_title,
      'artist_name',    it.artist_name,
      'size',           it.size_label,
      'material',       it.material_name,
      'frame',          coalesce(it.frame_name, 'Unframed'),
      'quantity',       it.quantity::text,
      'edition_number', coalesce(it.edition_number::text, ''),
      'edition_size',   coalesce(it.edition_size::text, ''));

    insert into licence_grants (licence_number, order_id, order_item_id, customer_id, photograph_id,
                                artist_id, template_id, title, body, fields)
    values (v_num, new.id, it.id, new.customer_id, it.photograph_id, it.artist_id, tpl.id,
            tpl.title, render_licence(tpl.body, v_fields), v_fields)
    on conflict (order_item_id) do nothing;
  end loop;
  return null;
end $$;
create trigger orders_issue_licences after update of status on orders
  for each row execute function issue_licences_on_paid();

-- Once written, a licence cannot be reworded by anyone. It can only be issued, then revoked.
create function guard_licence_grant() returns trigger
language plpgsql as $$
begin
  if (new.licence_number, new.order_id, new.order_item_id, new.customer_id, new.photograph_id,
      new.artist_id, new.template_id, new.title, new.body, new.fields, new.created_at)
     is distinct from
     (old.licence_number, old.order_id, old.order_item_id, old.customer_id, old.photograph_id,
      old.artist_id, old.template_id, old.title, old.body, old.fields, old.created_at) then
    raise exception 'the wording of a licence cannot be changed after purchase';
  end if;

  if old.status = 'revoked' then
    raise exception 'a revoked licence cannot be changed';
  elsif old.status = 'issued' then
    if new.status = 'pending'
       or (new.document_bucket, new.document_path, new.document_sha256, new.signed_by, new.issued_at)
          is distinct from
          (old.document_bucket, old.document_path, old.document_sha256, old.signed_by, old.issued_at) then
      raise exception 'an issued licence document cannot be replaced';
    end if;
    if new.status = 'revoked' then
      new.revoked_at := coalesce(new.revoked_at, now());
      if coalesce(new.revoke_reason, '') = '' then raise exception 'a reason is required to revoke a licence'; end if;
    end if;
  elsif old.status = 'pending' and new.status = 'issued' then
    if new.document_path is null or new.document_sha256 is null or new.signed_by is null then
      raise exception 'a licence needs its signed document before it can be issued';
    end if;
    new.issued_at := coalesce(new.issued_at, now());
  end if;
  return new;
end $$;
create trigger licence_grants_guard before update on licence_grants
  for each row execute function guard_licence_grant();

create function block_licence_delete() returns trigger
language plpgsql as $$
begin
  raise exception 'licences are kept as a permanent record and cannot be deleted';
end $$;
create trigger licence_grants_no_delete before delete on licence_grants
  for each row execute function block_licence_delete();

-- Issuing the document emails it to the buyer, once.
create function licence_grants_after() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_email citext;
begin
  if new.status = 'issued' and old.status = 'pending' then
    select email into v_email from customers where id = new.customer_id;
    insert into email_log (customer_id, order_id, template, dedupe_key, to_email)
    values (new.customer_id, new.order_id, 'licence_issued', new.id::text, v_email)
    on conflict do nothing;
    perform log_order_event(new.order_id, 'licence_issued', jsonb_build_object('licence_number', new.licence_number));
  elsif new.status = 'revoked' and old.status = 'issued' then
    perform log_order_event(new.order_id, 'licence_revoked',
                            jsonb_build_object('licence_number', new.licence_number, 'reason', new.revoke_reason));
  end if;
  return null;
end $$;
create trigger licence_grants_notify after update of status on licence_grants
  for each row execute function licence_grants_after();

-- The document worker takes the next licence that still needs its PDF.
create function claim_pending_licence() returns licence_grants
language plpgsql security definer set search_path = public as $$
declare g licence_grants;
begin
  update licence_grants set locked_at = now()
   where id = (select id from licence_grants
                where status = 'pending' and (locked_at is null or locked_at < now() - interval '10 minutes')
                order by created_at
                for update skip locked
                limit 1)
  returning * into g;
  return g;
end $$;
revoke execute on function claim_pending_licence() from public, anon, authenticated;

-- A template that has been used cannot be edited. Publish a new version instead.
create function guard_licence_template() returns trigger
language plpgsql as $$
begin
  if old.status <> 'draft' and (new.key, new.version, new.title, new.body) is distinct from (old.key, old.version, old.title, old.body) then
    raise exception 'an active or retired licence template cannot be edited; add a new version';
  end if;
  if new.status = 'active' and old.status <> 'active' then new.activated_at := now(); end if;
  return new;
end $$;
create trigger licence_templates_guard before update on licence_templates
  for each row execute function guard_licence_template();

-- access
alter table licence_templates   enable row level security;
alter table licence_acceptances enable row level security;
alter table licence_grants      enable row level security;

create policy owner_all on licence_templates   for all using (is_owner()) with check (is_owner());
create policy owner_all on licence_acceptances for all using (is_owner()) with check (is_owner());
create policy owner_all on licence_grants      for all using (is_owner()) with check (is_owner());

-- anyone can read the terms currently on offer, before buying
create policy public_read on licence_templates for select using (status = 'active');
-- a buyer can read the exact terms their own purchases were made under, at any time
create policy buyer_read_own_terms on licence_templates for select
  using (exists (select 1 from licence_grants g where g.template_id = licence_templates.id));
create policy buyer_read on licence_grants for select
  using (customer_id in (select id from customers where user_id = auth.uid()));
create policy artist_read on licence_grants for select using (artist_id in (select my_artist_ids()));
create policy buyer_read on licence_acceptances for select
  using (customer_id in (select id from customers where user_id = auth.uid()));

-- Draft wording. These are NOT active and nothing is issued from them until a lawyer
-- has reviewed the text and the owner switches a version to 'active'.
insert into licence_templates (key, version, title, body) values
('open_print', 1, 'Print Purchase and Use Licence',
$T$PRINT PURCHASE AND USE LICENCE
Licence number {{licence_number}}  |  Issued {{date}}  |  Order {{order_number}}

[DRAFT WORDING FOR LEGAL REVIEW. NOT YET IN FORCE.]

1. Parties
This licence is granted by White Light Photo Works ("the Studio") on behalf of {{artist_name}} ("the Artist") to {{buyer_name}} ("the Buyer").

2. What you have purchased
One physical print of the photograph titled "{{artwork_title}}" by {{artist_name}}.
Size: {{size}}. Material: {{material}}. Framing: {{frame}}. Quantity: {{quantity}}.
This is an open edition print. The Artist may produce further prints of this photograph.

3. What you own
You own the physical print. You may keep it, display it, give it away, lend it, or sell it to someone else.

4. What you may do
(a) Display the print in a private home or in a private office.
(b) Photograph the print as it hangs in a room for personal, non-commercial sharing, provided the Artist is credited as "{{artist_name}}, White Light Photo Works".
(c) Resell the physical print. This licence passes to the new owner with it.

5. What you may not do
(a) Copy, scan, photograph for reproduction, or otherwise reproduce the photograph in any form.
(b) Make prints, merchandise, digital files, NFTs or other products from the photograph.
(c) Use the photograph for advertising, promotion, resale of copies, or any other commercial purpose.
(d) Alter the print, or remove or obscure any signature, copyright notice, watermark or embedded authorship information.
(e) Use the photograph to train, or as input to, any machine learning or image generation system.

6. Copyright
The Artist keeps the copyright and all other rights in the photograph. Buying the print does not transfer any copyright. Nothing in this licence gives you a right to any digital file of the photograph.

7. Commercial and other uses
Any use not listed in section 4 needs a separate written licence from the Studio.

8. Ending this licence
The permissions in section 4(b) end automatically if you breach section 5. Your ownership of the physical print is not affected.

9. Governing law
[Governing law and venue to be confirmed by counsel.]

Signed for White Light Photo Works on behalf of the Artist.
$T$),
('signed_edition', 1, 'Signed Limited Edition Purchase and Use Licence',
$T$SIGNED LIMITED EDITION PURCHASE AND USE LICENCE
Licence number {{licence_number}}  |  Issued {{date}}  |  Order {{order_number}}

[DRAFT WORDING FOR LEGAL REVIEW. NOT YET IN FORCE.]

1. Parties
This licence is granted by White Light Photo Works ("the Studio") on behalf of {{artist_name}} ("the Artist") to {{buyer_name}} ("the Buyer").

2. What you have purchased
One signed and numbered physical print of the photograph titled "{{artwork_title}}" by {{artist_name}}.
Edition number {{edition_number}} of {{edition_size}}.
Size: {{size}}. Material: {{material}}. Framing: {{frame}}.

3. Edition statement
This signed edition is limited to {{edition_size}} prints. The Artist will not sign or number more than {{edition_size}} prints in this edition. Each number is sold once. The Artist may separately offer unsigned open edition prints of the same photograph.

4. Authenticity
The print is signed by the Artist. This document, together with the certificate of authenticity, records that print {{edition_number}} of {{edition_size}} was first sold to the Buyer named above. The Studio keeps a permanent register of the owner of each numbered print.

5. What you own
You own the physical print. You may keep it, display it, give it away, lend it, or sell it to someone else.

6. What you may do
(a) Display the print in a private home or in a private office.
(b) Photograph the print as it hangs in a room for personal, non-commercial sharing, provided the Artist is credited as "{{artist_name}}, White Light Photo Works".
(c) Resell the physical print. This licence passes to the new owner with it. Tell the Studio about the sale so the register can be updated.

7. What you may not do
(a) Copy, scan, photograph for reproduction, or otherwise reproduce the photograph in any form.
(b) Make prints, merchandise, digital files, NFTs or other products from the photograph.
(c) Use the photograph for advertising, promotion, resale of copies, or any other commercial purpose.
(d) Alter the print, or remove or obscure the signature, edition number, copyright notice, watermark or embedded authorship information.
(e) Use the photograph to train, or as input to, any machine learning or image generation system.

8. Copyright
The Artist keeps the copyright and all other rights in the photograph. Buying the print does not transfer any copyright. Nothing in this licence gives you a right to any digital file of the photograph.

9. Commercial and other uses
Any use not listed in section 6 needs a separate written licence from the Studio.

10. Ending this licence
The permissions in section 6(b) end automatically if you breach section 7. Your ownership of the physical print is not affected.

11. Governing law
[Governing law and venue to be confirmed by counsel.]

Signed for White Light Photo Works on behalf of the Artist.
$T$);
