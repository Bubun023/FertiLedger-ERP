import { describe, expect, it } from "vitest";
import { STANDARD_TASKS, exportRanges, istToday } from "@/lib/daily-work";
import { dbErrorMessage, isMissingUpdate } from "@/lib/db-error";
import { probeStatus, projectRef } from "@/lib/schema-check";

describe("daily work dates", () => {
  it("uses the Indian date", () => {
    expect(istToday(new Date("2026-12-25T18:29:00Z"))).toBe("2026-12-25");
    expect(istToday(new Date("2026-12-25T18:31:00Z"))).toBe("2026-12-26");
  });
  it("weeks run Monday to Sunday and months cross the year", () => {
    const r = Object.fromEntries(exportRanges("2027-01-03").map((x) => [x.label, `${x.from}..${x.to}`]));   // a Sunday
    expect(r).toEqual({ Today: "2027-01-03..2027-01-03", Yesterday: "2027-01-02..2027-01-02", "This week": "2026-12-28..2027-01-03",
      "Last week": "2026-12-21..2026-12-27", "This month": "2027-01-01..2027-01-03", "Last month": "2026-12-01..2026-12-31" });
  });
  it("has the client's nine tasks once each", () => {
    expect(new Set(STANDARD_TASKS.map((t) => t.name.toUpperCase())).size).toBe(9);
  });
});

describe("missing database updates", () => {
  it.each([
    ["Could not find the 'farmer_type' column of 'farmers' in the schema cache", "farmers.farmer_type"],
    ["Could not find the table 'public.work_tasks' in the schema cache", "work_tasks"],
    ["Could not find the function public.rpt_work_tasks without parameters in the schema cache", "rpt_work_tasks"],
    ["column parties.addr_village does not exist", "parties.addr_village"],
  ])("explains %s", (msg, what) => {
    expect(isMissingUpdate(msg)).toBe(true);
    expect(dbErrorMessage(new Error(msg), "x")).toContain(`missing an update (${what})`);
  });
  it("leaves other messages alone", () => {
    expect(dbErrorMessage(new Error("Insufficient stock"), "x")).toBe("Insufficient stock");
    expect(dbErrorMessage("odd", "fallback")).toBe("fallback");
  });
  it("reads probe results and the project id", () => {
    expect([probeStatus(null), probeStatus({ code: "42501" }), probeStatus({ code: "42703" }), probeStatus({ code: "PGRST205" }), probeStatus({ code: "XX" })])
      .toEqual(["OK", "OK", "MISSING", "MISSING", "ERROR"]);
    expect(projectRef("https://abcd.supabase.co")).toBe("abcd");
    expect(projectRef(undefined)).toBe("not set");
  });
});
