// KYC document checks and watermarking (migration 064). SERVER ONLY (pulled in by server actions).
//
// Every download is a NEW PDF: an uploaded PDF keeps its pages, an uploaded JPG / PNG becomes a page. Each page gets
// a diagonal repeated "KYC COPY" mark and a footer naming the user, company, date and time, farmer, purpose and a
// copy reference (the access-log entry), so a leaked copy can be traced. The stored original is never changed.
import { PDFDocument, StandardFonts, degrees, rgb, type PDFFont, type PDFPage } from "pdf-lib";
import { KYC_DOC_MAX_PAGES } from "./kyc-document-types";

export type KycMime = "application/pdf" | "image/jpeg" | "image/png";

/** Real file type from the first bytes (the browser's type is not trusted). */
export function sniffKycMime(b: Uint8Array): KycMime | null {
  if (b.length >= 5 && b[0] === 0x25 && b[1] === 0x50 && b[2] === 0x44 && b[3] === 0x46 && b[4] === 0x2d) return "application/pdf"; // %PDF-
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return "image/jpeg";
  if (b.length >= 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47 && b[4] === 0x0d && b[5] === 0x0a && b[6] === 0x1a && b[7] === 0x0a) return "image/png";
  return null;
}

/** Checks an upload can be watermarked later; returns its type and page count, or throws a message for the user. */
export async function inspectKycFile(bytes: Uint8Array): Promise<{ mime: KycMime; pages: number }> {
  const mime = sniffKycMime(bytes);
  if (!mime) throw new Error("Only PDF, JPG or PNG files can be uploaded");
  if (mime === "application/pdf") {
    let pages: number;
    try {
      const doc = await PDFDocument.load(bytes, { updateMetadata: false });
      pages = doc.getPageCount();
      doc.getPages().forEach((p) => p.getCropBox());   // a page tree the watermark step can walk
    } catch (e) {
      if (e instanceof Error && /encrypt/i.test(e.message)) throw new Error("This PDF is password-protected: upload an unprotected copy");
      throw new Error("This PDF cannot be read (damaged or unsupported)");
    }
    if (pages < 1) throw new Error("This PDF has no pages");
    if (pages > KYC_DOC_MAX_PAGES) throw new Error(`A document can have at most ${KYC_DOC_MAX_PAGES} pages`);
    return { mime, pages };
  }
  try {
    const doc = await PDFDocument.create();
    if (mime === "image/jpeg") await doc.embedJpg(bytes); else await doc.embedPng(bytes);
  } catch {
    throw new Error("This image cannot be read (damaged or unsupported format)");
  }
  return { mime, pages: 1 };
}

export interface WatermarkInfo {
  userName: string; company: string; farmer: string; docLabel: string; purpose: string; copyRef: string; at?: Date;
}

/** Standard PDF fonts only cover Latin text: anything else becomes "?" rather than failing the download. */
export const pdfSafe = (s: string) => s.replace(/[^\x20-\x7e]/g, "?").replace(/\s+/g, " ").trim();

function fit(text: string, font: PDFFont, size: number, width: number): string {
  if (font.widthOfTextAtSize(text, size) <= width) return text;
  let t = text;
  while (t.length > 1 && font.widthOfTextAtSize(t + "...", size) > width) t = t.slice(0, -1);
  return t + "...";
}

export function watermarkLines(info: WatermarkInfo): { mark: string; footer: [string, string] } {
  const at = new Intl.DateTimeFormat("en-IN", { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" }).format(info.at ?? new Date());
  // the copy reference leads both footer lines and the diagonal mark: if anything is cut off, it is the tail
  return {
    mark: pdfSafe(`KYC COPY - ${info.userName} - REF ${info.copyRef}`),
    footer: [
      pdfSafe(`KYC COPY REF ${info.copyRef} - for: ${info.purpose}. Not valid for any other purpose.`),
      pdfSafe(`${at} IST | downloaded by ${info.userName}, ${info.company} | ${info.docLabel} of ${info.farmer}`),
    ],
  };
}

function stamp(page: PDFPage, font: PDFFont, bold: PDFFont, lines: ReturnType<typeof watermarkLines>) {
  const box = page.getCropBox();
  const { x: x0, y: y0, width: w, height: h } = box;
  // diagonal repeated mark across the whole page
  const size = Math.max(9, Math.min(18, w / 34));
  const tw = bold.widthOfTextAtSize(lines.mark, size);
  const stepX = tw + size * 4;
  const stepY = size * 7;
  for (let y = y0 - h; y < y0 + h * 1.5; y += stepY) {
    for (let x = x0 - w; x < x0 + w * 1.5; x += stepX) {
      page.drawText(lines.mark, { x, y, size, font: bold, color: rgb(0.55, 0.1, 0.1), opacity: 0.16, rotate: degrees(32) });
    }
  }
  // footer band with the full details
  const fs = Math.max(5.5, Math.min(8, w / 75));
  const band = fs * 3.6;
  page.drawRectangle({ x: x0, y: y0, width: w, height: band, color: rgb(1, 1, 1), opacity: 0.88 });
  page.drawText(fit(lines.footer[0], bold, fs, w - 16), { x: x0 + 8, y: y0 + fs * 2.1, size: fs, font: bold, color: rgb(0.55, 0.1, 0.1) });
  page.drawText(fit(lines.footer[1], font, fs, w - 16), { x: x0 + 8, y: y0 + fs * 0.8, size: fs, font, color: rgb(0.15, 0.15, 0.15) });
}

/** Builds the watermarked PDF that the user downloads. */
export async function watermarkKycDocument(bytes: Uint8Array, mime: KycMime, info: WatermarkInfo): Promise<Uint8Array> {
  let doc: PDFDocument;
  if (mime === "application/pdf") {
    doc = await PDFDocument.load(bytes, { updateMetadata: false });
  } else {
    doc = await PDFDocument.create();
    const img = mime === "image/jpeg" ? await doc.embedJpg(bytes) : await doc.embedPng(bytes);
    const landscape = img.width > img.height;
    const [pw, ph] = landscape ? [841.89, 595.28] : [595.28, 841.89];
    const page = doc.addPage([pw, ph]);
    const margin = 24, footer = 34;
    const scale = Math.min((pw - margin * 2) / img.width, (ph - margin * 2 - footer) / img.height, 1.5);
    const iw = img.width * scale, ih = img.height * scale;
    page.drawImage(img, { x: (pw - iw) / 2, y: footer + (ph - footer - ih) / 2, width: iw, height: ih });
  }
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const lines = watermarkLines(info);
  for (const page of doc.getPages()) stamp(page, font, bold, lines);
  doc.setTitle(pdfSafe(`${info.docLabel} - ${info.farmer} (KYC copy ${info.copyRef})`));
  doc.setSubject(lines.footer[0]);
  doc.setKeywords(["KYC copy", `ref ${info.copyRef}`]);
  doc.setProducer("FertiLedger ERP");
  doc.setCreator("FertiLedger ERP");
  return doc.save();
}
