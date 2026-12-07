# White Light Photo Works showroom

Concept preview of the online showroom for White Light Photo Works, built by Lumenworks LLC.

It is a single static page: `index.html` plus the images in `img/`. There is no build step.

## Layout

- `site/` is the public website. Netlify publishes this folder only.
  - `site/index.html` and `site/img/` are the showroom.
  - `site/portal/` is the sign-in portal for the owner, the studio and buyers.
- `supabase/migrations/` is the database, named to match what is applied to the live project.
- `supabase/functions/api/` is the server code: checkout, payment confirmation, licence documents and emails.
- `supabase/tests/` holds the tests.
- `docs/backend-plan.md` explains the design and what is built.

## Run it locally

```
python3 -m http.server 8000 --directory site
```

Then open http://localhost:8000. The portal is at http://localhost:8000/portal/.

## Deploy to Netlify

1. In Netlify choose **Add new site**, then **Import an existing project**, and pick this repository.
2. Leave the build command empty. The publish directory is `site` and is already set in `netlify.toml`.
3. Deploy. Every push to `main` redeploys the site.

## About the images

- Every file in `img/` is an original photograph by the artist. They are reduced-size preview copies carrying a faint copyright mark. Full-resolution originals must never be committed to this repository, because it is public.
- The artist trades under the studio name. Keep the artist's legal name out of the site and out of this repository.

Titles, places, edition counts and prices on the page are examples. Checkout is not connected.

The page asks search engines not to index it (`noindex` in `index.html`). Remove that line when the real site launches.

## Backend

The store runs on Supabase. See [docs/backend-plan.md](docs/backend-plan.md) for the design.

Test the database as each kind of user, against plain Postgres:

```
createdb wl_test
psql -v ON_ERROR_STOP=1 -d wl_test -f supabase/tests/smoke.sql
```

No keys or secrets belong in this repository. The publishable key in `site/portal/index.html` is meant to be public: what anyone can see is decided by the database's access rules. Secret keys for Stripe and email are entered in the Supabase dashboard under Edge Functions, Secrets.

Test the email templates, licence PDF and Stripe helpers with Node 22 or later. The server code imports `npm:pdf-lib`, which Node does not understand, so copy the files and swap that import first:

```
mkdir -p /tmp/wl/functions/api /tmp/wl/tests && cd /tmp/wl && npm init -y && npm i pdf-lib@1.17.1
cp <repo>/supabase/functions/api/{emails,stripe}.ts functions/api/
sed 's#"npm:pdf-lib@1.17.1"#"pdf-lib"#' <repo>/supabase/functions/api/pdf.ts > functions/api/pdf.ts
cp <repo>/supabase/tests/functions.test.ts tests/
node --experimental-strip-types tests/functions.test.ts
```

## Adding photographs and the store

- **Portal** (`site/portal/`): sign in, open Photographs, add one photograph at a time. The browser resizes it, adds the faint copyright mark and uploads only that web copy. Publishing puts it on the website straight away.
- **Collection** (`site/collection/`): every published photograph, with a print page where size, paper, frame and edition set the price. It reads from the database, so nothing needs redeploying.
- Prices are placeholders until "These are our real prices" is ticked under Prices and options. Checkout stays closed while the `store_open` setting is false.
- On a computer the portal adds search, sorting, bulk publish, CSV export, a grid view and a price preview. On a phone it shows the same records as cards with bottom tabs.

## Brand kit (provisional, concept 1.0)

Everything brand-related lives in `site/brand/`:

- `brand.js` holds the one setting, `brandVariant: "convergence" | "observer"`. Change it to switch the whole site.
  For review without changing it, add `?brand=observer` or `?brand=convergence` to any page address (lasts for that tab only).
- `brand.css` holds the fonts, colour tokens and logo helpers. Each page maps the tokens onto its own variables.
- Logos: `*-horizontal-dark.svg` are the supplied files. The white, black, symbol and favicon files were derived from
  them by recolouring or cropping only. The `*-stacked-*` and `*-light` files are stand-ins generated from the same
  vectors (the light ray colours are approximations of the creative direction PDF). Replace them when the final kit arrives.
- Fonts are hosted locally (Cormorant Garamond, Manrope; SIL Open Font License, texts in `site/brand/fonts/`).

Neither logo is approved. Keep this work off `main` until the client chooses one.
