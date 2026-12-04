// White Light Photo Works API.
// One function, several routes. Each route checks who is calling.
//   POST /checkout         public     start a purchase, returns a Stripe payment link
//   POST /stripe-webhook   Stripe     confirms payment (signature checked)
//   POST /issue-licences   owner/cron make the signed licence PDFs
//   POST /send-emails      owner/cron send queued customer emails
//   GET  /licence-link     buyer      short-lived download link for the buyer's own licence
//   GET  /email-preview    owner      see a template with sample data
//   GET  /setup-status     owner      which services are connected
import { createClient } from "npm:@supabase/supabase-js@2";
import { EMAIL_TEMPLATES, renderEmail, SAMPLE_EMAIL_DATA, type EmailData } from "./emails.ts";
import { renderLicencePdf } from "./pdf.ts";
import { sha256Hex, toForm, verifyStripeSignature } from "./stripe.ts";

const env = (k: string) => Deno.env.get(k) ?? "";
const admin = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });
const SITE_URL = () => (env("SITE_URL") || "https://whitelightphotoworks.netlify.app").replace(/\/+$/, "");

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
class HttpError extends Error { constructor(public status: number, message: string) { super(message); } }
const fail = (status: number, message: string): never => { throw new HttpError(status, message); };

type Caller = { id: string; email: string | null; role: string };
async function caller(req: Request): Promise<Caller | null> {
  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token || token.split(".").length !== 3) return null;
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data.user) return null;
  const { data: p } = await admin.from("profiles").select("role").eq("id", data.user.id).maybeSingle();
  return { id: data.user.id, email: data.user.email ?? null, role: p?.role ?? "customer" };
}
// The database scheduler proves itself with a secret that lives only in the database vault.
async function isCron(req: Request): Promise<boolean> {
  const s = req.headers.get("x-cron-secret") ?? "";
  if (s.length < 32) return false;
  const { data } = await admin.rpc("verify_cron_secret", { p: s });
  return data === true;
}
async function requireOwnerOrCron(req: Request) {
  if (await isCron(req)) return;
  const c = await caller(req);
  if (!c) fail(401, "Please sign in.");
  if (c!.role !== "owner") fail(403, "Only an owner can do this.");
}

// ------------------------------------------------------------------ checkout
type CartItem = { photograph_id: string; size_id: string; material_id: string; frame_id?: string | null; edition_id?: string | null; quantity?: number };
const isUuid = (s: unknown) => typeof s === "string" && /^[0-9a-f-]{36}$/i.test(s);

async function releasePrints(ids: string[]) {
  if (ids.length) await admin.from("edition_prints").update({ status: "available", reserved_until: null }).in("id", ids).eq("status", "reserved");
}

