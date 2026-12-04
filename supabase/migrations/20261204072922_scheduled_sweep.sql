-- Scheduled sweep.
-- Every five minutes the database asks the API to prepare any waiting licence documents
-- and send any waiting emails. If nothing is waiting, no call is made.
-- This file needs Supabase (pg_cron, pg_net, Vault), so the local smoke test does not load it.
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net  with schema extensions;

-- A random secret, made and kept inside the database vault. Nobody types or sees it.
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'cron_secret',
                           'Lets the database scheduler call the API sweep')
 where not exists (select 1 from vault.secrets where name = 'cron_secret');

create function verify_cron_secret(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select length(p) >= 32
     and exists (select 1 from vault.decrypted_secrets where name = 'cron_secret' and decrypted_secret = p);
$$;
revoke execute on function verify_cron_secret(text) from public, anon, authenticated;

create function sweep_is_scheduled() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from cron.job where jobname = 'api-sweep' and active);
$$;
revoke execute on function sweep_is_scheduled() from public, anon, authenticated;

-- Asks the API to make any waiting licence documents and send any waiting emails.
create function run_api_sweep() returns bigint
language plpgsql security definer set search_path = public as $$
declare v_secret text; v_id bigint;
begin
  if not exists (select 1 from licence_grants where status = 'pending')
     and not exists (select 1 from email_log where status = 'queued') then
    return null;                      -- nothing waiting, so no call is made
  end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'cron_secret';
  select net.http_post(
    url     := 'https://omdncigjrheizlsehqoy.supabase.co/functions/v1/api/sweep',
    headers := jsonb_build_object('content-type', 'application/json', 'x-cron-secret', v_secret),
    body    := '{}'::jsonb,
    timeout_milliseconds := 30000) into v_id;
  return v_id;
end $$;
revoke execute on function run_api_sweep() from public, anon, authenticated;

select cron.schedule('api-sweep', '*/5 * * * *', 'select public.run_api_sweep()');
