-- Accounts.
-- Every sign-in gets a profile. An email on the owner list becomes an owner, but only
-- once that address has been confirmed, so nobody can claim the role by typing an email.
-- The list itself is data, kept out of this file so no addresses sit in the repository.
create table owner_invites (
  email      citext primary key,
  note       text,
  created_at timestamptz not null default now()
);
alter table owner_invites enable row level security;
create policy owner_all on owner_invites for all using (is_owner()) with check (is_owner());

create function handle_user_change() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  insert into profiles (id, full_name)
  values (new.id, new.raw_user_meta_data->>'full_name')
  on conflict (id) do nothing;

  if new.email_confirmed_at is not null and new.email is not null then
    if exists (select 1 from owner_invites i where i.email = new.email::citext) then
      update profiles set role = 'owner' where id = new.id and role <> 'owner';
    end if;
    -- Someone who bought as a guest finds their orders waiting when they first sign in.
    update customers set user_id = new.id
     where email = new.email::citext and user_id is null;
  end if;
  return new;
end $$;
revoke execute on function handle_user_change() from public, anon, authenticated;

create trigger on_auth_user_change after insert or update of email_confirmed_at on auth.users
  for each row execute function handle_user_change();

-- Lets the portal tell a signed-in person what they are.
create function my_role() returns app_role
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid();
$$;
revoke execute on function my_role() from public, anon;

-- Who signs licences for the seller.
insert into settings (key, value) values ('licence_signatory', '"White Light Photo Works"')
on conflict (key) do nothing;
