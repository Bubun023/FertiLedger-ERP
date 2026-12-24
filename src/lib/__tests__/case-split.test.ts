import { describe, expect, it } from "vitest";
import { describeSplit, needsSplit, splitCaseLoose, splitLine } from "@/lib/case-split";

describe("case / loose split", () => {
  it("splits into full cases and loose units", () => {
    expect(splitCaseLoose(47, 20)).toEqual({ cases: 2, caseUnits: 40, looseUnits: 7 });
    expect(splitCaseLoose(40, 20)).toEqual({ cases: 2, caseUnits: 40, looseUnits: 0 });
    expect(splitCaseLoose(7, 20)).toEqual({ cases: 0, caseUnits: 0, looseUnits: 7 });
  });

  it("copes with decimals without floating-point leftovers", () => {
    expect(splitCaseLoose(0.6, 0.2)).toEqual({ cases: 3, caseUnits: 0.6, looseUnits: 0 });
    expect(splitCaseLoose(2.5, 1)).toEqual({ cases: 2, caseUnits: 2, looseUnits: 0.5 });
  });

  it("has nothing to say without a case size or a quantity", () => {
    expect(splitCaseLoose(10, null)).toBeNull();
    expect(splitCaseLoose(10, 0)).toBeNull();
    expect(splitCaseLoose(0, 20)).toBeNull();
    expect(splitCaseLoose(Number.NaN, 20)).toBeNull();
  });

  it("needs a split only for a mix of cases and loose units", () => {
    expect(needsSplit(47, 20)).toBe(true);
    expect(needsSplit(40, 20)).toBe(false);
    expect(needsSplit(7, 20)).toBe(false);
    expect(needsSplit(47, null)).toBe(false);
  });

  it("describes the split", () => {
    expect(describeSplit(47, 20)).toBe("2 cases (40) + 7 loose");
    expect(describeSplit(20, 20)).toBe("1 case (20)");
    expect(describeSplit(5, 20)).toBe("5 loose");
    expect(describeSplit(5, null)).toBeNull();
  });

  it("splits a line: cases stay at the godown, loose goes to the counter", () => {
    const line = { qty: 47, locationId: "G", product: "P" };
    expect(splitLine(line, 20, "K")).toEqual([
      { qty: 40, locationId: "G", product: "P" },
      { qty: 7, locationId: "K", product: "P" },
    ]);
    expect(splitLine(line, 20, null)).toEqual([line]);
    expect(splitLine({ ...line, qty: 40 }, 20, "K")).toEqual([{ ...line, qty: 40 }]);
  });
});
