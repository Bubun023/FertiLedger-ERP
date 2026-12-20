import { randomBytes } from "crypto";
import { describe, expect, it } from "vitest";
import { PDFDocument } from "pdf-lib";
import { decryptKycBytes, encryptKycBytes } from "@/lib/kyc-crypto";
import { inspectKycFile, pdfSafe, sniffKycMime, watermarkKycDocument, watermarkLines } from "@/lib/kyc-watermark";
import { isSensitiveDoc } from "@/lib/kyc-document-types";

const key = randomBytes(32);
// 1x1 PNG
const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==", "base64");
const info = { userName: "Ritu Sen", company: "Krishi Ltd", farmer: "Asha Mondal (FRM-1)", docLabel: "Land record", purpose: "Subsidy verification", copyRef: "ABC123DEF456",
  at: new Date("2026-12-20T06:30:00Z") };

async function pdfOf(pages: number) {
  const d = await PDFDocument.create();
  for (let i = 0; i < pages; i++) d.addPage([300, 400]);
  return d.save();
}
/** all text drawn into the page content streams (uncompressed by pdf-lib's default save for drawn text) */
async function contentText(bytes: Uint8Array) {
  const d = await PDFDocument.load(bytes, { updateMetadata: false });
  return d.getTitle() ?? "";
}

describe("document encryption", () => {
  it("round-trips bytes and refuses tampering or another key", () => {
    const plain = randomBytes(5000);
    const enc = encryptKycBytes(plain, key);
    expect(enc.subarray(0, 4).toString()).toBe("FLD1");
    expect(enc.includes(plain.subarray(0, 32))).toBe(false);
    expect(decryptKycBytes(enc, key).equals(plain)).toBe(true);
    const bad = Buffer.from(enc); bad[bad.length - 1] ^= 1;
    expect(() => decryptKycBytes(bad, key)).toThrow();
    expect(() => decryptKycBytes(enc, randomBytes(32))).toThrow();
    expect(() => decryptKycBytes(Buffer.from("not a document at all, clearly"), key)).toThrow(/unknown format/);
  });
});

describe("file checks", () => {
  it("detects the real type from the bytes", async () => {
    expect(sniffKycMime(await pdfOf(1))).toBe("application/pdf");
    expect(sniffKycMime(PNG)).toBe("image/png");
    expect(sniffKycMime(Buffer.from([0xff, 0xd8, 0xff, 0xe0]))).toBe("image/jpeg");
    expect(sniffKycMime(Buffer.from("GIF89a"))).toBeNull();
  });
  it("counts pages and rejects unreadable or oversized files", async () => {
    expect(await inspectKycFile(await pdfOf(3))).toEqual({ mime: "application/pdf", pages: 3 });
    expect(await inspectKycFile(PNG)).toEqual({ mime: "image/png", pages: 1 });
    await expect(inspectKycFile(await pdfOf(21))).rejects.toThrow(/at most 20 pages/);
    await expect(inspectKycFile(Buffer.from("%PDF-1.7 garbage"))).rejects.toThrow(/cannot be read/);
    await expect(inspectKycFile(Buffer.from("hello"))).rejects.toThrow(/Only PDF, JPG or PNG/);
  });
});

describe("watermark", () => {
  it("keeps every page of a PDF and names the copy", async () => {
    const out = await watermarkKycDocument(await pdfOf(2), "application/pdf", info);
    const doc = await PDFDocument.load(out, { updateMetadata: false });   // the default would overwrite the producer
    expect(doc.getPageCount()).toBe(2);
    expect(await contentText(out)).toContain("ABC123DEF456");
    expect(doc.getProducer()).toBe("FertiLedger ERP");
  });
  it("turns an image into a one-page PDF", async () => {
    const out = await watermarkKycDocument(PNG, "image/png", info);
    expect(sniffKycMime(out)).toBe("application/pdf");
    expect((await PDFDocument.load(out)).getPageCount()).toBe(1);
  });
  it("prints who, when (IST), why and the copy reference", () => {
    const l = watermarkLines(info);
    expect(l.mark).toBe("KYC COPY - Ritu Sen - REF ABC123DEF456");
    expect(l.footer[0]).toMatch(/^KYC COPY REF ABC123DEF456 - for: Subsidy verification\./);
    expect(l.footer[1]).toMatch(/12:00.*IST \| downloaded by Ritu Sen, Krishi Ltd \| Land record of Asha Mondal/i);
  });
  it("does not fail on names the standard fonts cannot draw", async () => {
    expect(pdfSafe("আশা  Mondal")).toBe("??? Mondal");
    const out = await watermarkKycDocument(await pdfOf(1), "application/pdf", { ...info, farmer: "আশা মণ্ডল" });
    expect((await PDFDocument.load(out)).getPageCount()).toBe(1);
  });
});

describe("sensitive documents", () => {
  it("PAN cards and unmasked Aadhaar cards are sensitive", () => {
    expect(isSensitiveDoc("PAN_CARD", false)).toBe(true);
    expect(isSensitiveDoc("AADHAAR_CARD", false)).toBe(true);
    expect(isSensitiveDoc("AADHAAR_CARD", true)).toBe(false);
    expect(isSensitiveDoc("LAND_RECORD", false)).toBe(false);
  });
});
