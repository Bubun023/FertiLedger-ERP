import { describe, expect, it } from "vitest";
import { defaultPeriod, isIsoDate } from "@/lib/agri-insights";
import { csvCell } from "@/lib/csv-export";

describe("agri insights helpers", () => {
  it("defaults to the first of the month until today, in local time", () => {
    expect(defaultPeriod(new Date("2026-12-20T18:00:00Z"))).toEqual({ from: "2026-12-01", to: "2026-12-20" });
    expect(defaultPeriod(new Date("2026-12-31T18:35:00Z"))).toEqual({ from: "2027-01-01", to: "2027-01-01" });
  });

  it("accepts only real ISO dates", () => {
    expect(isIsoDate("2026-12-20")).toBe(true);
    expect(isIsoDate("2026-13-01")).toBe(false);
    expect(isIsoDate("20-12-2026")).toBe(false);
    expect(isIsoDate(undefined)).toBe(false);
  });
});

describe("csvCell", () => {
  it("quotes separators and doubles quotes", () => {
    expect(csvCell('Ram "Babu", Rampur')).toBe('"Ram ""Babu"", Rampur"');
    expect(csvCell(null)).toBe("");
  });
  it("neutralises spreadsheet formulas but keeps negative numbers", () => {
    expect(csvCell("=HYPERLINK(\"x\")")).toBe("\"'=HYPERLINK(\"\"x\"\")\"");
    expect(csvCell("@SUM(A1)")).toBe("'@SUM(A1)");
    expect(csvCell("-12.5")).toBe("-12.5");
    expect(csvCell(-3)).toBe("-3");
  });
});
