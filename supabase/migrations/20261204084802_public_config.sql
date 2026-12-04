-- What the public website may know about the store: only these three settings.
create or replace function public.public_config()
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
    from settings where key in ('prices_are_placeholders', 'store_open', 'default_edition_size');
$$;
grant execute on function public.public_config() to anon, authenticated;

-- An artist may add and replace web previews inside their own folder (previews/<artist id>/...).
create policy "artist manages own previews" on storage.objects for all
  using (bucket_id = 'previews' and (storage.foldername(name))[1] in (select id::text from my_artist_ids() id))
  with check (bucket_id = 'previews' and (storage.foldername(name))[1] in (select id::text from my_artist_ids() id));
