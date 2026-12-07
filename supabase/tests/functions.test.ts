// Tests for the email templates, licence PDF and Stripe helpers.
// Needs pdf-lib installed and the npm: import mapped to it. See README.
import { renderEmail, EMAIL_TEMPLATES, SAMPLE_EMAIL_DATA } from "../functions/api/emails.ts";
import { renderLicencePdf } from "../functions/api/pdf.ts";
import { verifyStripeSignature, toForm, sha256Hex } from "../functions/api/stripe.ts";
import { createHmac } from "node:crypto";
let fails = 0; const ok = (c: boolean, m: string) => { console.log((c ? "PASS " : "FAIL ") + m); if (!c) fails++; };

for (const t of EMAIL_TEMPLATES) {
  const e = renderEmail(t, SAMPLE_EMAIL_DATA);
  ok(e.subject.length > 5 && e.html.includes("White Light") && e.text.length > 20 && !e.html.includes("undefined"), `email ${t}: "${e.subject}"`);
}
const evil = renderEmail("order_confirmation", { ...SAMPLE_EMAIL_DATA, customerName: '<script>alert(1)</script>', portalUrl: "javascript:alert(1)" });
ok(!evil.html.includes("<script>alert") && !evil.html.includes('href="javascript:'), "email escapes names and refuses unsafe links");
let threw = false; try { renderEmail("nope", SAMPLE_EMAIL_DATA); } catch { threw = true; } ok(threw, "unknown template is rejected");

let body = "SIGNED LIMITED EDITION PURCHASE AND USE LICENCE\nLicence number {{licence_number}}\n\n1. Parties\nGranted to {{buyer_name}} for \"{{artwork_title}}\" by {{artist_name}}, edition {{edition_number}} of {{edition_size}}, {{size}}.\n\n" + "2. Terms\n" + "You may display the print in a private home. ".repeat(60);
const f: Record<string,string> = { licence_number: "WLL-5001", date: "December 4, 2026", order_number: "WL-1001", artist_name: "White Light Photo Works", buyer_name: "Sample Buyer “quoted” ☃", artwork_title: "Colony Under the Ice", edition_number: "12", edition_size: "200", size: "24 × 36 in", material: "Fine art matte", frame: "Unframed", quantity: "1" };
for (const [k, v] of Object.entries(f)) body = body.replaceAll(`{{${k}}}`, v);
const pdf = await renderLicencePdf({ title: "Signed Limited Edition Purchase and Use Licence", body, licenceNumber: "WLL-5001", signedBy: "White Light Photo Works", issuedOn: "December 4, 2026" });
ok(pdf.length > 1000 && Buffer.from(pdf.slice(0, 5)).toString() === "%PDF-", `licence PDF rendered, ${pdf.length} bytes`);
ok((await sha256Hex(pdf)).length === 64, "PDF fingerprint is a sha256");

const secret = "whsec_test", payload = '{"id":"evt_1","type":"checkout.session.completed"}', now = 1800000000;
const sig = (t: number, s = secret) => `t=${t},v1=${createHmac("sha256", s).update(`${t}.${payload}`).digest("hex")}`;
ok(await verifyStripeSignature(payload, sig(now), secret, now), "genuine Stripe signature accepted");
ok(!(await verifyStripeSignature(payload + " ", sig(now), secret, now)), "tampered payload rejected");
ok(!(await verifyStripeSignature(payload, sig(now, "whsec_other"), secret, now)), "wrong secret rejected");
ok(!(await verifyStripeSignature(payload, sig(now - 3600), secret, now)), "old event rejected (replay)");
ok(!(await verifyStripeSignature(payload, null, secret, now)) && !(await verifyStripeSignature(payload, "garbage", secret, now)), "missing or malformed header rejected");
const form = toForm({ mode: "payment", metadata: { order_id: "o1" }, line_items: [{ quantity: 1, price_data: { currency: "usd", unit_amount: 100, product_data: { name: "A & B" } } }] }).toString();
ok(form.includes("line_items%5B0%5D%5Bprice_data%5D%5Bproduct_data%5D%5Bname%5D=A+%26+B") && form.includes("metadata%5Border_id%5D=o1"), "Stripe form encoding of nested fields");
console.log(fails ? `${fails} FAILED` : "ALL FUNCTION TESTS PASSED"); process.exit(fails ? 1 : 0);
