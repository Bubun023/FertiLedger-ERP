import { describe, expect, it } from "vitest";
import { invoiceFilters, invoiceQuery } from "../invoice-list";

describe("invoice list filters", () => {
  it("reads the address and ignores nonsense and the parameters of the form", () => {
    expect(invoiceFilters({ order: "x", challans: "a,b" })).toEqual({ status: "ALL", q: "", from: "", to: "", page: 1, type: "ALL", show: "ALL" });
    expect(invoiceFilters({ type: "bribe", show: "overdue", status: "draft" })).toMatchObject({ type: "ALL", show: "OVERDUE", status: "DRAFT" });
  });
  it("writes only what is set, and reads it back", () => {
    expect(invoiceQuery(invoiceFilters())).toBe("");
    const f = invoiceFilters({ type: "b2c_large", show: "unpaid", q: "INV/26-27/00001", page: "3" });
    expect(invoiceQuery(f)).toBe("?q=INV%2F26-27%2F00001&page=3&type=b2c_large&show=unpaid");
    expect(invoiceFilters(Object.fromEntries(new URLSearchParams(invoiceQuery(f))))).toEqual(f);
  });
});
