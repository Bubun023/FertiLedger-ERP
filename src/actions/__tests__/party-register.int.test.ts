/** The O-form register import through the REAL server actions (made-up dealers). */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tenantId } from "@/test/int/helpers";
import { createClient } from "@/lib/supabase/server";
import { parseRegister } from "@/lib/party-register";
import { importRegisterDealers, type RegisterOutcome } from "@/actions/party-register";
import { getParties, updateParty } from "@/actions/parties";

const base = 10000 + Math.floor(Math.random() * 80000);
const [A, B, C] = [0, 1, 2].map((i) => `F${base + i}`);
const [MA, MB, MC] = [0, 1, 2].map((i) => String(2000000 + base * 10 + i));
const HEAD = "Sl. NO.,DATED,FERT_LOA,ISSUE_DATE,RENEWAL_DATE,VALID_UPTO_DATE,MFMS_ID,PROP_NAME_LOA,CONCERN_NAME_LOA,PHONE,DEALER_TYPE,LICENSE_AUTHORITY";
const ADA = "A.D.A. (ADMN.) GHATAL SUBDIVISION";
const run = async (...lines: string[]) => {
  const reg = parseRegister([HEAD, ...lines].join("\n"));
  expect(reg.corrections).toEqual([]);
  const r = await importRegisterDealers(reg.dealers);
  if ("error" in r) throw new Error(r.error);
  return Object.fromEntries(r.outcomes.map((o: RegisterOutcome) => [o.loa, o.message ?? o.result]));
};
const party = async (code: string) => (await getParties()).find((p) => p.code === code)!;
const dated = `1,01-06-2024,${A},01-04-2019,01-04-2024,31-03-2029,${MA},Asit Bera ${A},Bera Traders ${A},9000000001,Retail,${ADA}`;
const undated = `2,01-06-2024,${B},,,,${MB},Bimal Jana ${B},Bimal Jana ${B},,Wholesale,${ADA}`;

beforeAll(async () => { for (const u of ["admin", "sales"] as const) await signInAs(u); actAs("admin"); });

describe("O-form register import", () => {
  it("only an admin or accountant may import", async () => {
    actAs("sales");
    expect(await importRegisterDealers(parseRegister([HEAD, dated].join("\n")).dealers)).toMatchObject({ error: expect.stringMatching(/admin or accountant/) });
    actAs("admin");
  });

  it("adds dealers, with and without LOA details; a second run changes nothing", async () => {
    expect(await run(dated, undated)).toEqual({ [A]: "ADDED", [B]: "ADDED" });
    expect(await party(A)).toMatchObject({ display_name: `Asit Bera ${A}(Bera Traders ${A}) - ${MA}`, fert_authorization: "RETAILER", state_code: "19", sub_division: "GHATAL",
      loas: [{ licence_number: A, valid_to: "2029-03-31", renewal_date: "2024-04-01", verification_status: "UNVERIFIED" }] });
    expect(await party(B)).toMatchObject({ loa_applicable: true, loas: [], mfms_id: MB, fert_authorization: "WHOLESALER" });
    expect(await run(dated, undated)).toEqual({ [A]: "UNCHANGED", [B]: "UNCHANGED" });
  });

  it("a dealer without LOA details cannot buy fertilizer", async () => {
    const { data: fert } = await admin.from("products").select("id").eq("tenant_id", await tenantId()).eq("category", "FERTILIZER").limit(1).single();
    const { data, error } = await admin.rpc("sale_eligibility", { p_party_id: (await party(B)).id, p_product_id: fert!.id, p_on: "2026-12-25" });
    expect(error).toBeNull();
    expect(JSON.stringify(data)).toMatch(/BLOCK.*No fertilizer licence/);
  });

  it("the missing-details party can be edited; once an LOA is on file it cannot be dropped that way", async () => {
    const edit = async (code: string) => {
      const p = await party(code);
      const fd = new FormData();
      for (const [k, v] of Object.entries({ name: p.name, proprietor_name: p.proprietor_name!, code, party_type: "CUSTOMER", is_customer: "true", mfms_id: p.mfms_id!,
        fert_authorization: p.fert_authorization!, loa_applicable: "true", loa_pending: "true", phone: "9000000009" })) fd.set(k, v);
      return updateParty(p.id, {}, fd);
    };
    expect(await edit(B)).toEqual({ success: true });
    expect((await party(B)).phone).toBe("9000000009");
    expect((await edit(A)).error).toMatch(/licence number on file/);
  });

  it("a corrected register fills in the dates and renews, keeping other LOAs and what was typed since", async () => {
    const a = await party(A);
    const { error } = await createClient().rpc("save_party_loas", { p_party: a.id, p_applicable: true, p_loas: [
      { type: "FERTILIZER", number: A, issue_date: "2019-04-01", renewal_date: "2024-04-01", expiry_date: "2029-03-31", verified: true },
      { type: "PESTICIDE", number: `P${base}`, issue_date: "2024-04-01", expiry_date: "2030-03-31", verified: true }] });
    expect(error).toBeNull();
    expect(await run(dated.replace("01-04-2024,31-03-2029", "01-04-2029,31-03-2034"), undated.replace(",,,,", ",01-04-2023,,31-03-2028,"))).toEqual({ [A]: "LOA_UPDATED", [B]: "LOA_UPDATED" });
    const loas = Object.fromEntries((await party(A)).loas.map((l) => [l.licence_number, `${l.valid_to} ${l.verification_status}`]));
    expect(loas).toEqual({ [A]: "2034-03-31 UNVERIFIED", [`P${base}`]: "2030-03-31 VERIFIED" });
    expect(await party(B)).toMatchObject({ phone: "9000000009", loas: [{ valid_to: "2028-03-31" }] });
  });

  it("does not overwrite a dealer whose MFMS ID differs", async () => {
    expect((await run(dated.replace(MA, MC)))[A]).toMatch(new RegExp(`MFMS ID ${MA} in FertiLedger`));
    expect((await run(dated.replaceAll(A, C)))[C]).toMatch(new RegExp(`LOA ${A} in FertiLedger`));
  });
});
