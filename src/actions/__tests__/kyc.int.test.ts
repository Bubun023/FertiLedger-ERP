/**
 * Farmer KYC privacy (Phase E) through the REAL server actions against the local stack: a full Aadhaar is encrypted by
 * the action, stored only as ciphertext, shown again only to an authorised user (logged), refused as a duplicate, and
 * a sales user cannot see it. Needs KYC_ENCRYPTION_KEY in .env.development.local (gen-keys.mjs --write adds one).
 */
import { beforeAll, describe, expect, it } from "vitest";
import { adminClient, signInAs, actAs } from "@/test/int/session";
import { addFarmer, getFarmers, revealFarmerKyc, getFarmerConsents, withdrawFarmerConsent } from "@/actions/farmers";
import { verhoeffCheckDigit } from "@/lib/kyc-crypto";

const admin = adminClient();
const tag = Date.now().toString().slice(-8);
const eleven = `5${tag}${String(Math.floor(Math.random() * 100)).padStart(2, "0")}`.slice(0, 11);
const aadhaar = eleven + verhoeffCheckDigit(eleven);
const today = new Date().toISOString().slice(0, 10);

function farmerForm(fields: Record<string, string>) {
  const fd = new FormData();
  for (const [k, v] of Object.entries(fields)) fd.set(k, v);
  return fd;
}
type F = { id: string; first_name: string; aadhaar_last4: string | null; has_full_aadhaar: boolean; pan_masked: string | null };
const find = async (name: string) => ((await getFarmers()) as unknown as F[]).find((f) => f.first_name === name);

beforeAll(async () => {
  await signInAs("admin"); await signInAs("sales"); await signInAs("fms");
});

describe("farmer KYC privacy", () => {
  it("refuses farmer registration for a read-only KYC role", async () => {
    actAs("fms");
    const r = await addFarmer({}, farmerForm({ first_name: `Fms${tag}`, last_name: "X" }));
    expect(r.error).toMatch(/farmer_kyc\.create/);
  });

  it("rejects an Aadhaar with a bad checksum before saving anything", async () => {
    actAs("sales");
    const bad = aadhaar.slice(0, 11) + ((Number(aadhaar[11]) + 1) % 10);
    const r = await addFarmer({}, farmerForm({ first_name: `Bad${tag}`, last_name: "X", aadhaar_full: bad, aadhaar_purpose: "DBT subsidy sale" }));
    expect(r.fieldErrors?.aadhaar_full?.[0]).toMatch(/checksum/);
    expect(await find(`Bad${tag}`)).toBeUndefined();
  });

  it("asks for the complete consent before saving anything", async () => {
    actAs("sales");
    const base = { first_name: `Con${tag}`, last_name: "X", aadhaar_full: aadhaar, aadhaar_purpose: "DBT subsidy sale" };
    expect((await addFarmer({}, farmerForm(base))).fieldErrors).toHaveProperty("consent_mode");
    expect((await addFarmer({}, farmerForm({ ...base, consent_mode: "DIGITAL" }))).fieldErrors).toHaveProperty("consent_date");
    expect((await addFarmer({}, farmerForm({ ...base, consent_mode: "DIGITAL", consent_date: "2999-01-01", consent_doc_ref: "X" }))).error).toMatch(/future/);
    expect((await addFarmer({}, farmerForm({ ...base, consent_mode: "DIGITAL", consent_date: today }))).fieldErrors).toHaveProperty("consent_doc_ref");
    expect(await find(`Con${tag}`)).toBeUndefined();
  });

  it("stores a full Aadhaar and PAN encrypted, with consent, showing only masked values", async () => {
    actAs("sales");
    const r = await addFarmer({}, farmerForm({
      first_name: `Kyc${tag}`, last_name: "Patil", phone: "", aadhaar_full: aadhaar.replace(/(\d{4})(?=\d)/g, "$1 "),
      aadhaar_purpose: "DBT subsidy sale", pan_full: "abcde1234f", pan_purpose: "Large purchase, income tax",
      consent_mode: "WRITTEN", consent_date: today, consent_doc_ref: `CF-${tag}`,
    }));
    expect(r.error).toBeUndefined();
    const f = await find(`Kyc${tag}`);
    expect(f).toMatchObject({ aadhaar_last4: aadhaar.slice(-4), has_full_aadhaar: true, pan_masked: "XXXXXX234F" });
    // what is actually in the database: ciphertext, never the number
    const raw = await admin.from("farmers").select("aadhaar_encrypted,aadhaar_hash,aadhaar_number").eq("id", f!.id).single();
    const stored = Buffer.from(String(raw.data!.aadhaar_encrypted).replace(/^\\x/, ""), "hex").toString("utf8");
    expect(stored).toMatch(/^v1:/);
    expect(JSON.stringify(raw.data)).not.toContain(aadhaar);
    expect(raw.data!.aadhaar_number).toBe(`XXXX-XXXX-${aadhaar.slice(-4)}`);
  });

  it("only an authorised user can show the full number, with a purpose, and it is logged", async () => {
    const f = (await find(`Kyc${tag}`))!;
    actAs("sales");
    expect((await revealFarmerKyc(f.id, "AADHAAR", "Checking subsidy claim")).success).toBe(false);
    actAs("admin");
    expect((await revealFarmerKyc(f.id, "AADHAAR", "short")).success).toBe(false);
    const r = await revealFarmerKyc(f.id, "AADHAAR", "Checking a rejected subsidy claim");
    expect(r.success && r.value.replace(/\s/g, "")).toBe(aadhaar);
    const p = await revealFarmerKyc(f.id, "PAN", "Auditor asked for the PAN");
    expect(p.success && p.value).toBe("ABCDE1234F");
    const log = await admin.from("kyc_access_log").select("action").eq("farmer_id", f.id);
    expect((log.data ?? []).map((l) => l.action).sort()).toEqual(expect.arrayContaining(["SET_AADHAAR", "SET_PAN", "VIEW_AADHAAR", "VIEW_PAN", "CONSENT_RECORDED"]));
  });

  it("refuses the same Aadhaar on another farmer", async () => {
    actAs("sales");
    const r = await addFarmer({}, farmerForm({
      first_name: `Dup${tag}`, last_name: "X", aadhaar_full: aadhaar, aadhaar_purpose: "DBT subsidy sale",
      consent_mode: "WRITTEN", consent_date: today, consent_doc_ref: `CF2-${tag}`,
    }));
    expect(r.error).toMatch(/already recorded for farmer/);
    // the farmer is in the list: sending the corrected form again changes that one instead of adding a second
    const again = await addFarmer(r, farmerForm({ first_name: `Dup${tag}`, last_name: "Corrected" }));
    expect(again).toMatchObject({ success: true });
    const { data } = await admin.from("farmers").select("id, last_name").eq("first_name", `Dup${tag}`);
    expect(data).toEqual([{ id: r.savedId, last_name: "Corrected" }]);
  });

  it("withdrawing identity consent deletes the stored numbers", async () => {
    const f = (await find(`Kyc${tag}`))!;
    actAs("sales");
    const consent = (await getFarmerConsents(f.id)).find((c) => c.purpose === "KYC_IDENTITY" && c.status === "ACTIVE")!;
    expect((await withdrawFarmerConsent(consent.id, "Farmer asked to remove it")).success).toBe(true);
    expect(await find(`Kyc${tag}`)).toMatchObject({ has_full_aadhaar: false, aadhaar_last4: aadhaar.slice(-4) });
    actAs("admin");
    expect((await revealFarmerKyc(f.id, "AADHAAR", "Checking a rejected subsidy claim")).success).toBe(false);
  });
});
