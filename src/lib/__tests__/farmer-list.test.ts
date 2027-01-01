import { describe, expect, it } from "vitest";
import { farmerFilters, farmerQuery } from "../farmer-list";

describe("farmers list filters", () => {
  it("nothing or nonsense: active farmers, first page, clean address", () => {
    expect(farmerFilters()).toEqual({ archived: false, kyc: "ALL", district: "", q: "", page: 1 });
    expect(farmerQuery(farmerFilters({ kyc: "maybe", page: "0", archived: "yes" }))).toBe("");
  });
  it("writes what is set, and reads it back", () => {
    const f = farmerFilters({ archived: "1", kyc: "not_collected", district: "South & North", q: " ram 98 ", page: "3" });
    expect(farmerQuery(f)).toBe("?archived=1&kyc=not_collected&district=South+%26+North&q=ram+98&page=3");
    expect(farmerFilters(Object.fromEntries(new URLSearchParams(farmerQuery(f))))).toEqual(f);
  });
});
