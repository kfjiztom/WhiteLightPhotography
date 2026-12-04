-- Catalog options from the client's intake answers. Safe to run more than once.
-- Not included, because the intake did not give them:
--   prices, frame prices and material surcharges (the owner sets these)
--   acrylic (not chosen), panoramic and custom sizes (no fixed dimensions)
--   "posters" (reads as a product type, not a section; to confirm)
--   mats and glass choices (not modelled yet)
insert into sections (slug, name, sort) values
  ('landscape', 'Landscape', 10), ('animals-and-wildlife', 'Animals and wildlife', 20), ('portraits', 'Portraits', 30),
  ('street-and-travel', 'Street and travel', 40), ('black-and-white', 'Black and white', 50), ('architecture', 'Architecture', 60)
on conflict (slug) do nothing;

insert into print_sizes (label, width_in, height_in, sort) values
  ('5 x 7 in', 5, 7, 10), ('8 x 10 in', 8, 10, 20), ('11 x 14 in', 11, 14, 30), ('12 x 18 in', 12, 18, 40), ('16 x 20 in', 16, 20, 50),
  ('16 x 24 in', 16, 24, 60), ('20 x 30 in', 20, 30, 70), ('24 x 36 in', 24, 36, 80), ('30 x 40 in', 30, 40, 90)
on conflict (label) do nothing;

-- Multipliers are 1 until the owner sets a surcharge for each material.
insert into materials (slug, name, price_multiplier) values
  ('lustre', 'Lustre photo paper', 1), ('glossy', 'Glossy photo paper', 1), ('fine-art-matte', 'Fine art matte (cotton rag)', 1),
  ('canvas', 'Canvas', 1), ('metal', 'Metal', 1)
on conflict (slug) do nothing;

-- A frame cannot be bought until it has a price for the chosen size.
insert into frame_options (slug, name) values
  ('black', 'Black'), ('white', 'White'), ('natural-wood', 'Natural wood'), ('float', 'Float frame')
on conflict (slug) do nothing;

insert into artists (display_name, slug, bio) values ('Luis Lozada', 'luis-lozada', 'White Light Photo Works, Papillion, Nebraska.')
on conflict (slug) do nothing;

insert into studios (name, city, region, is_default)
select 'Promethean Printing', 'Omaha', 'NE', true where not exists (select 1 from studios);

insert into settings (key, value) values ('default_edition_size', '200'), ('signing_position', '"front, or back on request"')
on conflict (key) do nothing;

-- Placeholder prices so the store can be shown before the real ones are agreed.
-- The website labels every price as an example while prices_are_placeholders is true,
-- and checkout stays closed while store_open is false. Edit them in the portal.
insert into settings (key, value) values
  ('prices_are_placeholders', 'true'), ('store_open', 'false'),
  ('default_prices', '{"5 x 7 in":4500,"8 x 10 in":6500,"11 x 14 in":9500,"12 x 18 in":12500,"16 x 20 in":16500,"16 x 24 in":19500,"20 x 30 in":28500,"24 x 36 in":39500,"30 x 40 in":52500}')
on conflict (key) do nothing;

update materials set price_multiplier = v.m from (values
  ('lustre', 1), ('glossy', 1), ('fine-art-matte', 1.25), ('canvas', 1.5), ('metal', 1.9)) as v(slug, m)
where materials.slug = v.slug and materials.price_multiplier = 1;
-- Frame prices by size are set in the portal under Prices and options.
