import { describe, expect, it } from "vitest";
import { estimate, isRequestBlock, mayDecideRequest, mayRaiseRequest, requestLabel, toOrder, type RequestLine, type RequestStatus } from "../purchase-requests";

const line = (o: Partial<RequestLine>): RequestLine => ({ id: "l", product_id: "p", product: "Urea", uom: "BAG", qty: 10, est_rate: 5, note: null, approved_qty: 10,
  ordered_qty: 0, draft_qty: 0, remaining_qty: 0, stock: 0, last_rate: null, ...o });
const label = (status: RequestStatus, o: Partial<RequestLine> = {}) => requestLabel({ status, lines: [line(o)] }).text;

describe("requestLabel", () => {
  it("follows an approved request to its orders", () => {
    expect(label("APPROVED", { remaining_qty: 10 })).toBe("Approved, to order");
    expect(label("APPROVED", { remaining_qty: 4, ordered_qty: 6 })).toBe("Approved, partly ordered");
    expect(label("APPROVED", { draft_qty: 10 })).toBe("Order in draft");
    expect(label("APPROVED", { ordered_qty: 10 })).toBe("Ordered");
  });
  it("names the other states", () => {
    expect((["PENDING", "REJECTED", "CANCELLED", "CLOSED"] as const).map((s) => label(s))).toEqual(["Waiting for approval", "Rejected", "Cancelled", "Closed"]);
  });
});
it("only an approved request with something left is to order", () => {
  expect(toOrder({ status: "APPROVED", lines: [line({}), line({ remaining_qty: 1 })] })).toBe(true);
  expect(toOrder({ status: "CLOSED", lines: [line({ remaining_qty: 1 })] })).toBe(false);
});
it("adds up the value and counts products without a rate", () => {
  expect(estimate([{ qty: 3, est_rate: 10.335 }, { qty: 2, est_rate: null }, { qty: 0, est_rate: null }])).toEqual({ total: 31.01, missing: 1 });
});
it("roles", () => {
  expect(["SUPER_ADMIN", "BRANCH_ADMIN", "ACCOUNTANT", "STOCK_MANAGER", "SALES_MANAGER", "VIEWER", null].map((r) => [mayRaiseRequest(r), mayDecideRequest(r)].map(Number).join("")))
    .toEqual(["11", "11", "10", "10", "00", "00", "00"]);
});
it("recognises the refusal", () => {
  expect(isRequestBlock("No approved purchase request for Urea on order PO-1: raise one")).toBe(true);
  expect(isRequestBlock("Purchase request PRQ/26-27/00001: 80 BAG of Urea approved")).toBe(true);
  expect(isRequestBlock("Party X is waiting for approval")).toBe(false);
});
