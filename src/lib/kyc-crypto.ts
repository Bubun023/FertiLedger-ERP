// Farmer KYC encryption (Phase E, migration 062). SERVER ONLY: never import from a client component.
//
// * AES-256-GCM, key = base64 of 32 random bytes in the KYC_ENCRYPTION_KEY environment variable.
//   The database stores only "v1:" + base64(iv | tag | ciphertext); it never sees the number or the key.
// * Fingerprint = HMAC-SHA256 under a sub-key derived from the same key, over kind + tenant + value: lets the
//   database spot the same Aadhaar / PAN on two farmers without being able to read it.
// * Losing the key makes the stored numbers unreadable: keep a backup of it outside the app.
import { createCipheriv, createDecipheriv, createHmac, hkdfSync, randomBytes } from "crypto";

export class KycKeyError extends Error {}

const D = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9], [1, 2, 3, 4, 0, 6, 7, 8, 9, 5], [2, 3, 4, 0, 1, 7, 8, 9, 5, 6],
  [3, 4, 0, 1, 2, 8, 9, 5, 6, 7], [4, 0, 1, 2, 3, 9, 5, 6, 7, 8], [5, 9, 8, 7, 6, 0, 4, 3, 2, 1],
  [6, 5, 9, 8, 7, 1, 0, 4, 3, 2], [7, 6, 5, 9, 8, 2, 1, 0, 4, 3], [8, 7, 6, 5, 9, 3, 2, 1, 0, 4],
  [9, 8, 7, 6, 5, 4, 3, 2, 1, 0],
];
const P = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9], [1, 5, 7, 6, 2, 8, 3, 0, 9, 4], [5, 8, 0, 3, 7, 9, 6, 1, 4, 2],
  [8, 9, 1, 6, 0, 4, 3, 5, 2, 7], [9, 4, 5, 3, 1, 2, 6, 8, 7, 0], [4, 2, 8, 6, 5, 7, 3, 9, 0, 1],
  [2, 7, 9, 3, 8, 0, 6, 4, 1, 5], [7, 0, 4, 6, 9, 1, 3, 2, 5, 8],
];
const INV = [0, 4, 3, 2, 1, 5, 6, 7, 8, 9];

/** Verhoeff check digit for a string of digits (the Aadhaar checksum). */
export function verhoeffCheckDigit(digits: string): number {
  let c = 0;
  const rev = digits.split("").reverse().map(Number);
  for (let i = 0; i < rev.length; i++) c = D[c][P[(i + 1) % 8][rev[i]]];
  return INV[c];
}

function verhoeffValid(digits: string): boolean {
  let c = 0;
  const rev = digits.split("").reverse().map(Number);
  for (let i = 0; i < rev.length; i++) c = D[c][P[i % 8][rev[i]]];
  return c === 0;
}

/** Strips spaces / dashes. */
export const normaliseAadhaar = (s: string) => s.replace(/[\s-]/g, "");
export const normalisePan = (s: string) => s.replace(/\s/g, "").toUpperCase();

/** 12 digits, does not start with 0 or 1, Verhoeff checksum correct. Returns an error message or null. */
export function aadhaarError(raw: string): string | null {
  const a = normaliseAadhaar(raw);
  if (!/^\d{12}$/.test(a)) return "Aadhaar must be 12 digits";
  if (/^[01]/.test(a)) return "Aadhaar numbers do not start with 0 or 1";
  if (!verhoeffValid(a)) return "This is not a valid Aadhaar number (checksum failed): check the digits";
  return null;
}

export function panError(raw: string): string | null {
  return /^[A-Z]{5}[0-9]{4}[A-Z]$/.test(normalisePan(raw)) ? null : "PAN must look like ABCDE1234F";
}

/** Masks a PAN to XXXXXX + the last 4 characters (e.g. XXXXXX234F). */
export const maskPan = (pan: string) => "XXXXXX" + normalisePan(pan).slice(6);

export function kycKey(env: string | undefined = process.env.KYC_ENCRYPTION_KEY): Buffer {
  if (!env) throw new KycKeyError("KYC encryption is not set up on the server (KYC_ENCRYPTION_KEY). Full Aadhaar / PAN cannot be stored or shown.");
  const key = Buffer.from(env, "base64");
  if (key.length !== 32) throw new KycKeyError("KYC_ENCRYPTION_KEY must be 32 random bytes, base64-encoded.");
  return key;
}

export function encryptKyc(plain: string, key: Buffer): string {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", key, iv);
  const ct = Buffer.concat([cipher.update(plain, "utf8"), cipher.final()]);
  return "v1:" + Buffer.concat([iv, cipher.getAuthTag(), ct]).toString("base64");
}

export function decryptKyc(stored: string, key: Buffer): string {
  if (!stored.startsWith("v1:")) throw new Error("The stored number is in an unknown format");
  const buf = Buffer.from(stored.slice(3), "base64");
  const decipher = createDecipheriv("aes-256-gcm", key, buf.subarray(0, 12));
  decipher.setAuthTag(buf.subarray(12, 28));
  return Buffer.concat([decipher.update(buf.subarray(28)), decipher.final()]).toString("utf8");
}

// ─── Files (KYC documents, migration 064) ─────────────────────
// Format: "FLD1" | iv (12) | tag (16) | ciphertext, under a sub-key derived for documents.
const DOC_MAGIC = Buffer.from("FLD1");
const docKey = (key: Buffer) => Buffer.from(hkdfSync("sha256", key, Buffer.from("fertiledger-kyc"), Buffer.from("documents-v1"), 32));

export function encryptKycBytes(plain: Uint8Array, key: Buffer): Buffer {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", docKey(key), iv);
  const ct = Buffer.concat([cipher.update(plain), cipher.final()]);
  return Buffer.concat([DOC_MAGIC, iv, cipher.getAuthTag(), ct]);
}

export function decryptKycBytes(stored: Uint8Array, key: Buffer): Buffer {
  const buf = Buffer.from(stored);
  if (buf.length < 32 || !buf.subarray(0, 4).equals(DOC_MAGIC)) throw new Error("The stored document is in an unknown format");
  const decipher = createDecipheriv("aes-256-gcm", docKey(key), buf.subarray(4, 16));
  decipher.setAuthTag(buf.subarray(16, 32));
  return Buffer.concat([decipher.update(buf.subarray(32)), decipher.final()]);
}

/** Tenant-scoped fingerprint (hex) for duplicate detection. */
export function kycFingerprint(kind: "AADHAAR" | "PAN", tenantId: string, value: string, key: Buffer): string {
  const sub = Buffer.from(hkdfSync("sha256", key, Buffer.from("fertiledger-kyc"), Buffer.from("fingerprint-v1"), 32));
  return createHmac("sha256", sub).update(`${kind}:${tenantId}:${value}`).digest("hex");
}
