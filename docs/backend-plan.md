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
| Purchase licence | Every item bought gets a signed written licence, emailed and kept in the buyer's account |
| Printing workflow | On hold until after the meeting with the client and the print studio |
| Protection scope | Block the common routes and establish copyright. Do not try to close every hole |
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

The studio steps below are a working model, not a final design. The real printing
workflow will be settled after meeting the client and seeing how their print studio
operates. The schema is built so those steps can be changed without touching orders,
customers, licences or payments.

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

## What the protection covers

The aim is to block the common ways an image gets copied and to make ownership provable.
It is not to make copying impossible, which no website can do.

| Common route | What blocks it |
| --- | --- |
| Right-click, drag or long-press to save | Switched off on the site |
| Downloading the image file from the page | Only a reduced-size preview is ever sent to a browser |
| Printing a saved or screenshotted copy | Preview resolution is too low to print at a real size |
| Passing off a copy as their own | Faint copyright mark on previews, plus the signed authorship record |
| Getting at the full-resolution file | Kept in private storage. Handed out only as links that expire |
| A print file leaking from production | Each order's file carries a hidden code tied to that order |
| Disputing what a buyer may do with a print | A signed written licence for every purchase |

Out of scope by decision: what someone does with a physical print after it is delivered,
such as photographing or scanning it. The licence forbids it, and that is the remedy.

Two practical notes:

- A signing certificate from a recognised authority costs money each year. A self-issued one works, but verification tools will show the signer as unverified.
- Signing and watermarking large files is too heavy for Supabase's built-in functions. It needs a small separate worker service. The database already has the job queue it will read from.

## Purchase licences

Every item bought comes with a written document saying what was purchased and how the image may be used.

1. The wording lives in versioned templates. There are two: one for open prints, one for signed limited editions.
2. Anyone can read the current terms before buying. The buyer agrees to them at checkout, and that agreement is recorded with its time.
3. When payment is confirmed, the wording is filled in with the buyer, artwork, size, material and edition number, and frozen. One licence per item.
4. A document worker turns it into a signed PDF and stores a fingerprint of the file.
5. The buyer is emailed the document, once, and can open it at any time from their account.

Safeguards built into the database:

- The wording of a licence cannot be changed after purchase, by anyone, including the owner.
- An issued document cannot be swapped for another.
- A licence cannot be deleted. It can only be revoked, and a reason is required.
- A template that has been used cannot be edited. A change means a new version, so every past buyer can always be shown the exact terms they bought under.
- A missing template never blocks a sale. It is logged so the licence can be issued afterwards.

**The wording in the repository is a draft and is switched off.** I am not a lawyer, and this text
must be reviewed and finalised by one before it is used. Nothing is issued until the owner
marks a reviewed version as active. Governing law is left blank for counsel to fill in.

## What is built

The database is live in the Supabase project `white-light-photo-works` (free tier).
The files in `supabase/migrations/` are named to match the migrations applied there, in order.

| Migration | What it adds |
| --- | --- |
| `core_1_people_catalog` | Logins and roles, studios, artists, sections, collections, photographs, sizes, materials, frames, prices |
| `core_2_editions_orders_images` | Signed editions, customers, addresses, orders, order history, image files and provenance records |
| `core_3_fulfilment_automation` | Studio print jobs, shipments, tracking, issues, email log, pricing, and the automation that runs on payment and on carrier updates |
| `core_4_views_access` | The studio queue, public edition counts, and the access rules for all four roles |
| `licences` | Licence templates, the buyer's agreement record, and the licence issued for each item |
| `licence_draft_templates` | The two draft licence wordings, switched off |
| `storage_buckets` | Seven file buckets. Only website previews are public |
| `lock_down_internal_functions` | Stops internal trigger functions being called directly through the API |
| `accounts_and_owners` | A profile for every sign-in, the owner list, and linking a guest buyer's orders to their account |
| `scheduled_sweep` | Every five minutes, prepares waiting licence documents and sends waiting emails |

`supabase/tests/smoke.sql` runs the schema as each role against plain Postgres.

### Tested

The smoke test passes against Postgres 16. It checks that:

1. Prices are worked out on the server, including frames, materials, signed editions and price rises as an edition sells.
2. Two buyers at once cannot get the same edition number.
3. A paid order creates the studio jobs, the print file jobs, the edition sale and the confirmation email.
4. Each item gets a licence with the buyer, artwork and edition number written in. The wording is frozen, the document cannot be swapped or deleted, and the buyer is emailed exactly once.
5. A studio login sees only its jobs, cannot see customers, cannot skip a step, and cannot sign for the artist.
6. An artist can sign and pack their own signed original.
7. Carrier updates move the job, the order status and the emails, and a repeated update does not send a second email.
8. A customer sees only their own orders and licences, and cannot award themselves a refund or alter a licence.
9. An anonymous visitor sees only published work, public edition counts and the licence terms on offer.