async function checkout(req: Request) {
  if (!env("STRIPE_SECRET_KEY")) fail(503, "Payments are not connected yet.");
  const b = await req.json().catch(() => fail(400, "The request was not valid."));
  const email = String(b.email ?? "").trim().toLowerCase();
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) fail(400, "Please enter a valid email address.");
  if (b.accept_terms !== true) fail(400, "Please accept the licence terms to continue.");
  const items: CartItem[] = Array.isArray(b.items) ? b.items : [];
  if (!items.length || items.length > 20) fail(400, "Your basket is empty.");
  const ship = b.ship_to ?? {};
  for (const k of ["name", "line1", "city", "postal_code", "country"]) {
    if (!String(ship[k] ?? "").trim()) fail(400, "Please complete the delivery address.");
  }

  const reserved: string[] = [];
  let orderId: string | null = null;
  try {
    const lines: Record<string, unknown>[] = [];
    const stripeLines: Record<string, unknown>[] = [];
    let subtotal = 0;
    const templateKeys = new Set<string>();

    for (const it of items) {
      if (!isUuid(it.photograph_id) || !isUuid(it.size_id) || !isUuid(it.material_id)) fail(400, "An item in your basket is not valid.");
      const qty = it.edition_id ? 1 : Math.min(Math.max(Math.floor(Number(it.quantity ?? 1)), 1), 10);
      const { data: photo } = await admin.from("photographs").select("id,title,artist_id,is_mature,status").eq("id", it.photograph_id).maybeSingle();
      if (!photo || photo.status !== "published") fail(400, "A photograph in your basket is no longer available.");
      if (photo!.is_mature && b.adult_confirmed !== true) fail(400, "Please confirm you are 18 or older.");

      // The price always comes from the database, never from the browser.
      const { data: price, error: priceErr } = await admin.rpc("quote_unit_price", {
        p_photo: it.photograph_id, p_size: it.size_id, p_material: it.material_id,
        p_frame: it.frame_id ?? null, p_edition: it.edition_id ?? null,
      });
      if (priceErr || typeof price !== "number") fail(400, priceErr?.message ?? "That option is not available.");

      let printId: string | null = null, edition = "";
      if (it.edition_id) {
        const { data: ep, error: epErr } = await admin.rpc("reserve_edition_print", { p_edition: it.edition_id, p_minutes: 40 });
        if (epErr || !ep?.id) fail(409, "Sorry, that signed edition has just sold out.");
        printId = ep.id; reserved.push(ep.id);
        const { data: ed } = await admin.from("editions").select("edition_size").eq("id", it.edition_id).maybeSingle();
        edition = `Edition ${ep.number} of ${ed?.edition_size ?? ""}`.trim();
      }
      const [{ data: size }, { data: mat }, frame] = await Promise.all([
        admin.from("print_sizes").select("label").eq("id", it.size_id).maybeSingle(),
        admin.from("materials").select("name").eq("id", it.material_id).maybeSingle(),
        it.frame_id ? admin.from("frame_options").select("name").eq("id", it.frame_id).maybeSingle() : Promise.resolve({ data: null }),
      ]);
      const options = [size?.label, mat?.name, frame.data?.name ? frame.data.name + " frame" : "Unframed", edition].filter(Boolean).join(", ");
      const title = photo!.title + (printId ? " (signed)" : "");
      subtotal += price * qty;
      templateKeys.add(printId ? "signed_edition" : "open_print");
      lines.push({
        photograph_id: it.photograph_id, artist_id: photo!.artist_id, size_id: it.size_id, material_id: it.material_id,
        frame_id: it.frame_id ?? null, edition_print_id: printId, quantity: qty, unit_price_cents: price,
        title_snapshot: title, options_snapshot: { summary: options },
      });
      stripeLines.push({ quantity: qty, price_data: { currency: "usd", unit_amount: price, product_data: { name: title, description: options } } });
    }

    let { data: customer } = await admin.from("customers").select("id,full_name").eq("email", email).maybeSingle();
    if (!customer) {
      const ins = await admin.from("customers").insert({ email, full_name: String(b.name ?? ship.name ?? "").trim() || null }).select("id,full_name").single();
      if (ins.error) fail(500, "We could not start your order. Please try again.");
      customer = ins.data;
    }

    const ord = await admin.from("orders").insert({
      customer_id: customer!.id, ship_to: ship, subtotal_cents: subtotal, total_cents: subtotal, adult_confirmed: b.adult_confirmed === true,
    }).select("id,order_number").single();
    if (ord.error || !ord.data) fail(500, "We could not start your order. Please try again.");
    const order = ord.data!;
    orderId = order.id;
    const li = await admin.from("order_items").insert(lines.map((l) => ({ ...l, order_id: orderId })));
    if (li.error) fail(500, "We could not start your order. Please try again.");

    // Record that the buyer agreed to the licence terms on offer right now.
    const { data: tpls } = await admin.from("licence_templates").select("id,key").eq("status", "active").in("key", [...templateKeys]);
    if (tpls?.length) {
      await admin.from("licence_acceptances").insert(tpls.map((t) => ({
        order_id: orderId, customer_id: customer!.id, template_id: t.id,
        ip: (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || null,
        user_agent: (req.headers.get("user-agent") ?? "").slice(0, 300),
      })));
    }

    const res = await fetch("https://api.stripe.com/v1/checkout/sessions", {
      method: "POST",
      headers: { Authorization: `Bearer ${env("STRIPE_SECRET_KEY")}`, "Content-Type": "application/x-www-form-urlencoded" },
      body: toForm({
        mode: "payment", customer_email: email, client_reference_id: orderId, line_items: stripeLines,
        metadata: { order_id: orderId, order_number: order.order_number },
        success_url: `${SITE_URL()}/portal/?paid=${order.order_number}`,
        cancel_url: `${SITE_URL()}/?cancelled=${order.order_number}`,
        expires_at: Math.floor(Date.now() / 1000) + 31 * 60,
      }),
    });
    const session = await res.json();
    if (!res.ok || !session.url) fail(502, "The payment page could not be opened. Please try again.");
    await admin.from("orders").update({ stripe_checkout_session_id: session.id }).eq("id", orderId);
    return json({ url: session.url, order_number: order.order_number });
  } catch (e) {
    await releasePrints(reserved);
    if (orderId) await admin.from("orders").update({ status: "cancelled" }).eq("id", orderId).eq("status", "pending_payment");
    throw e;
  }
}

