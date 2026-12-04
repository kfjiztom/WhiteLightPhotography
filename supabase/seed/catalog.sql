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
