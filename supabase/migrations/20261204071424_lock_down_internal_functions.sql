-- Trigger functions run by themselves when rows change. Nobody should be able to call
-- them directly through the API, so remove that ability. Triggers keep working.
revoke execute on function fill_edition_prints()     from public, anon, authenticated;
revoke execute on function guard_print_job()         from public, anon, authenticated;
revoke execute on function guard_profile_role()      from public, anon, authenticated;
revoke execute on function on_order_paid()           from public, anon, authenticated;
revoke execute on function print_jobs_after()        from public, anon, authenticated;
revoke execute on function shipments_after()         from public, anon, authenticated;
revoke execute on function issue_licences_on_paid()  from public, anon, authenticated;
revoke execute on function licence_grants_after()    from public, anon, authenticated;
revoke execute on function guard_licence_grant()     from public, anon, authenticated;
revoke execute on function block_licence_delete()    from public, anon, authenticated;
revoke execute on function guard_licence_template()  from public, anon, authenticated;
revoke execute on function render_licence(text, jsonb) from public, anon, authenticated;

-- Left callable on purpose:
--   is_owner, my_studio_ids, my_artist_ids  the access rules call these for every query
--   quote_unit_price, edition_availability  public price and "how many left" lookups
--   studio_queue                            signed-in studio staff only