// ------------------------------------------------------------------ Stripe webhook
async function stripeWebhook(req: Request) {
  if (!env("STRIPE_WEBHOOK_SECRET")) fail(503, "Payments are not connected yet.");
  const payload = await req.text();
  if (!(await verifyStripeSignature(payload, req.headers.get("stripe-signature"), env("STRIPE_WEBHOOK_SECRET")))) fail(400, "Signature check failed.");
  const event = JSON.parse(payload);
  const s = event.data?.object ?? {};
  const orderId = s.metadata?.order_id;
  if (!isUuid(orderId)) return json({ received: true, ignored: "no order" });

  const paid = (event.type === "checkout.session.completed" && s.payment_status === "paid") || event.type === "checkout.session.async_payment_succeeded";
  if (paid) {
    // Only an order still awaiting payment moves, so a repeated event does nothing.
    const { data: moved } = await admin.from("orders").update({
      status: "paid", stripe_payment_intent_id: typeof s.payment_intent === "string" ? s.payment_intent : null,
      tax_cents: s.total_details?.amount_tax ?? 0, total_cents: s.amount_total ?? undefined,
    }).eq("id", orderId).eq("status", "pending_payment").select("id");
    if (moved?.length) {
      // Best effort straight away. The scheduled sweep catches anything missed.
      try { await issueLicences(5); await sendEmails(10); } catch (e) { console.error("post-payment work failed", e); }
    }
    return json({ received: true, paid: !!moved?.length });
  }
  if (event.type === "checkout.session.expired" || event.type === "checkout.session.async_payment_failed") {
    const { data: its } = await admin.from("order_items").select("edition_print_id").eq("order_id", orderId).not("edition_print_id", "is", null);
    const { data: moved } = await admin.from("orders").update({ status: "cancelled" }).eq("id", orderId).eq("status", "pending_payment").select("id");
    if (moved?.length) await releasePrints((its ?? []).map((i) => i.edition_print_id));
    return json({ received: true, cancelled: !!moved?.length });
  }
  return json({ received: true });
}

