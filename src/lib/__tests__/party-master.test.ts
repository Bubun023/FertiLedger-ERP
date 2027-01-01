import { describe, expect, it } from "vitest";
import { loaNumberError, matchesSearch, mfmsIdError, panFromGstin, partyDisplayName, partyGstName, partySearchText, partyRoles, inSlot, FERT_RETAIL, FERT_WHOLESALE, readLoas, readSimpleParty, fmsIdText, fmsIdsOf } from "../party-master";

describe("MFMS ID", () => {
  it("accepts 6 or 7 digits", () => {
    expect(mfmsIdError("483052")).toBeNull();
    expect(mfmsIdError("4830521")).toBeNull();
  });
  it("rejects other shapes", () => {
    expect(mfmsIdError("48305")).toMatch(/6 or 7 digits/);
    expect(mfmsIdError("48305212")).toMatch(/6 or 7 digits/);
    expect(mfmsIdError("D-7777")).toMatch(/6 or 7 digits/);
  });
});

describe("LOA number", () => {
  it("letter matching the category + 5 digits", () => {
    expect(loaNumberError("FERTILIZER", "F05189")).toBeNull();
    expect(loaNumberError("PESTICIDE", "p52065")).toBeNull();
    expect(loaNumberError("SEED", "S02345")).toBeNull();
  });
  it("wrong letter or length", () => {
    expect(loaNumberError("FERTILIZER", "P05189")).toMatch(/start with F/);
    expect(loaNumberError("SEED", "S0234")).toMatch(/5 digits/);
    expect(loaNumberError("SEED", "X02345")).toMatch(/5 digits/);
  });
});

describe("PAN from GSTIN", () => {
  it("takes characters 3-12", () => expect(panFromGstin("19aaacg2222b1z2")).toBe("AAACG2222B"));
  it("null for an invalid GSTIN", () => expect(panFromGstin("19AAACG")).toBeNull());
});

describe("display name (client examples)", () => {
  const base = { name: "KRISHI BHANDAR", proprietor_name: "ASHOKE DHARA", addr_village: "BOIKUNTHAPUR", mfms_id: "483052" };
  const F = { type: "FERTILIZER", number: "F05189" }, P = { type: "PESTICIDE", number: "P52065" }, S = { type: "SEED", number: "S02345" };
  it("fert + pest + seed", () =>
    expect(partyDisplayName({ ...base, loa_applicable: true, loas: [F, P, S] })).toBe("ASHOKE DHARA(KRISHI BHANDAR) - 483052, P52065, S02345"));
  it("fert only shows the MFMS ID", () =>
    expect(partyDisplayName({ ...base, loa_applicable: true, loas: [F] })).toBe("ASHOKE DHARA(KRISHI BHANDAR) - 483052"));
  it("pest only", () => expect(partyDisplayName({ ...base, loa_applicable: true, loas: [P] })).toBe("ASHOKE DHARA(KRISHI BHANDAR) - P52065"));
  it("pest + seed", () => expect(partyDisplayName({ ...base, loa_applicable: true, loas: [P, S] })).toBe("ASHOKE DHARA(KRISHI BHANDAR) - P52065, S02345"));
  it("no LOA shows the village", () => expect(partyDisplayName({ ...base, loa_applicable: false, loas: [F] })).toBe("ASHOKE DHARA(KRISHI BHANDAR) - BOIKUNTHAPUR"));
  it("same proprietor and concern", () =>
    expect(partyDisplayName({ ...base, name: "ASHOKE DHARA", loa_applicable: true, loas: [F] })).toBe("ASHOKE DHARA(ASHOKE DHARA) - 483052"));
  it("company without a proprietor name", () => expect(partyDisplayName({ name: "IFFCO Ltd" })).toBe("IFFCO Ltd"));
  it("fert LOA without MFMS ID falls back to the LOA number", () =>
    expect(partyDisplayName({ ...base, mfms_id: "", loa_applicable: true, loas: [F] })).toBe("ASHOKE DHARA(KRISHI BHANDAR) - F05189"));
});

