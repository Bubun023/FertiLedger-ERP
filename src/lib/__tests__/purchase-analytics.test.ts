import { describe, expect, it } from "vitest";
import { addRows, monthLabel, monthsBetween, presets, show, sumCells, type AnalyticsRow } from "../purchase-analytics";

const c = (bills: number, tonnes: number | null, value = 0.1) => ({ bills, tonnes, value, gross: value, qty: 1 });
describe("purchase analytics", () => {
  it("months between two dates", () => {
    expect(monthsBetween("2026-11-30", "2027-02-01")).toEqual(["2026-11", "2026-12", "2027-01", "2027-02"]);
    expect(monthLabel("2027-01")).toBe("Jan 2027");
  });
  it("sums without paisa dust, and no figure stays no figure", () => {
    expect(sumCells({ a: c(1, 1.5), b: c(2, null), d: c(1, 2) }, "value")).toBe(0.3);
    expect(sumCells({ a: c(1, 1.5), b: c(2, null) }, "tonnes")).toBe(1.5);
    expect(sumCells({ b: c(2, null) }, "tonnes")).toBeNull();
    const rows = [{ months: { a: c(1, 1) } }, { months: {} }, { months: { a: c(4, null) } }] as unknown as AnalyticsRow[];
    expect([addRows(rows, "a", "bills"), addRows(rows, "b", "bills")]).toEqual([5, null]);
    expect([show(null, "bills"), show(1216549.98, "gross"), show(1234.5, "tonnes")]).toEqual(["–", "12,16,549.98", "1,234.5"]);
  });
  it("ready-made periods cross the year and the financial year", () => {
    expect(presets("2027-01-01").map((x) => x.slice(1))).toEqual([["2027-01-01", "2027-01-01"], ["2026-11-01", "2027-01-01"], ["2026-04-01", "2027-01-01"], ["2025-04-01", "2026-03-31"]]);
    expect(presets("2027-04-02")[2]).toEqual(["FY 2027-28", "2027-04-01", "2027-04-02"]);
  });
});
