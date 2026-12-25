import { describe, expect, it } from "vitest";
import { loaNumberError, matchesSearch, mfmsIdError, panFromGstin, partyDisplayName, partyGstName, partySearchText, readLoas } from "../party-master";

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