describe("readLoas", () => {
  const form = (o: Record<string, string>) => (k: string) => o[k];
  it("not applicable -> no LOAs", () => {
    const r = readLoas(form({ loa_applicable: "false", loa_fert_number: "F05189" }));
    expect(r.applicable).toBe(false);
    expect(r.loas).toHaveLength(0);
  });
  it("applicable is implied by a number (CSV)", () => {
    const r = readLoas(form({ loa_pest_number: "p52065", loa_pest_issue_date: "2024-01-01", loa_pest_expiry_date: "2028-12-31" }));
    expect(r.applicable).toBe(true);
    expect(r.errors).toEqual({});
    expect(r.loas).toEqual([{ type: "PESTICIDE", number: "P52065", issue_date: "2024-01-01", renewal_date: null, expiry_date: "2028-12-31", verified: false }]);
  });
  it("reports bad fields", () => {
    const r = readLoas(form({ loa_applicable: "true", loa_fert_number: "P1", loa_fert_issue_date: "2025-01-01",
      loa_fert_expiry_date: "2024-01-01", loa_fert_renewal_date: "2026-01-01" }));
    expect(Object.keys(r.errors).sort()).toEqual(["loa_fert_expiry_date", "loa_fert_number", "loa_fert_renewal_date"]);
  });
  it("applicable but nothing ticked", () => {
    expect(readLoas(form({ loa_applicable: "true" })).errors.loa_applicable).toBeDefined();
  });
});

describe("GST name and search (076)", () => {
  const p = { name: "KRISHI BHANDAR", proprietor_name: "ASHOKE DHARA", mfms_id: "484284", gstin: "19AAACM1234B1Z5" };
  it("bills to CONCERN(PROPRIETOR)-MFMS, as on GST", () => {
    expect(partyGstName(p)).toBe("KRISHI BHANDAR(ASHOKE DHARA)-484284");
    expect(partyGstName({ ...p, gst_concern_name: "K B Traders", gst_proprietor_name: "A Dhara" })).toBe("K B Traders(A Dhara)-484284");
    expect(partyGstName({ name: "Big Co Ltd", gstin: p.gstin })).toBe("Big Co Ltd");
    expect(partyGstName({ ...p, gstin: "" })).toBeNull();
  });
  it("finds a party by any words from its names, numbers and address", () => {
    const hay = partySearchText({ ...p, place_of_business: "Nadanghat", post_office: "Kalna", loas: [{ licence_number: "F05189" }] });
    for (const q of ["dhara nadanghat", "f05189", "484284", "kalna KRISHI", "", "  "]) expect(matchesSearch(hay, q)).toBe(true);
    expect(matchesSearch(hay, "dhara burdwan")).toBe(false);
  });
});

describe("wholesale and retail fertilizer licence (090)", () => {
  const form = (o: Record<string, string>) => (k: string) => o[k];
  const lic = (pre: string, no: string, to = "2028-12-31") => ({ [`${pre}_number`]: no, [`${pre}_issue_date`]: "2024-01-01", [`${pre}_expiry_date`]: to });
  it("reads one number for each", () => {
    const r = readLoas(form({ ...lic("loa_fertw", "f00001"), ...lic("loa_fertr", "F00002"), ...lic("loa_seed", "S00001") }));
    expect(r.errors).toEqual({});
    expect(r.loas.map((l) => [l.number, l.level])).toEqual([["F00001", "WHOLESALE"], ["F00002", "RETAIL"], ["S00001", undefined]]);
  });
  it("refuses the same number in both boxes: they are two licences", () => {
    const r = readLoas(form({ ...lic("loa_fertw", "F00001"), ...lic("loa_fertr", "f00001") }));
    expect(r.errors.loa_fertr_number?.[0]).toMatch(/separate licence numbers/);
  });
  it("puts a licence on file in its box", () => {
    const f = (loa_level: string | null) => ({ licence_type: "FERTILIZER", loa_level });
    expect([inSlot(FERT_WHOLESALE, f("BOTH")), inSlot(FERT_RETAIL, f("BOTH")), inSlot(FERT_RETAIL, f("WHOLESALE"))]).toEqual([true, true, false]);
    expect([inSlot(FERT_WHOLESALE, f(null), "WHOLESALER"), inSlot(FERT_RETAIL, f(null), "WHOLESALER"), inSlot(FERT_RETAIL, f(null))]).toEqual([true, false, true]);
  });
});

