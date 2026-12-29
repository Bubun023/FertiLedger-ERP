import { describe, expect, it } from "vitest";
import { containsAny, voucherFilters, voucherQuery } from "../voucher-list";

describe("voucher list filters", () => {
  it("reads the address and ignores nonsense", () => {
    expect(voucherFilters({})).toEqual({ status: "ALL", q: "", from: "", to: "", page: 1 });
    expect(voucherFilters({ status: "draft", q: " JV-1 ", from: "2026-04-01", to: "2026-02-31", page: "3" }))
      .toEqual({ status: "DRAFT", q: "JV-1", from: "2026-04-01", to: "", page: 3 });
    expect(voucherFilters({ status: "X", page: "-2" })).toMatchObject({ status: "ALL", page: 1 });
    expect(voucherFilters({ page: "1.5", q: ["a", "b"] })).toMatchObject({ page: 1, q: "a" });
  });
  it("writes only what is set, and reads it back", () => {
    expect(voucherQuery(voucherFilters())).toBe("");
    const f = voucherFilters({ status: "POSTED", q: "a&b", to: "2026-12-30", page: "2" });
    expect(voucherQuery(f)).toBe("?status=POSTED&q=a%26b&to=2026-12-30&page=2");
    expect(voucherFilters(Object.fromEntries(new URLSearchParams(voucherQuery(f))))).toEqual(f);
  });
  it("takes the search text literally", () => {
    expect(containsAny(["a", "b"], "x,y")).toBe('a.ilike."%x,y%",b.ilike."%x,y%"');
    expect(containsAny(["a"], '50%_"')).toBe('a.ilike."%50\\\\%\\\\_\\"%"');
  });
});
