import { describe, expect, it } from "vitest";
import { remainingToReinvoice } from "@/lib/sales-returns";

const line = (product_id: string, return_qty: number, batch = "B1") => ({ product_id, return_qty, batch });

describe("remainingToReinvoice", () => {
  it("returns every credited line in full when nothing was re-invoiced", () => {
    const out = remainingToReinvoice([line("A", 8), line("B", 2)], new Map());
    expect(out.map((o) => o.qty)).toEqual([8, 2]);
  });

  it("absorbs what was already re-invoiced, per product, in line order", () => {
    const out = remainingToReinvoice([line("A", 5, "B1"), line("A", 3, "B2"), line("B", 2)], new Map([["A", 6]]));
    expect(out).toEqual([{ line: line("A", 3, "B2"), qty: 2 }, { line: line("B", 2), qty: 2 }]);
  });

  it("drops products that are fully re-invoiced", () => {
    expect(remainingToReinvoice([line("A", 8)], new Map([["A", 8]]))).toEqual([]);
    expect(remainingToReinvoice([line("A", 8)], new Map([["A", 10]]))).toEqual([]);
  });

  it("keeps three decimals for loose quantities", () => {
    expect(remainingToReinvoice([line("A", 1.5)], new Map([["A", 0.25]]))[0].qty).toBe(1.25);
  });
});