describe("the simple party form (090)", () => {
  const read = (o: Record<string, string>) => readSimpleParty((k) => o[k])!;
  const shop = { buyer_kind: "SHOP", is_customer: "true" };
  it("is not used for a CSV row", () => expect(readSimpleParty(() => null)).toBeNull());
  it("works out the older columns from the answers", () => {
    expect(read({ ...shop, is_retailer_licensed: "true", is_wholesaler_licensed: "true", no_licence: "PENDING" }).values).toMatchObject({
      party_type: "CUSTOMER", fert_authorization: "WHOLESALE_RETAIL", loa_applicable: "true", loa_pending: "true", verification_mode: "" });
    expect(read({ ...shop, is_supplier: "true", is_retailer_licensed: "true", no_licence: "AADHAAR_PAN" }).values).toMatchObject({
      party_type: "BOTH", fert_authorization: "RETAILER", loa_applicable: "false", loa_pending: "false", verification_mode: "AADHAAR_PAN" });
    expect(read({ buyer_kind: "COOPERATIVE", is_customer: "true" }).values).toMatchObject({ fert_authorization: "COOPERATIVE", is_retailer_licensed: "false" });
    expect(read({ buyer_kind: "SHOP", is_supplier: "true" }).values).toMatchObject({ party_type: "SUPPLIER", fert_authorization: "" });
    expect(read({ buyer_kind: "SHOP", is_cf_agent: "true" }).values.party_type).toBe("CF_AGENT");
  });
  it("for fertilizer the licences on file count, not the ticks", () => {
    const r = read({ ...shop, is_retailer_licensed: "true", is_wholesaler_licensed: "true", loa_fertr_number: "F00002", mfms_retail: "123456", no_licence: "PENDING" });
    expect(r.values).toMatchObject({ mfms_id: "123456", mfms_id_retail: "123456", fert_authorization: "RETAILER", is_wholesaler_licensed: "true", loa_applicable: "true", loa_pending: "false" });
    expect(read({ ...shop, loa_fertw_number: "F00001", mfms_wholesale: "123456" })).toMatchObject({ errors: {}, values: { fert_authorization: "WHOLESALER", is_wholesaler_licensed: "true" } });
  });
  it("each fertilizer licence has its own FMS ID (091)", () => {
    const both = { ...shop, loa_fertw_number: "F00001", loa_fertr_number: "F00002" };
    expect(read({ ...both, mfms_wholesale: "111111", mfms_retail: "2222222" })).toMatchObject({ errors: {}, values: { mfms_id: "111111", mfms_id_retail: "2222222" } });
    expect(Object.keys(read(both).errors)).toEqual(["mfms_wholesale", "mfms_retail"]);
    expect(read({ ...both, mfms_wholesale: "111111", mfms_retail: "111111" }).errors.mfms_retail?.[0]).toMatch(/separate FMS IDs/);
    expect(read({ ...both, mfms_wholesale: "111111", mfms_retail: "12" }).errors.mfms_retail?.[0]).toMatch(/6 or 7 digits/);
    expect([fmsIdText("1", "2"), fmsIdText("1", "1"), fmsIdText("1", null), fmsIdText(null, null)]).toEqual(["1/2", "1", "1", ""]);
    const p = (mfms_id: string, mfms_id_retail: string | null, fert_authorization: string) => fmsIdsOf({ mfms_id, mfms_id_retail, fert_authorization });
    expect([p("1", "2", "WHOLESALE_RETAIL"), p("2", "2", "RETAILER"), p("1", null, "WHOLESALER"), p("2", null, "RETAILER")]).toEqual([
      { wholesale: "1", retail: "2" }, { wholesale: "", retail: "2" }, { wholesale: "1", retail: "" }, { wholesale: "", retail: "2" }]);
  });
  it("a distributor of another area is a wholesaler (102)", () => {
    const d = { buyer_kind: "DISTRIBUTOR", is_customer: "true" };
    expect(read(d)).toMatchObject({ errors: {}, values: { is_distributor: "true", fert_authorization: "WHOLESALER", is_wholesaler_licensed: "true", is_retailer_licensed: "false" } });
    expect(read({ ...d, loa_fertw_number: "F00001", loa_fertr_number: "F00002", mfms_wholesale: "111111", mfms_retail: "222222" }).values).toMatchObject({ is_distributor: "true", fert_authorization: "WHOLESALE_RETAIL" });
    expect(read({ ...d, loa_fertr_number: "F00002", mfms_retail: "222222" }).errors.loa_fertw_number?.[0]).toMatch(/wholesale licence/);
    expect(read({ ...shop, is_wholesaler_licensed: "true" }).values.is_distributor).toBe("false");
    expect(read({ buyer_kind: "DISTRIBUTOR", is_supplier: "true" }).values).toMatchObject({ is_distributor: "false", fert_authorization: "" });
  });
  it("asks for what is missing", () => {
    expect(read({ buyer_kind: "SHOP" }).errors.roles).toBeDefined();
    expect(read(shop).errors.shop).toBeDefined();
  });
  it("reads the ticks from older records", () => {
    const p = { party_type: "CUSTOMER", is_customer: false, is_supplier: false, is_cf_agent: false, is_transporter: false };
    expect(partyRoles(p).is_customer).toBe(true);
    expect(partyRoles({ ...p, party_type: "BOTH" })).toMatchObject({ is_customer: true, is_supplier: true });
    expect(partyRoles({ ...p, is_supplier: true })).toMatchObject({ is_customer: false, is_supplier: true });
  });
});
