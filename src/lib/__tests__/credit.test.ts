import { describe, expect, it } from "vitest";
import { creditOverText, extraPercent, isCreditBlock, overBy } from "@/lib/credit";

describe("credit limit preview", () => {
  it("says how much a sale goes over", () => {
    expect([overBy({ available: 100 }, 100), overBy({ available: 100 }, 130.55), overBy({ available: -20 }, 10)]).toEqual([0, 30.55, 30]);
  });
  it("does not check cash sales or parties without a limit", () => {
    expect([overBy({ available: 0 }, 50, "CASH"), overBy({ available: null }, 1e9)]).toEqual([0, 0]);
  });
  it("says who is over and by how much", () => {
    expect(creditOverText("Krishi", { dues_after: 4725, credit_limit: 4000, cash_only: false })).toMatch(/^Krishi owes .*4,725.* .*725.* over the limit of .*4,000/);
    expect(creditOverText("Krishi", { dues_after: 50, credit_limit: 0, cash_only: true })).toContain("over cash-only terms");
    expect([extraPercent({ over_by: 725, credit_limit: 4000 }), extraPercent({ over_by: 5, credit_limit: 0 })]).toEqual([18, null]);
  });
  it("recognises the database's refusal", () => {
    expect([isCreditBlock("Credit limit: X would owe Rs 5"), isCreditBlock("Insufficient stock"), isCreditBlock(undefined)]).toEqual([true, false, false]);
  });
});
