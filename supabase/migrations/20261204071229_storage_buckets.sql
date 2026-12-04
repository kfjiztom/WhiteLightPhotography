-- Storage buckets. Only previews are public. Everything else is private and is
-- handed out by server functions as short-lived signed links, so a studio login
-- can fetch the print file and label for its own jobs and nothing else.
insert into storage.buckets (id, name, public) values
  ('previews',      'previews',      true),   -- reduced-size, watermarked copies shown on the site
  ('masters',       'masters',       false),  -- full-resolution originals, never leave the server
  ('print-files',   'print-files',   false),  -- per-order signed and watermarked files for the studio
  ('labels',        'labels',        false),  -- shipping label PDFs
  ('certificates',  'certificates',  false),  -- certificates of authenticity
  ('licences',      'licences',      false),  -- signed purchase licence documents
  ('issue-uploads', 'issue-uploads', false)   -- damage photos sent by customers
on conflict (id) do nothing;

create policy "owner manages all files" on storage.objects for all to authenticated
  using (public.is_owner()) with check (public.is_owner());

create policy "anyone reads previews" on storage.objects for select
  using (bucket_id = 'previews');

-- Artists upload their own masters into a folder named after their artist id.
create policy "artist uploads own masters" on storage.objects for insert to authenticated
  with check (bucket_id = 'masters'
              and (storage.foldername(name))[1] in (select id::text from public.my_artist_ids() as id));

create policy "artist reads own masters" on storage.objects for select to authenticated
  using (bucket_id = 'masters'
         and (storage.foldername(name))[1] in (select id::text from public.my_artist_ids() as id));
