import { describe, expect, it } from "vitest";
import { cleanName, mobiles, parseRegister, readDates, splitAddress, subDivision } from "@/lib/party-register";

const HEAD = "Sl. NO.,O_FORM_NO,DATED,O-FORM TYPE,FERT_LOA,ISSUE_DATE,RENEWAL_DATE,VALID_UPTO_DATE,MFMS_ID,PROP_NAME_LOA,CONCERN_NAME_LOA,PHONE,DEALER_TYPE,AGRI_SUB_DIVISION,LICENSE_AUTHORITY,ADDRESS";
type R = Partial<Record<"sl" | "dated" | "loa" | "issue" | "renewal" | "upto" | "mfms" | "prop" | "concern" | "phone" | "type" | "auth" | "addr", string>>;
const reg = (...rows: R[]) => parseRegister([HEAD, ...rows.map((r, i) =>
  [r.sl ?? i + 1, i + 1, r.dated ?? "01-01-2025", "Amendment", r.loa ?? "", r.issue ?? "", r.renewal ?? "", r.upto ?? "", r.mfms ?? "", r.prop ?? "", r.concern ?? "", `"${r.phone ?? ""}"`,
   r.type ?? "Retail", "", r.auth ?? "A.D.A. (ADMN.) GHATAL SUBDIVISION", `"${r.addr ?? ""}"`].join(","))].join("\n"));

describe("register cells", () => {
  it("names", () => {
    expect(cleanName("M/s.  Alo   Krishi")).toBe("Alo Krishi");
    expect(cleanName("MS RAM DAS", "Ram Das")).toBe("RAM DAS");
    expect(cleanName("MS TRADERS", "Ram Das")).toBe("MS TRADERS");
  });
  it("mobiles", () => {
    expect(mobiles("+91 90000 00001/9000000002")).toEqual(["9000000001", "9000000002"]);
    expect(mobiles("900000000")).toEqual([]);
  });
  it("addresses", () => {
    expect(splitAddress("AT-ALPUR, JL:12, DAG:3, PO-BETA, PS-GAMA, BLOCK-DELTA - II, DIST-PASCHIM MEDINIPUR, PIN-721201")).toEqual({ addr_village: "ALPUR", post_office: "BETA",
      police_station: "GAMA", address: "JL:12, DAG:3, BLOCK DELTA-II", district: "PASCHIM MEDINIPUR", pincode: "721201" });
    expect(splitAddress("AT+PO-ALPUR(JL NO:027), PS-GAMA")).toMatchObject({ addr_village: "ALPUR", post_office: "ALPUR", police_station: "GAMA", address: "JL NO:027" });
    expect(splitAddress("AT-AT-ALPUR, PO-BETA").addr_village).toBe("ALPUR");
    expect(splitAddress("")).toMatchObject({ addr_village: "", address: "" });
  });
  it("sub-divisions", () => {
    expect(subDivision("A.D.A. (ADMN.) KHARAGPUR SUBDIVISION", "")).toBe("KHARAGPUR");
    expect(subDivision("", "ADA MEDINIPUR")).toBe("MEDINIPUR SADAR");
    expect(subDivision("D.D.A. (ADMN.) PASCHIM MEDINIPUR", "DDA MEDINIPUR")).toBe("");
  });
  it("dates", () => {
    expect(readDates({ issue_date: "01-04-2020", renewal_date: "NA", valid_upto_date: "31-03-2025" }).dates).toEqual({ issue_date: "2020-04-01", renewal_date: null, expiry_date: "2025-03-31" });
    expect(readDates({ issue_date: "18-02-2025", renewal_date: "17-02-2030", valid_upto_date: "17-02-2030" }).dates?.expiry_date).toBe("2030-02-17");
    expect(readDates({ issue_date: "01-04-2020" }).problem).toMatch(/expiry date/);
    expect(readDates({ issue_date: "18-12-2020", renewal_date: "30-01-2018", valid_upto_date: "17-12-2025" }).problem).toMatch(/do not fit/);
    expect(readDates({ issue_date: "31-02-2020", valid_upto_date: "31-03-2025" }).problem).toMatch(/cannot be read/);
  });
});

