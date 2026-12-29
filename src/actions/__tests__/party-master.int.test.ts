/** Migration 071 through the REAL server actions: party form with LOAs, display name, MFMS rule, linked farmers, CSV import. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { addParty, updateParty, getParties } from "@/actions/parties";
import { addFarmer } from "@/actions/farmers";
import { getEntity, parseImportFile } from "@/lib/data-import";
import { importMasterData } from "@/actions/data-import";

const n5 = (k: number) => String((Date.now() + k) % 100000).padStart(5, "0");
const FERT = `F${n5(0)}`;
const PEST = `P${n5(1)}`;
const FERT2 = `F${n5(2)}`;
const MFMS = String(1000000 + (Date.now() % 9000000)).slice(0, 7);
let tid: string;

function form(fields: Record<string, string>) {
  const fd = new FormData();
  for (const [k, v] of Object.entries({ party_type: "CUSTOMER", is_customer: "true", gst_status: "UNREGISTERED", ...fields })) fd.set(k, v);
  return fd;
}
const party = async (name: string) =>
  (await admin.from("parties").select("id, display_name, pan, loa_applicable").eq("tenant_id", tid).eq("name", name).single()).data!;

beforeAll(async () => {
  for (const u of ["admin", "sales", "viewer"] as const) await signInAs(u);
  actAs("admin");
  tid = await tenantId();
  // the test GSTIN is fixed (it must be valid); free it from parties left by an earlier run on the same database
  await admin.from("parties").update({ gstin: null }).eq("tenant_id", tid).eq("gstin", "19AAACM1234B1Z5");
});

describe("party master (071)", () => {
  it("saves a party with LOAs and builds the display name; PAN comes from the GSTIN", async () => {
    actAs("sales");
    const name = `Maa Tara ${tag}`;
    const missingMfms = await addParty({}, form({
      name, proprietor_name: "Ramesh Ghosh", loa_applicable: "true",
      loa_fert_number: FERT, loa_fert_issue_date: "2024-04-01", loa_fert_expiry_date: "2029-03-31",
    }));
    expect(missingMfms.fieldErrors?.mfms_id).toBeTruthy();

    const r = await addParty({}, form({
      name, proprietor_name: "Ramesh Ghosh", addr_village: "Kalna", gstin: "19AAACM1234B1Z5", mfms_id: MFMS,
      loa_applicable: "true",
      loa_fert_number: FERT.toLowerCase(), loa_fert_issue_date: "2024-04-01", loa_fert_expiry_date: "2029-03-31",
      loa_pest_number: PEST, loa_pest_issue_date: "2024-04-01", loa_pest_renewal_date: "2026-04-01", loa_pest_expiry_date: "2029-03-31",
    }));
    expect(r).toEqual({ success: true });
    const p = await party(name);
    expect(p.display_name).toBe(`Ramesh Ghosh(${name}) - ${MFMS}, ${PEST}`);
    expect(p.pan).toBe("AAACM1234B");

    const listed = (await getParties()).find((x) => x.id === p.id)!;
    expect(listed.loas.map((l) => l.licence_number).sort()).toEqual([FERT, PEST].sort());
    expect(listed.loas.every((l) => l.verification_status === "UNVERIFIED")).toBe(true);

    // a sales user cannot verify
    const v = await updateParty(p.id, {}, form({
      name, proprietor_name: "Ramesh Ghosh", addr_village: "Kalna", gstin: "19AAACM1234B1Z5", mfms_id: MFMS, loa_applicable: "true",
      loa_fert_number: FERT, loa_fert_issue_date: "2024-04-01", loa_fert_expiry_date: "2029-03-31", loa_fert_verified: "true",
    }));
    expect(v.error).toMatch(/Super Admin or Branch Admin/);

    // the admin verifies the fertilizer LOA and drops the pesticide one
    actAs("admin");
    const a = await updateParty(p.id, {}, form({
      name, proprietor_name: "Ramesh Ghosh", addr_village: "Kalna", gstin: "19AAACM1234B1Z5", mfms_id: MFMS, loa_applicable: "true",
      loa_fert_number: FERT, loa_fert_issue_date: "2024-04-01", loa_fert_expiry_date: "2029-03-31", loa_fert_verified: "true",
    }));
    expect(a).toEqual({ success: true });
    const after = (await getParties()).find((x) => x.id === p.id)!;
    expect(after.loas).toHaveLength(1);
    expect(after.loas[0]).toMatchObject({ licence_number: FERT, verification_status: "VERIFIED" });
    expect(after.display_name).toBe(`Ramesh Ghosh(${name}) - ${MFMS}`);
  });

  it("one shop: wholesale and retail fertilizer licence, seed licence; the form derives the older columns (090)", async () => {
    actAs("admin");
    const name = `Both Ways ${tag}`;
    const MFMS2 = String(2000000 + (Date.now() % 7000000));
    const [W, R, S] = [`F${n5(11)}`, `F${n5(12)}`, `S${n5(13)}`];
    const lic = (pre: string, no: string) => ({ [`${pre}_number`]: no, [`${pre}_issue_date`]: "2024-04-01", [`${pre}_expiry_date`]: "2029-03-31" });
    const f = (extra: Record<string, string>) => { const fd = form({ name, buyer_kind: "SHOP", mfms_wholesale: MFMS, mfms_retail: MFMS2, ...extra }); fd.delete("party_type"); return fd; };
    expect((await addParty({}, f({}))).fieldErrors?.shop).toBeTruthy();
    expect(await addParty({}, f({ ...lic("loa_fertw", W), ...lic("loa_fertr", R), ...lic("loa_seed", S), loa_fertw_verified: "true" }))).toMatchObject({ success: true });
    const get = async () => (await getParties()).find((x) => x.name === name)!;
    const p = await get();
    expect(p.display_name).toBe(`${name} - ${MFMS}/${MFMS2}, ${S}`);
    expect(p).toMatchObject({ mfms_id: MFMS, mfms_id_retail: MFMS2 });
    expect(p).toMatchObject({ party_type: "CUSTOMER", fert_authorization: "WHOLESALE_RETAIL", is_wholesaler_licensed: true, is_retailer_licensed: true, loa_applicable: true, verification_mode: "LOA" });
    expect(Object.fromEntries(p.loas.map((l) => [l.licence_number, `${l.loa_level} ${l.verification_status}`])))
      .toEqual({ [W]: "WHOLESALE VERIFIED", [R]: "RETAIL UNVERIFIED", [S]: "null UNVERIFIED" });
    // the same number twice is a mistake; "papers not received" is refused while a number is on file
    expect((await updateParty(p.id, {}, f({ ...lic("loa_fertw", W), ...lic("loa_fertr", W) }))).fieldErrors?.loa_fertr_number).toBeTruthy();
    expect((await get()).loas).toHaveLength(3);
    expect((await updateParty(p.id, {}, f({ is_retailer_licensed: "true", no_licence: "PENDING" }))).error).toMatch(/licence number on file/);
    expect(await updateParty(p.id, {}, f({ is_retailer_licensed: "true", no_licence: "AADHAAR_PAN" }))).toMatchObject({ success: true });
    expect(await get()).toMatchObject({ loas: [], loa_applicable: false, fert_authorization: "RETAILER", verification_mode: "AADHAAR_PAN" });
  });

  it("refuses a wrong LOA number before saving anything", async () => {
    actAs("sales");
    const r = await addParty({}, form({
      name: `Bad LOA ${tag}`, loa_applicable: "true",
      loa_pest_number: "F12345", loa_pest_issue_date: "2024-04-01", loa_pest_expiry_date: "2029-03-31",
    }));
    expect(r.fieldErrors?.loa_pest_number?.[0]).toMatch(/start with P/);
    const n = await admin.from("parties").select("id", { count: "exact", head: true }).eq("tenant_id", tid).eq("name", `Bad LOA ${tag}`);
    expect(n.count).toBe(0);
  });

  it("links a farmer only to a non-LOA retailer", async () => {
    actAs("sales");
    const ret = `Gram Seva ${tag}`;
    expect(await addParty({}, form({ name: ret, proprietor_name: "Bimal Roy", code: `GS${tag}`, addr_village: "Purbasthali" }))).toEqual({ success: true });
    const retailer = await party(ret);
    expect(retailer.display_name).toBe(`Bimal Roy(${ret}) - Purbasthali`);
    const loaParty = await party(`Maa Tara ${tag}`);

    const fd = (extra: Record<string, string>) => {
      const f = new FormData();
      for (const [k, v] of Object.entries({ first_name: `Haru${tag}`, last_name: "Mondal", post_office: "Nadanghat", police_station: "Purbasthali", ...extra })) f.set(k, v);
      return f;
    };
    expect((await addFarmer({}, fd({ farmer_type: "LINKED" }))).fieldErrors?.linked_retailer_id).toBeTruthy();
    expect((await addFarmer({}, fd({ farmer_type: "LINKED", linked_retailer_id: loaParty.id }))).error).toMatch(/holds an LOA/);
    expect(await addFarmer({}, fd({ farmer_type: "LINKED", linked_retailer_id: retailer.id }))).toEqual({ success: true });
    const f = (await admin.from("farmers").select("farmer_type, linked_retailer_id, post_office, police_station")
      .eq("tenant_id", tid).eq("first_name", `Haru${tag}`).single()).data!;
    expect(f).toMatchObject({ farmer_type: "LINKED", linked_retailer_id: retailer.id, post_office: "Nadanghat", police_station: "Purbasthali" });
  });

  it("imports parties with LOAs and farmers linked by retailer code from CSV", async () => {
    actAs("admin");
    const parties = parseImportFile([
      "name,proprietor_name,party_type,is_customer,mfms_id,loa_fert_number,loa_fert_issue_date,loa_fert_expiry_date,addr_village",
      `Imp LOA ${tag},Sunil Pal,CUSTOMER,yes,${MFMS},${FERT2},01/04/2024,31/03/2029,Katwa`,
      `Imp Plain ${tag},,CUSTOMER,yes,,,,,Kalna`,
    ].join("\n"), getEntity("parties")!);
    expect(parties.issues).toEqual([]);
    const pr = await importMasterData("parties", parties.rows);
    expect(pr.results.filter((x) => !x.ok)).toEqual([]);
    expect((await party(`Imp LOA ${tag}`)).display_name).toBe(`Sunil Pal(Imp LOA ${tag}) - ${MFMS}`);
    expect((await party(`Imp Plain ${tag}`)).display_name).toBe(`Imp Plain ${tag} - Kalna`);

    const farmers = parseImportFile([
      "first_name,last_name,post_office,linked_retailer_code",
      `ImpLinked${tag},Bibi,Nadanghat,GS${tag}`,
      `ImpBad${tag},Bibi,Nadanghat,NO-SUCH-${tag}`,
    ].join("\n"), getEntity("farmers")!);
    const fr = await importMasterData("farmers", farmers.rows);
    expect(fr.imported).toBe(1);
    expect(fr.results.find((x) => !x.ok)?.message).toMatch(/No active party/);
    const f = (await admin.from("farmers").select("farmer_type").eq("tenant_id", tid).eq("first_name", `ImpLinked${tag}`).single()).data!;
    expect(f.farmer_type).toBe("LINKED");
  });
});
