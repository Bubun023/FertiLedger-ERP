import { describe, expect, it } from "vitest";
import { orderFilters, orderQuery, quotationFilters } from "../order-list";

describe("order and quotation list filters", () => {
  it("each list knows its own statuses and ignores the rest", () => {
    expect(orderFilters({ status: "confirmed", show: "short", order: "x" })).toEqual({ status: "CONFIRMED", show: "SHORT", q: "", from: "", to: "", page: 1 });
    expect(orderFilters({ status: "SENT", show: "lapsed" })).toMatchObject({ status: "ALL", show: "ALL" });
    expect(quotationFilters({ status: "SENT", show: "lapsed" })).toMatchObject({ status: "SENT", show: "LAPSED" });
  });
  it("writes only what is set, and reads it back", () => {
    expect(orderQuery(orderFilters())).toBe("");
    const f = orderFilters({ status: "PARTIALLY_INVOICED", show: "open", q: "SO 1", from: "2026-12-01", page: "2" });
    expect(orderQuery(f)).toBe("?q=SO+1&from=2026-12-01&page=2&status=PARTIALLY_INVOICED&show=open");
    expect(orderFilters(Object.fromEntries(new URLSearchParams(orderQuery(f))))).toEqual(f);
  });
});
