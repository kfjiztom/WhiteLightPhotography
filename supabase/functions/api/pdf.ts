// Turns the frozen licence wording into a PDF.
import { PDFDocument, StandardFonts, rgb } from "npm:pdf-lib@1.17.1";

export type LicenceDoc = { title: string; body: string; licenceNumber: string; signedBy: string; issuedOn: string };

// The built-in PDF fonts only cover Western characters. Map the common extras and drop the rest.
function clean(s: string): string {
  return s.replace(/[‘’]/g, "'").replace(/[“”]/g, '"').replace(/[–—]/g, "-")
    .replace(/…/g, "...").replace(/\t/g, "  ").replace(/[^\x20-\x7E\xA0-\xFF\n]/g, "?");
}

export async function renderLicencePdf(d: LicenceDoc): Promise<Uint8Array> {
  const pdf = await PDFDocument.create();
  pdf.setTitle(`${d.title} ${d.licenceNumber}`);
  pdf.setAuthor("White Light Photo Works");
  pdf.setSubject("Purchase and use licence");
  const body = await pdf.embedFont(StandardFonts.TimesRoman);
  const bold = await pdf.embedFont(StandardFonts.TimesRomanBold);
  const W = 612, H = 792, M = 64, size = 11, lead = 15.5, maxW = W - 2 * M;
  const ink = rgb(0.07, 0.08, 0.1), grey = rgb(0.42, 0.44, 0.47);
  let page = pdf.addPage([W, H]);
  let y = H - M;
  const need = (h: number) => { if (y - h < M + 24) { page = pdf.addPage([W, H]); y = H - M; } };

  const wrap = (text: string, font: typeof body, fs: number): string[] => {
    const out: string[] = [];
    let line = "";
    for (const word of text.split(" ")) {
      const next = line ? line + " " + word : word;
      if (font.widthOfTextAtSize(next, fs) > maxW && line) { out.push(line); line = word; } else line = next;
    }
    out.push(line);
    return out;
  };

  const lines = clean(d.body).split("\n");
  lines.forEach((raw, i) => {
    const text = raw.trimEnd();
    if (!text) { y -= lead * 0.55; return; }
    const isTitle = i === 0;
    const isHeading = /^\d+\.\s/.test(text);
    const font = isTitle || isHeading ? bold : body;
    const fs = isTitle ? 15 : size;
    if (isHeading) { need(lead * 3); y -= 4; }
    for (const l of wrap(text, font, fs)) {
      need(lead);
      page.drawText(l, { x: M, y: y - fs, size: fs, font, color: ink });
      y -= isTitle ? 22 : lead;
    }
  });

  need(96);
  y -= 22;
  page.drawLine({ start: { x: M, y }, end: { x: M + 230, y }, thickness: 0.7, color: ink });
  y -= 16;
  page.drawText(clean(d.signedBy), { x: M, y, size: 12, font: bold, color: ink });
  y -= 15;
  page.drawText(clean(`Signed electronically on ${d.issuedOn}`), { x: M, y, size: 10, font: body, color: grey });

  const pages = pdf.getPages();
  pages.forEach((p, i) => {
    p.drawText(clean(`Licence ${d.licenceNumber}  |  White Light Photo Works  |  Page ${i + 1} of ${pages.length}`),
      { x: M, y: 36, size: 8.5, font: body, color: grey });
  });
  return await pdf.save();
}
