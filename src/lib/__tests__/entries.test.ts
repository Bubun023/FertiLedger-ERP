import { describe, expect, it } from "vitest";
import { ENTRY_TYPES, cancelledText, defaultRight, entryChoices, isKept, justAdded } from "@/lib/entries";

const all = { edit: true, cancel: true, delete: true };

describe("entryChoices", () => {
  it("offers nothing without a right", () => {
    expect(entryChoices("sales_invoices", "DRAFT", undefined)).toEqual({ edit: false, cancel: false, delete: false });
  });
  it("offers delete for drafts only", () => {
    expect(entryChoices("sales_invoices", "DRAFT", all)).toEqual(all);
    expect(entryChoices("sales_invoices", "POSTED", all)).toEqual({ edit: true, cancel: true, delete: false });
  });
  it("offers nothing on an entry that is over", () => {
    for (const s of ["CANCELLED", "CLOSED", "FULLY_INVOICED", "FULLY_RECEIVED", "CONVERTED"])
      expect(entryChoices("sales_orders", s, all)).toEqual({ edit: false, cancel: false, delete: false });
  });
  it("never edits credit and debit notes", () => {
    expect(entryChoices("credit_notes", "DRAFT", all).edit).toBe(false);
    expect(entryChoices("purchase_returns", "POSTED", all)).toEqual({ edit: false, cancel: true, delete: false });
  });
});

describe("master data", () => {
  it("archives, restores, and leaves the rest to the database", () => {
    expect(entryChoices("parties", "ACTIVE", all)).toEqual({ edit: true, cancel: true, delete: true, restore: false });
    expect(entryChoices("parties", "ARCHIVED", all)).toEqual({ edit: false, cancel: false, delete: true, restore: true });
    expect(entryChoices("farmers", "ARCHIVED", { edit: true, cancel: false, delete: false }).restore).toBe(false);
  });
  it("lets a new record be finished for 30 minutes", () => {
    const now = Date.parse("2026-12-27T10:00:00Z");
    expect(justAdded("2026-12-27T09:31:00Z", now)).toBe(true);
    expect(justAdded("2026-12-27T09:29:00Z", now)).toBe(false);
    expect(justAdded(null, now)).toBe(false);
  });
  it("offers nothing on a challan that has arrived", () => {
    expect(entryChoices("delivery_challans", "DELIVERED", all)).toEqual({ edit: false, cancel: false, delete: false });
  });
});

describe("papers that are never drafts", () => {
  it("a gate pass is corrected or cancelled", () => {
    expect(entryChoices("gate_passes", "ISSUED", all)).toEqual({ edit: true, cancel: true, delete: false });
    expect(entryChoices("gate_passes", "CANCELLED", all)).toEqual({ edit: false, cancel: false, delete: false });
  });
  it("a closed claim can still be corrected, a rejected return request cannot", () => {
    for (const s of ["OPEN", "SETTLED", "REJECTED", "WRITTEN_OFF"]) expect(entryChoices("cf_claims", s, all)).toEqual({ edit: true, cancel: true, delete: false });
    expect(entryChoices("sales_return_requests", "CREDITED", all).edit).toBe(true);
    expect(entryChoices("sales_return_requests", "REJECTED", all)).toEqual({ edit: false, cancel: false, delete: false });
  });
});

describe("defaultRight", () => {
  it("gives admins everything that exists and others nothing", () => {
    for (const { type, edit } of ENTRY_TYPES) {
      expect(defaultRight("BRANCH_ADMIN", type)).toEqual({ edit, cancel: true, delete: !isKept(type) });
      expect(defaultRight("SALES_MANAGER", type)).toEqual({ edit: false, cancel: false, delete: false });
    }
  });
});

describe("cancelledText", () => {
  it("says who, when (Indian date) and why", () => {
    expect(cancelledText({ cancelled_by_name: "Ravi", cancelled_at: "2026-12-25T20:00:00Z", cancel_reason: "entered twice" })).toBe("Cancelled by Ravi on 26-12-2026: entered twice");
    expect(cancelledText({ cancel_reason: "old" })).toBe("Cancelled: old");
    expect(cancelledText({})).toBeNull();
  });
});
