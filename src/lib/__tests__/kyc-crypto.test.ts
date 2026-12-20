import { describe, expect, it } from "vitest";
import { randomBytes } from "crypto";
import {
  aadhaarError, decryptKyc, encryptKyc, kycFingerprint, kycKey, KycKeyError, maskPan, panError, verhoeffCheckDigit,
} from "@/lib/kyc-crypto";

const key = randomBytes(32);
const withCheck = (eleven: string) => eleven + verhoeffCheckDigit(eleven);

describe("Aadhaar validation", () => {
  it("accepts a number with a correct Verhoeff checksum, with spaces or dashes", () => {
    const a = withCheck("23456789012");
    expect(aadhaarError(a)).toBeNull();
    expect(aadhaarError(`${a.slice(0, 4)} ${a.slice(4, 8)}-${a.slice(8)}`)).toBeNull();
  });
  it("rejects a single wrong digit and swapped digits", () => {
    const a = withCheck("23456789012");
    const wrong = a.slice(0, 11) + ((Number(a[11]) + 1) % 10);
    expect(aadhaarError(wrong)).toMatch(/checksum/);
    const swapped = a[1] + a[0] + a.slice(2);
    expect(aadhaarError(swapped)).toMatch(/checksum/);
  });
  it("rejects wrong length and numbers starting with 0 or 1", () => {
    expect(aadhaarError("12345")).toMatch(/12 digits/);
    expect(aadhaarError(withCheck("12345678901"))).toMatch(/start with 0 or 1/);
  });
});

describe("PAN", () => {
  it("validates and masks", () => {
    expect(panError("abcde1234f")).toBeNull();
    expect(panError("ABCD1234F")).toMatch(/ABCDE1234F/);
    expect(maskPan("abcde1234f")).toBe("XXXXXX234F");
  });
});

describe("encryption", () => {
  it("round-trips and never repeats a ciphertext", () => {
    const a = withCheck("23456789012");
    const c1 = encryptKyc(a, key), c2 = encryptKyc(a, key);
    expect(c1).toMatch(/^v1:[A-Za-z0-9+/=]{40,}$/);
    expect(c1).not.toBe(c2);
    expect(c1).not.toContain(a);
    expect(decryptKyc(c1, key)).toBe(a);
  });
  it("fails with the wrong key or tampered data", () => {
    const c = encryptKyc("ABCDE1234F", key);
    expect(() => decryptKyc(c, randomBytes(32))).toThrow();
    const raw = Buffer.from(c.slice(3), "base64"); raw[raw.length - 1] ^= 1;
    expect(() => decryptKyc("v1:" + raw.toString("base64"), key)).toThrow();
  });
  it("fingerprints are stable, tenant-scoped and key-scoped", () => {
    const a = withCheck("23456789012");
    const f = kycFingerprint("AADHAAR", "t1", a, key);
    expect(f).toMatch(/^[0-9a-f]{64}$/);
    expect(kycFingerprint("AADHAAR", "t1", a, key)).toBe(f);
    expect(kycFingerprint("AADHAAR", "t2", a, key)).not.toBe(f);
    expect(kycFingerprint("PAN", "t1", a, key)).not.toBe(f);
    expect(kycFingerprint("AADHAAR", "t1", a, randomBytes(32))).not.toBe(f);
  });
  it("needs a 32-byte base64 key", () => {
    expect(() => kycKey(undefined)).toThrow(KycKeyError);
    expect(() => kycKey(Buffer.from("short").toString("base64"))).toThrow(/32 random bytes/);
    expect(kycKey(key.toString("base64")).equals(key)).toBe(true);
  });
});
