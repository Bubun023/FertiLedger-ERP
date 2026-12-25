import { describe, expect, it } from "vitest";
import { isCreditBlock, overBy } from "@/lib/credit";

describe("credit limit preview", () => {
  it("says how much a sale goes over", () => {
    expect([overBy({ available: 100 }, 100), overBy({ available: 100 }, 130.55), overBy({ available: -20 }, 10)]).toEqual([0, 30.55, 30]);
  });
  it("does not check cash sales or parties without a limit", () => {
    expect([overBy({ available: 0 }, 50, "CASH"), overBy({ available: null }, 1e9)]).toEqual([0, 0]);
  });
  it("recognises the database's refusal", () => {
    expect([isCreditBlock("Credit limit: X would owe Rs 5"), isCreditBlock("Insufficient stock"), isCreditBlock(undefined)]).toEqual([true, false, false]);
  });
});