describe("register", () => {
  it("refuses another file", () => expect(parseRegister("name,phone\nx,1").error).toMatch(/not the O-form register/));

  it("merges a dealer's entries: latest name, longest LOA, blanks keep the older value", () => {
    const r = reg(
      { dated: "01-06-2024", loa: "F00001", mfms: "100001", prop: "Asit Kumar Bera", concern: "Bera Traders", phone: "9000000001", issue: "01-04-2019", renewal: "01-04-2024", upto: "31-03-2029" },
      { dated: "01-06-2022", loa: ". F00001", mfms: "100001", prop: "ASIT BERA", concern: "BERA", type: "Wholesale", issue: "01-04-2019", upto: "31-03-2024", addr: "AT-ALPUR, PO-BETA" });
    expect(r.corrections).toEqual([]);
    expect(r.dealers).toHaveLength(1);
    expect(r.dealers[0]).toMatchObject({ loa: "F00001", rows: "2, 1", name: "Bera Traders", proprietor_name: "Asit Kumar Bera", phone: "9000000001", addr_village: "ALPUR",
      fert_authorization: "RETAILER", sub_division: "GHATAL", state_code: "19", dates: { expiry_date: "2029-03-31" }, notes: [] });
  });

  it("keeps a dealer without LOA dates or MFMS ID, but without LOA", () => {
    const r = reg({ loa: "F00002", mfms: "100002", prop: "Bimal Jana" }, { loa: "F00003", mfms: "12345", prop: "Chitta Maiti", issue: "01-04-2022", upto: "31-03-2027" });
    expect(r.dealers.map((d) => [d.dates, d.notes[0]])).toEqual([[null, "the LOA dates are missing"], [null, "the MFMS ID is missing"]]);
    expect(r.dealers[0].name).toBe("Bimal Jana");
  });

  it("does not guess at contradictions", () => {
    const r = reg(
      { loa: "F00010", mfms: "100010", prop: "Dipak Manna" }, { loa: "F00011", mfms: "100010", prop: "Gopal Sasmal" },
      { loa: "F00012", mfms: "100012", prop: "Haripada Dolui" }, { loa: "F00012", mfms: "1000012", prop: "Haripada Dolui" },
      { loa: "F00013", mfms: "100013", prop: "Joydeb Kumar Samanta" }, { loa: "F00013", mfms: "100013", prop: "Palash Kumar Mondal" },
      { loa: "YES", mfms: "100014", prop: "Nitai Pal" });
    expect(r.dealers).toEqual([]);
    expect(r.corrections.map((c) => c.problem)).toEqual([
      expect.stringMatching(/also on LOA F00011/), expect.stringMatching(/also on LOA F00010/), expect.stringMatching(/different MFMS IDs/),
      expect.stringMatching(/different people/), expect.stringMatching(/not an LOA number/)]);
  });

  it("accepts spelling differences of the same name", () => {
    expect(reg({ loa: "F00015", mfms: "100015", prop: "Subodh Maity" }, { loa: "F00015", mfms: "100015", prop: "SUBHODH MAITI" }).corrections).toEqual([]);
  });

  it("lists applicants once they are not dealers, and never repeats an Aadhaar number", () => {
    const r = reg({ loa: "NEW", prop: "Rabin Das" }, { loa: "F00020", mfms: "100020", prop: "Rabin Das" }, { loa: "NEW1234", prop: "Sudip Ari" }, { loa: "NEW", prop: "2345 6789 0123 - ADHAR", concern: "Tapan Roy" });
    expect(r.applicants.map((a) => a.proprietor)).toEqual(["Sudip Ari", "[Aadhaar number removed] - ADHAR"]);
    expect(JSON.stringify(r)).not.toContain("0123");
  });
});