### Checked on the live project

- The live schema was compared with the tested one piece by piece: tables and columns, constraints, indexes, access rules, functions, triggers and enums. All nine comparisons matched.
- A behaviour check ran on the live database inside a transaction that was rolled back. Payment created the job, licence and email. The studio login saw its queue and no customers. A buyer saw only their own order and licence. A visitor saw only published work and the licence terms.
- Supabase's security advisor reports no errors. Its remaining warnings list functions that are public on purpose: the three the access rules depend on, the price lookup, and the edition count.

### Not checked

- File uploads and downloads against the storage buckets. The buckets and their rules exist, but no file has been stored yet.
- Real logins. No user accounts exist in the project yet.

## Server code and portal

`supabase/functions/api/` is one function with several routes. It is deployed to the live project.

| Route | Who can call it | What it does |
| --- | --- | --- |
| `checkout` | Anyone | Prices the basket from the database, reserves any signed edition number, records the buyer's agreement to the licence, and opens a Stripe payment page |
| `stripe-webhook` | Stripe only | Checks Stripe's signature, then marks the order paid. A repeated or forged event does nothing |
| `issue-licences` | Owner or scheduler | Turns each waiting licence into a signed PDF and stores it with a fingerprint |
| `send-emails` | Owner or scheduler | Sends queued emails. The licence email carries the PDF as an attachment |
| `licence-link` | The buyer, or an owner | Gives a download link for the buyer's own licence that works for five minutes |
| `email-preview`, `setup-status` | Owner | Shows a template with sample data, and which services are connected |

`site/portal/` is the sign-in page. It uses an emailed link, with no password. What it shows depends on who signs in:

- **Owner:** overview with live counts, orders, customers, licences, templates, emails and a setup checklist.
- **Studio:** its print queue, with no customer details.
- **Buyer:** their orders, tracking, and licences to download.

Five customer emails are written: order confirmation, licence issued, shipped, delivered, and delivery problem.

### Verified on the live project

- Each route refuses callers it should refuse: not signed in, wrong role, wrong scheduler secret, another buyer's licence, and direct file access without a link.
- A test order was marked paid. The scheduler path produced both licence PDFs, stored them, marked the licences issued and queued the emails.
- The portal was driven in a real browser as an owner, a studio user and a buyer. A buyer downloaded their own licence PDF. A guest buyer's order appeared when they signed in.
- All test data, accounts and files were removed afterwards.

### Not verified

- **Stripe.** No Stripe keys are set, so no real payment page has been opened and no real Stripe event received. The signature check and form encoding are unit tested.
- **Email sending.** No email service is connected, so nothing has actually been sent. The templates are rendered and tested.
- **The emailed sign-in link.** Tests signed in another way. The link depends on the Site URL setting in Supabase.

## Not built yet, in suggested order

1. Connect Stripe in test mode and run a real test purchase.
2. Connect the email service and send the first real emails.
3. Seed the catalog: sizes, materials, frames, sections and the first photographs with prices.
4. Wire the showroom's "Add to cart" to the checkout route.
5. Owner screens for editing the catalog and prices. Today the portal shows data but edits little.
6. Image worker: previews, signing, watermarking, per-order print files.
7. Certificates of authenticity as PDFs.
8. Shipping costs and sales tax at checkout. Both are zero today.

On hold until the printing workflow is agreed with the client and the studio:

- The final studio steps. The portal's print queue is a working model.
- Label buying and tracking, which also needs box sizes and weights.

## Assumptions to confirm

These were chosen so work could start. Each can be changed later.

- One print studio at launch. The schema already allows more.
- Each order line becomes one print job. An order with prints from different routes ships as more than one parcel.
- Prices are one base price per photograph and size, times a material multiplier, plus a frame price per size.
- A signed edition has one count shared across sizes.
- Open questions for later: gift cards, calendars, books, digital downloads and licensing are not modelled yet.

## Open questions

- Who is the lawyer reviewing the licence wording, and which state's law governs it?
- Who signs the licence for the seller, and should a drawn signature appear on the PDF?
- Should a resold print's licence be transferable in the buyer's account, or only on paper?
- Is a paid signing certificate worth it, or is a self-issued one enough to begin?
- For after the studio meeting: portal or email workflow, who buys postage, box sizes, and which countries.
