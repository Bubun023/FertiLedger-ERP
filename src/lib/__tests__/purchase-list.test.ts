import { describe, expect, it } from "vitest";
import { orderQuery } from "../order-list";
import { billFilters, poFilters } from "../purchase-list";

describe("purchase list filters", () => {
  it("each list knows its own statuses", () => {
    expect(billFilters({ status: "posted", show: "overdue" })).toMatchObject({ status: "POSTED", show: "OVERDUE" });
    expect(billFilters({ status: "SENT", show: "late" })).toMatchObject({ status: "ALL", show: "ALL" });
    expect(poFilters({ status: "sent", show: "late", request: "x" })).toEqual({ status: "SENT", show: "LATE", q: "", from: "", to: "", page: 1 });
  });
  it("reads back what it wrote", () => {
    const f = poFilters({ status: "PARTIALLY_RECEIVED", show: "open", q: "PRQ/26-27", page: "4" });
    expect(poFilters(Object.fromEntries(new URLSearchParams(orderQuery(f))))).toEqual(f);
  });
});