// ------------------------------------------------------------------ licence documents
async function issueLicences(limit = 10) {
  const { data: signer } = await admin.from("settings").select("value").eq("key", "licence_signatory").maybeSingle();
  const signedBy = typeof signer?.value === "string" ? signer.value : "White Light Photo Works";
  const done: string[] = [], errors: string[] = [];
  for (let i = 0; i < limit; i++) {
    const { data: g, error } = await admin.rpc("claim_pending_licence");
    if (error) { errors.push(error.message); break; }
    if (!g?.id) break;
    try {
      const issuedOn = new Date().toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric", timeZone: "America/Chicago" });
      const pdf = await renderLicencePdf({ title: g.title, body: g.body, licenceNumber: g.licence_number, signedBy, issuedOn });
      const path = `${g.customer_id}/${g.licence_number}.pdf`;
      const up = await admin.storage.from("licences").upload(path, pdf, { contentType: "application/pdf", upsert: true });
      if (up.error) throw new Error(up.error.message);
      const upd = await admin.from("licence_grants").update({
        status: "issued", document_bucket: "licences", document_path: path, document_sha256: await sha256Hex(pdf), signed_by: signedBy,
      }).eq("id", g.id).eq("status", "pending");
      if (upd.error) throw new Error(upd.error.message);
      done.push(g.licence_number);
    } catch (e) { errors.push(`${g.licence_number}: ${(e as Error).message}`); }
  }
  return { issued: done, errors };
}

async function licenceLink(req: Request, url: URL) {
  const c = await caller(req);
  if (!c) fail(401, "Please sign in.");
  const id = url.searchParams.get("id");
  if (!isUuid(id)) fail(400, "That licence was not found.");
  const { data: g } = await admin.from("licence_grants").select("id,status,document_bucket,document_path,customer_id,customers(user_id)").eq("id", id).maybeSingle();
  // deno-lint-ignore no-explicit-any
  const ownerOfIt = (g as any)?.customers?.user_id === c!.id;
  if (!g || (c!.role !== "owner" && !ownerOfIt)) fail(404, "That licence was not found.");
  if (g!.status !== "issued" || !g!.document_path) fail(409, "This licence document is still being prepared.");
  const { data: signed, error } = await admin.storage.from(g!.document_bucket ?? "licences").createSignedUrl(g!.document_path!, 300);
  if (error || !signed?.signedUrl) fail(500, "The document could not be opened. Please try again.");
  return json({ url: signed!.signedUrl, expires_in_seconds: 300 });
}

// ------------------------------------------------------------------ emails
async function emailData(row: { order_id: string | null; template: string; dedupe_key: string }): Promise<EmailData> {
  const { data: o } = await admin.from("orders").select("order_number,total_cents,customers(full_name),order_items(title_snapshot,options_snapshot,quantity,unit_price_cents)").eq("id", row.order_id).maybeSingle();
  // deno-lint-ignore no-explicit-any
  const order = o as any;
  const d: EmailData = {
    customerName: order?.customers?.full_name ?? "",
    orderNumber: order?.order_number ?? "",
    totalCents: order?.total_cents ?? 0,
    // deno-lint-ignore no-explicit-any
    items: (order?.order_items ?? []).map((i: any) => ({ title: i.title_snapshot, options: i.options_snapshot?.summary ?? "", quantity: i.quantity, priceCents: i.unit_price_cents })),
    portalUrl: `${SITE_URL()}/portal/`,
  };
  if (row.template === "licence_issued" && isUuid(row.dedupe_key)) {
    const { data: g } = await admin.from("licence_grants").select("licence_number,title").eq("id", row.dedupe_key).maybeSingle();
    if (g) d.licence = { number: g.licence_number, title: g.title };
  } else if (isUuid(row.dedupe_key)) {
    const { data: s } = await admin.from("shipments").select("carrier,tracking_number,tracking_url").eq("id", row.dedupe_key).maybeSingle();
    if (s) d.tracking = { carrier: s.carrier ?? undefined, number: s.tracking_number ?? undefined, url: s.tracking_url ?? undefined };
  }
  return d;
}

const toBase64 = (bytes: Uint8Array) => { let s = ""; for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000)); return btoa(s); };

