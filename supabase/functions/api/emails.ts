// Customer email templates. Plain functions with no platform dependencies so they can be tested anywhere.

export type EmailItem = { title: string; options: string; quantity: number; priceCents: number };
export type EmailData = {
  customerName: string;
  orderNumber: string;
  items: EmailItem[];
  totalCents: number;
  portalUrl: string;
  tracking?: { carrier?: string; number?: string; url?: string };
  licence?: { number: string; title: string };
};

export const EMAIL_TEMPLATES = [
  "order_confirmation", "licence_issued", "order_shipped", "order_delivered", "delivery_problem",
] as const;

const esc = (s: unknown) =>
  String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const money = (c: number) => "$" + (c / 100).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const safeUrl = (u?: string) => (u && /^https:\/\//.test(u) ? u : "");

function itemsTable(d: EmailData): string {
  const rows = d.items.map((i) =>
    `<tr><td style="padding:10px 0;border-bottom:1px solid #e6e3dc"><strong style="font-weight:600">${esc(i.title)}</strong><br><span style="color:#6b7078;font-size:13px">${esc(i.options)}${i.quantity > 1 ? " &middot; Qty " + i.quantity : ""}</span></td>` +
    `<td align="right" style="padding:10px 0;border-bottom:1px solid #e6e3dc;white-space:nowrap">${money(i.priceCents * i.quantity)}</td></tr>`).join("");
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:18px 0 6px">${rows}` +
    `<tr><td style="padding:12px 0"><strong>Total</strong></td><td align="right" style="padding:12px 0"><strong>${money(d.totalCents)}</strong></td></tr></table>`;
}

function button(label: string, url: string): string {
  const u = safeUrl(url);
  if (!u) return "";
  return `<p style="margin:24px 0"><a href="${esc(u)}" style="background:#0b0e12;color:#f3f1ec;text-decoration:none;padding:13px 24px;border-radius:999px;display:inline-block;font-weight:600">${esc(label)}</a></p>`;
}

function layout(heading: string, inner: string): string {
  return `<!doctype html><html><body style="margin:0;background:#f3f1ec;font-family:Helvetica,Arial,sans-serif;color:#1b1f25;line-height:1.55">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:28px 14px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;background:#ffffff">
<tr><td style="background:#0b0e12;padding:22px 28px;color:#f3f1ec;font-family:Georgia,serif;font-size:19px">White Light <span style="color:#e7b27a">Photo Works</span></td></tr>
<tr><td style="padding:30px 28px 10px"><h1 style="font-family:Georgia,serif;font-weight:400;font-size:26px;line-height:1.2;margin:0 0 14px">${esc(heading)}</h1>${inner}</td></tr>
<tr><td style="padding:18px 28px 28px;color:#6b7078;font-size:12px;border-top:1px solid #e6e3dc">&copy; White Light Photo Works. All photographs are protected by copyright. You are receiving this because of an order placed with us.</td></tr>
</table></td></tr></table></body></html>`;
}

export function renderEmail(template: string, d: EmailData): { subject: string; html: string; text: string } {
  const hi = `<p style="margin:0 0 12px">Hello ${esc(d.customerName || "there")},</p>`;
  const order = `order ${d.orderNumber}`;
  const track = d.tracking?.number
    ? `<p style="margin:0 0 12px">${esc(d.tracking.carrier || "Carrier")} tracking number: <strong>${esc(d.tracking.number)}</strong></p>` : "";
  switch (template) {
    case "order_confirmation":
      return {
        subject: `We have your order ${d.orderNumber}`,
        html: layout("Thank you for your order", hi +
          `<p style="margin:0 0 12px">Your payment is confirmed and your print is going into production. Each print is made to order.</p>` +
          itemsTable(d) +
          `<p style="margin:0 0 12px">Your purchase licence, which sets out what you have bought and how the image may be used, will follow in a separate email. It is also kept in your account.</p>` +
          button("View your order", d.portalUrl)),
        text: `Thank you for your order. We have ${order} and your print is going into production. Total ${money(d.totalCents)}. View it at ${d.portalUrl}`,
      };
    case "licence_issued":
      return {
        subject: `Your purchase licence ${d.licence?.number ?? ""} for ${order}`.replace("  ", " "),
        html: layout("Your purchase licence", hi +
          `<p style="margin:0 0 12px">Attached is your signed licence <strong>${esc(d.licence?.number)}</strong>: ${esc(d.licence?.title)}.</p>` +
          `<p style="margin:0 0 12px">It records what you purchased and how the image may be used. Please keep it with the print. You can download it again at any time from your account.</p>` +
          button("Open your account", d.portalUrl)),
        text: `Your signed purchase licence ${d.licence?.number ?? ""} for ${order} is attached. You can download it again from your account: ${d.portalUrl}`,
      };
    case "order_shipped":
      return {
        subject: `Your order ${d.orderNumber} is on its way`,
        html: layout("Your print has shipped", hi +
          `<p style="margin:0 0 12px">Good news. Your order has been handed to the carrier.</p>` + track +
          button("Track your parcel", d.tracking?.url || d.portalUrl)),
        text: `Your ${order} has shipped. ${d.tracking?.number ? "Tracking: " + d.tracking.number + ". " : ""}${d.tracking?.url || d.portalUrl}`,
      };
    case "order_delivered":
      return {
        subject: `Your order ${d.orderNumber} has been delivered`,
        html: layout("Your print has arrived", hi +
          `<p style="margin:0 0 12px">The carrier reports that your order has been delivered. We hope it looks right at home.</p>` +
          `<p style="margin:0 0 12px">If anything arrived damaged, tell us within 14 days from your account and we will replace it with the same piece.</p>` +
          button("Report a problem", d.portalUrl)),
        text: `Your ${order} has been delivered. If anything arrived damaged, report it from your account: ${d.portalUrl}`,
      };
    case "delivery_problem":
      return {
        subject: `A delivery problem with your order ${d.orderNumber}`,
        html: layout("There is a problem with your delivery", hi +
          `<p style="margin:0 0 12px">The carrier has reported a problem delivering your order. We are looking into it and will contact you if we need anything from you.</p>` + track +
          button("View your order", d.portalUrl)),
        text: `The carrier reported a problem delivering ${order}. We are looking into it. ${d.portalUrl}`,
      };
    default:
      throw new Error("unknown email template: " + template);
  }
}

export const SAMPLE_EMAIL_DATA: EmailData = {
  customerName: "Sample Buyer",
  orderNumber: "WL-1001",
  items: [
    { title: "Sample Photograph", options: "16 x 24 in, Lustre, Black frame", quantity: 1, priceCents: 32500 },
    { title: "Sample Photograph (signed)", options: "24 x 36 in, Fine art matte, Unframed, Edition 12 of 200", quantity: 1, priceCents: 84000 },
  ],
  totalCents: 116500,
  portalUrl: "https://example.com/portal/",
  tracking: { carrier: "UPS", number: "1Z999AA10123456784", url: "https://example.com/track" },
  licence: { number: "WLL-5001", title: "Print Purchase and Use Licence" },
};
