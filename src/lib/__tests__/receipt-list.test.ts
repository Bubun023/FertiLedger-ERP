import { describe, expect, it } from "vitest";
import { receiptFilters, receiptQuery } from "../receipt-list";

describe("receipt list filters", () => {
  it("reads the address, also the older links, and ignores nonsense", () => {
    expect(receiptFilters({ show: "unidentified" })).toEqual({ status: "ALL", q: "", from: "", to: "", page: 1, type: "ALL", show: "UNIDENTIFIED" });
    expect(receiptFilters({ type: "bribe", show: "x", status: "posted" })).toMatchObject({ type: "ALL", show: "ALL", status: "POSTED" });
  });
  it("writes only what is set, and reads it back", () => {
    expect(receiptQuery(receiptFilters())).toBe("");
    const f = receiptFilters({ type: "payment", show: "unused", q: "UTR 1", page: "3" });
    expect(receiptQuery(f)).toBe("?q=UTR+1&page=3&type=payment&show=unused");
    expect(receiptFilters(Object.fromEntries(new URLSearchParams(receiptQuery(f))))).toEqual(f);
  });
});