async function sendEmails(limit = 20) {
  if (!env("RESEND_API_KEY") || !env("EMAIL_FROM")) return { skipped: "Email sending is not connected yet.", sent: 0 };
  const { data: rows } = await admin.from("email_log").select("id,order_id,template,dedupe_key,to_email").eq("status", "queued").order("created_at").limit(limit);
  let sent = 0; const errors: string[] = [];
  for (const row of rows ?? []) {
    try {
      const d = await emailData(row);
      const mail = renderEmail(row.template, d);
      const attachments: { filename: string; content: string }[] = [];
      if (row.template === "licence_issued" && isUuid(row.dedupe_key)) {
        const { data: g } = await admin.from("licence_grants").select("licence_number,document_bucket,document_path").eq("id", row.dedupe_key).maybeSingle();
        if (g?.document_path) {
          const file = await admin.storage.from(g.document_bucket ?? "licences").download(g.document_path);
          if (file.data) attachments.push({ filename: `${g.licence_number}.pdf`, content: toBase64(new Uint8Array(await file.data.arrayBuffer())) });
        }
      }
      const res = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { Authorization: `Bearer ${env("RESEND_API_KEY")}`, "Content-Type": "application/json" },
        body: JSON.stringify({ from: env("EMAIL_FROM"), to: [row.to_email], subject: mail.subject, html: mail.html, text: mail.text, attachments: attachments.length ? attachments : undefined }),
      });
      const out = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(out?.message ?? `email service returned ${res.status}`);
      await admin.from("email_log").update({ status: "sent", sent_at: new Date().toISOString(), provider_message_id: out.id ?? null, error: null }).eq("id", row.id);
      sent++;
    } catch (e) {
      const msg = (e as Error).message.slice(0, 500);
      errors.push(msg);
      await admin.from("email_log").update({ status: "failed", error: msg }).eq("id", row.id);
    }
  }
  return { sent, errors };
}

// ------------------------------------------------------------------ router
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const url = new URL(req.url);
  const route = url.pathname.replace(/\/+$/, "").split("/").pop() ?? "";
  try {
    if (req.method === "GET" && route === "health") return json({ ok: true });
    if (req.method === "POST" && route === "checkout") return await checkout(req);
    if (req.method === "POST" && route === "stripe-webhook") return await stripeWebhook(req);
    if (req.method === "GET" && route === "licence-link") return await licenceLink(req, url);
    if (req.method === "POST" && route === "issue-licences") { await requireOwnerOrCron(req); return json(await issueLicences()); }
    if (req.method === "POST" && route === "send-emails") { await requireOwnerOrCron(req); return json(await sendEmails()); }
    if (req.method === "POST" && route === "sweep") {
      await requireOwnerOrCron(req);
      const licences = await issueLicences();
      return json({ licences, emails: await sendEmails() });
    }
    if (req.method === "GET" && route === "email-preview") {
      await requireOwnerOrCron(req);
      const t = url.searchParams.get("template") ?? "";
      if (!(EMAIL_TEMPLATES as readonly string[]).includes(t)) fail(400, "Unknown template.");
      const mail = renderEmail(t, { ...SAMPLE_EMAIL_DATA, portalUrl: `${SITE_URL()}/portal/` });
      return json({ template: t, subject: mail.subject, html: mail.html, templates: EMAIL_TEMPLATES });
    }
    if (req.method === "GET" && route === "setup-status") {
      await requireOwnerOrCron(req);
      return json({
        payments: !!env("STRIPE_SECRET_KEY"), payment_confirmation: !!env("STRIPE_WEBHOOK_SECRET"),
        email: !!env("RESEND_API_KEY") && !!env("EMAIL_FROM"),
        scheduled_sweep: (await admin.rpc("sweep_is_scheduled")).data === true,
        site_url: SITE_URL(), email_templates: EMAIL_TEMPLATES,
      });
    }
    return json({ error: "Not found." }, 404);
  } catch (e) {
    if (e instanceof HttpError) return json({ error: e.message }, e.status);
    console.error(e);
    return json({ error: "Something went wrong. Please try again." }, 500);
  }
});
