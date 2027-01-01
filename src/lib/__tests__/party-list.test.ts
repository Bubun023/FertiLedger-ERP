import { describe, expect, it } from "vitest";
import { partyAreas, partyFilters, partyQuery } from "../party-list";

describe("parties list filters", () => {
  it("nothing set: active parties, first page, clean address", () => {
    expect(partyFilters()).toEqual({ archived: false, approval: "ALL", district: "", sub: "", q: "", page: 1 });
    expect(partyQuery(partyFilters({ approval: "nonsense", page: "-3", archived: "yes" }))).toBe("");
  });
  it("writes what is set, and reads it back", () => {
    const f = partyFilters({ archived: "1", approval: "pending", district: "24 Parganas & Co", sub: "Sadar", q: " f12 rai ", page: "4" });
    expect(partyQuery(f)).toBe("?archived=1&approval=pending&district=24+Parganas+%26+Co&sub=Sadar&q=f12+rai&page=4");
    expect(partyFilters(Object.fromEntries(new URLSearchParams(partyQuery(f))))).toEqual(f);
  });
  it("sub-divisions follow the chosen district", () => {
    const areas: [string | null, string | null][] = [["Pune", "Haveli"], ["Howrah", "Sadar"], ["Pune", null], [null, "Loose"]];
    expect(partyAreas(areas, "")).toEqual({ districts: ["Howrah", "Pune"], subs: ["Haveli", "Loose", "Sadar"] });
    expect(partyAreas(areas, "Pune").subs).toEqual(["Haveli"]);
  });
});
