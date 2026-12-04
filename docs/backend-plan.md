# Backend plan: store, studio pipeline and CRM

This is the plan for the White Light Photo Works backend, and a record of what is built so far.
The first piece, the database, is in `supabase/migrations/` and is tested.

## Decisions made

| Topic | Decision |
| --- | --- |
| Backend | Supabase: Postgres database, logins, private file storage, server functions |
| Image protection | Two layers on every file: a signed provenance record, and an invisible watermark in the pixels |
| Shipping labels | The system buys the label when the studio marks a print packed. Tracking flows back automatically |
| Signed originals | Route is a setting, not code. It can be switched between three routes at any time |
| CRM | Customer records, collector tracking, automatic emails, issues and returns |

## What is reused and what is custom

Reuse the parts that are solved problems. Build only what is specific to this business.

| Piece | Reused service | Why |
| --- | --- | --- |
| Database, logins, file storage | Supabase | One service, row-level access rules, generous free tier |
| Payments, tax | Stripe Checkout and Stripe Tax | Card data never touches our code |
| Labels, rates, tracking | Shippo or EasyPost | One connection covers USPS, UPS, FedEx and customs forms |
| Email delivery | Resend or Postmark | Reliable delivery of order emails |
| Provenance signing | C2PA open standard (`c2pa-rs`) | The same Content Credentials cameras and Adobe use |
| Invisible watermark | TrustMark (open source) to start | Designed to work alongside Content Credentials |
| **Custom** | Order pipeline, studio portal, edition ledger, CRM screens | This is the part no product fits |

## Who can log in

| Role | Sees | Can do |
| --- | --- | --- |
| Owner | Everything | Set prices, manage catalog, resolve issues, change settings |
| Artist | Own photographs and the jobs for them | Upload work, sign and pack signed originals |
| Studio | Its own print queue, print files and labels | Accept, print, pack. Never sees customer names, addresses or prices |
| Customer | Own orders, shipments and editions | Track orders, open an issue |

The studio does not need the buyer's address, because the system prints it on the label.

## How an order moves

```mermaid
flowchart LR
  A[Buyer pays in Stripe] --> B[Order marked paid]
  B --> C[Print job created for the studio]
  B --> D[Print file made: signed and watermarked for this order]
  B --> E[Edition number sold to the buyer]
  B --> F[Confirmation email]
  C --> G[Studio: accepted, printing, printed]
  G -->|open print| H[Packed]
  G -->|signed original| I[Awaiting signature] --> J[Signed] --> H
  H --> K[System buys label]
  K --> L[Carrier scans: shipped email]
  L --> M[Delivered email]
```

Every step is written to an order history, so the owner can see who did what and when.

Signed originals can follow one of three routes, chosen in settings:

- **Artist ships.** The studio sends the print to the artist, who signs it and ships it. This is the current default and is only a placeholder until the route is decided.
- **Artist signs at the studio.** The artist signs in batches at the studio, which then packs and ships.
- **Pre-signed stock.** Prints are signed in advance and held as inventory.

## How the image signature works

1. The artist uploads a master file. It goes into a private bucket and never leaves the server.
2. An image worker signs the master with a Content Credentials record naming the artist, and embeds an invisible artist watermark.
3. The worker makes a reduced-size preview with the visible copyright mark for the website.
4. When an order is paid, the worker makes a print file for that one order. Its invisible watermark carries a code that maps to the order. If that file ever leaks, the code identifies which order it was made for.
5. The studio downloads the print file through a link that expires.

Limits to be honest about:

- A provenance record can be stripped by re-saving a file. That is why the watermark is the second layer.
- An invisible watermark survives resizing, cropping and screenshots well. Survival through printing and re-scanning is weaker and depends on the method. It should be tested on real prints before it is relied on.
- A signing certificate from a recognised authority costs money each year. A self-issued one works, but verification tools will show the signer as unverified.
- Signing and watermarking large files is too heavy for Supabase's built-in functions. It needs a small separate worker service. The database already has the job queue it will read from.

## What is built

- `supabase/migrations/20261204000001_core.sql`: 34 tables covering catalog, prices, editions, customers, orders, studio jobs, shipments, tracking, issues, email log and image provenance. Includes the access rules for all four roles and the automation that runs when an order is paid or a parcel is scanned.
- `supabase/migrations/20261204000002_storage.sql`: the six file buckets and their access rules.
- `supabase/tests/smoke.sql`: a test that runs the schema as each role.

### Tested

The smoke test passes against Postgres 16. It checks that:

1. Prices are worked out on the server, including frames, materials, signed editions and price rises as an edition sells.
2. Two buyers at once cannot get the same edition number.
3. A paid order creates the studio jobs, the print file jobs, the edition sale and the confirmation email.
4. A studio login sees only its jobs, cannot see customers, cannot skip a step, and cannot sign for the artist.
5. An artist can sign and pack their own signed original.
6. Carrier updates move the job, the order status and the emails, and a repeated update does not send a second email.
7. A customer sees only their own orders and cannot award themselves a refund.
8. An anonymous visitor sees only published work and public edition counts.

### Not tested

- The storage file has not been run. It needs a real Supabase project.
- Nothing has been deployed. No Supabase project is connected yet.

## Not built yet, in suggested order

1. Create the Supabase project and apply the migrations.
2. Stripe checkout function and payment webhook.
3. Studio portal screens: queue, job detail, print file download, label print.
4. Shipping function: buy label on "packed", receive tracking updates. Needs box sizes and weights per print size.
5. Image worker: previews, signing, watermarking, per-order print files.
6. Email sender that works through the queued emails.
7. Owner screens: orders, customers, collectors, issues, prices.
8. Certificates of authenticity as PDFs.

## Assumptions to confirm

These were chosen so work could start. Each can be changed later.

- One print studio at launch. The schema already allows more.
- Each order line becomes one print job. An order with prints from different routes ships as more than one parcel.
- Prices are one base price per photograph and size, times a material multiplier, plus a frame price per size.
- A signed edition has one count shared across sizes.
- Open questions for later: gift cards, calendars, books, digital downloads and licensing are not modelled yet.

## Open questions

- Will Promethean Printing work from a web portal, and who there needs a login?
- Shippo or EasyPost, and whose carrier account pays for postage?
- Box sizes and packed weights for each print size and frame, needed to buy labels.
- Which countries at launch? "All countries" needs customs forms and duties handling.
- Is a paid signing certificate worth it, or is a self-issued one enough to begin?
