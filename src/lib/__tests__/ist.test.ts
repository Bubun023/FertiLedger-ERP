import { describe, expect, it } from "vitest";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { addDays, daysBetween, fyStart, istToday, lastMonth, monthStart } from "../ist";
import { formatDate, formatDateTime } from "../utils";

describe("the Indian date", () => {
  it("changes at midnight in India, not at 5:30 in the morning", () => {
    expect(istToday(new Date("2026-12-31T18:29:59Z"))).toBe("2026-12-31");
    expect(istToday(new Date("2026-12-31T18:30:00Z"))).toBe("2027-01-01");
    expect(istToday(new Date("2027-01-01T18:29:59Z"))).toBe("2027-01-01");
  });
  it("month, previous month and financial year", () => {
    expect(monthStart("2026-12-31")).toBe("2026-12-01");
    expect(lastMonth("2027-01-01")).toEqual({ from: "2026-12-01", to: "2026-12-31" });
    expect(lastMonth("2028-03-31")).toEqual({ from: "2028-02-01", to: "2028-02-29" });
    expect(fyStart("2027-01-01")).toBe("2026-04-01");
    expect(fyStart("2027-03-31")).toBe("2026-04-01");
    expect(fyStart("2027-04-01")).toBe("2027-04-01");
  });
  it("counts days", () => {
    expect(addDays("2026-12-31", 1)).toBe("2027-01-01");
    expect(addDays("2027-03-01", -1)).toBe("2027-02-28");
    expect(daysBetween("2026-12-31", "2027-01-02")).toBe(2);
    expect(daysBetween("2027-01-02", "2026-12-31")).toBe(-2);
  });
  it("shows moments in Indian time", () => {
    expect(formatDate("2026-12-31T19:00:00Z")).toBe("01/01/2027");
    expect(formatDate("2027-01-01")).toBe("01/01/2027");
    expect(formatDateTime("2026-12-31T19:00:00Z")).toMatch(/^01\/01\/2027 (00|24):30$/);
  });
});

it("no screen or action takes the date from the UTC clock (use src/lib/ist.ts)", () => {
  const files = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
    const p = join(dir, f);
    return statSync(p).isDirectory() ? (f === "__tests__" ? [] : files(p)) : /\.tsx?$/.test(f) && f !== "ist.ts" ? [p] : [];
  });
  const bad = files("src").filter((p) => /new Date\(\)\.(toISOString\(\)\.(slice|split|substring)|get(Month|FullYear|Date)\(\))|\bnow\.get(Month|FullYear)\(\)/.test(readFileSync(p, "utf8")));
  expect(bad).toEqual([]);
});
