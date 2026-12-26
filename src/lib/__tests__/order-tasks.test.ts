import { describe, expect, it } from "vitest";
import { dueLabel, mayCloseTask } from "@/lib/daily-work";

describe("order tasks", () => {
  it.each([["2026-12-26", "Due today"], ["2026-12-27", "Due tomorrow"], ["2026-12-25", "1 day late"], ["2026-12-20", "6 days late"], ["2027-01-02", "Due 02/01/2027"]])(
    "labels %s", (due, text) => expect(dueLabel(due, "2026-12-26")).toBe(text));
  it("who may tick", () => {
    const t = { assigned_to: "a", created_by: "b" };
    const me = (userId: string, isAdmin = false, canWrite = true) => ({ userId, isAdmin, canWrite });
    expect([me("a"), me("b"), me("c"), me("c", true), me("a", false, false)].map((m) => mayCloseTask(t, m))).toEqual([true, true, false, true, false]);
    expect(mayCloseTask({ assigned_to: null, created_by: "b" }, me("c"))).toBe(true);
  });
});
