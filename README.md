# White Light Photo Works showroom

Concept preview of the online showroom for White Light Photo Works, built by Lumenworks LLC.

It is a single static page: `index.html` plus the images in `img/`. There is no build step.

## Run it locally

```
python3 -m http.server 8000
```

Then open http://localhost:8000.

## Deploy to Netlify

1. In Netlify choose **Add new site**, then **Import an existing project**, and pick this repository.
2. Leave the build command empty. The publish directory is `.` and is already set in `netlify.toml`.
3. Deploy. Netlify gives the site a free `*.netlify.app` address, which can be renamed under **Site configuration**.

Every push to `main` redeploys the site.

## About the images

- `img/penguins.webp` and `img/island.webp` are original photographs by Luis Lozada. They are reduced-size preview copies carrying a faint copyright mark. Full-resolution originals must never be committed to this repository, because it is public.
- Every other image is a computer-generated placeholder, marked "AI generated" in the file and labelled on the page. They are to be replaced by the artist's work.

Titles, places, edition counts and prices on the page are examples. Checkout is not connected.

The page asks search engines not to index it (`noindex` in `index.html`). Remove that line when the real site launches.

## Backend (in progress)

The store backend is being built on Supabase. See [docs/backend-plan.md](docs/backend-plan.md) for the plan and what is built.

- `supabase/migrations/` holds the database schema and storage setup, named to match the migrations applied to the live project.
- `supabase/tests/smoke.sql` tests the schema as each kind of user. It runs against plain Postgres:

```
createdb wl_test
psql -v ON_ERROR_STOP=1 -d wl_test -f supabase/tests/smoke.sql
```

The schema is applied to the live Supabase project. No keys or secrets belong in this repository.
