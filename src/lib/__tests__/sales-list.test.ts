import { describe, expect, it } from "vitest";
import { orderQuery } from "../order-list";
import { creditNoteFilters, farmerSaleFilters, returnFilters, returnShow } from "../sales-list";

describe("farmer sale and credit note filters", () => {
  it("reads what it knows and drops the rest", () => {
    expect(farmerSaleFilters({ status: "pos_pending", show: "waiting", page: "2" })).toMatchObject({ status: "POS_PENDING", show: "WAITING", page: 2 });
    expect(creditNoteFilters({ status: "POS_PENDING", show: "waiting", from: "2026-02-31" })).toMatchObject({ status: "ALL", show: "ALL", from: "" });
  });
  it("returns: what needs action unless a status or all is asked for", () => {
    expect([{}, { show: "every" }, { status: "REJECTED" }].map((r) => returnShow(returnFilters(r)))).toEqual(["OPEN", "ALL", "ALL"]);
  });
  it("the address leads back to the same filters", () => {
    const f = farmerSaleFilters({ status: "POSTED", show: "unclaimed", q: "a&b", from: "2026-04-01", page: "3" });
    expect(farmerSaleFilters(Object.fromEntries(new URLSearchParams(orderQuery(f))))).toEqual(f);
  });
});
