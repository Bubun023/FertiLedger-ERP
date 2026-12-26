import { describe, expect, it } from "vitest";
import { changeText, csvRow, fieldLabel, istParts, leadChanges, lifeSummary, showValue, typeLabel, typeTables, type AuditRow } from "../audit";

const row = (o: Partial<AuditRow>): AuditRow => ({
  id: "1", at: "2026-12-26T18:45:05+00:00", user_name: "Asha", user_email: "a@x.test", user_role: "SUPER_ADMIN", kind: "EDITED", action: "UPDATE",
  table_name: "parties", record_id: "r", record_label: "Krishi", reason: null, source: "db", parent_table: null, parent_label: null, changes: [], items: 0, ...o });

describe("audit wording", () => {
  it("shows Indian time, also past midnight", () => expect(istParts("2026-12-26T18:45:05+00:00")).toEqual({ date: "27-12-2026", time: "12:15:05 AM" }));
  it("names fields and types", () => {
    expect(fieldLabel("customer_id")).toBe("Customer");
    expect(fieldLabel("mfms_dd_number")).toBe("MFMS DD number");
    expect(fieldLabel("credit_limit")).toBe("Credit limit");
    expect(typeLabel("purchase_returns")).toBe("Debit note");
    expect(typeLabel("some_new_table")).toBe("Some new table");
    expect(typeTables("group:Sales")).toContain("sales_invoices");
    expect(typeTables("parties")).toEqual(["parties"]);
    expect(typeTables("")).toBeNull();
  });
  it("shows values the way people write them", () => {
    expect(showValue("2026-12-05")).toBe("05-12-2026");
    expect(showValue("true")).toBe("Yes");
    expect(showValue("PARTIALLY_INVOICED", "status")).toBe("Partially invoiced");
    expect(showValue("B2C_SMALL", "invoice_type")).toBe("B2C SMALL");
    expect(showValue("DRAFT", "status")).toBe("Draft");
    expect(showValue("KRISHI", "name")).toBe("KRISHI");
    expect(showValue("500000.00", "credit_limit")).toBe("5,00,000");
    expect(showValue("98000", "phone")).toBe("98000");
    expect(showValue(null)).toBe("(empty)");
  });
  it("before and after", () => {
    expect(changeText({ field: "credit_limit", old: "1000.00", new: "5000.00" }, "EDITED")).toBe("Credit limit: 1,000 → 5,000");
    expect(changeText({ field: "phone", old: "98", new: null }, "EDITED")).toBe("Phone: 98 → (empty)");
    expect(changeText({ field: "phone", old: null, new: "98" }, "CREATED")).toBe("Phone: 98");
    expect(changeText({ field: "aadhaar_encrypted", old: "[not shown]", new: "[not shown]" }, "EDITED")).toContain("never shown");
  });
  it("puts the fields that matter first", () => {
    const changes = [{ field: "address", old: null, new: "x" }, { field: "discount", old: null, new: "0.00" }, { field: "total_amount", old: null, new: "5" }];
    expect(leadChanges({ kind: "CREATED", changes }).map((c) => c.field)).toEqual(["total_amount", "address"]);
  });
  it("one CSV line has everything", () => {
    expect(csvRow(row({ changes: [{ field: "credit_limit", old: "1", new: "2" }], reason: "asked" }))).toEqual(
      ["27-12-2026", "12:15:05 AM", "Asha", "a@x.test", "Super admin", "Edited", "Party", "Krishi", "", "Credit limit: 1 → 2", "asked"]);
  });
  it("sums up who did what to one record", () => {
    const s = lifeSummary([row({ kind: "CANCELLED", user_name: "C" }), row({ user_name: "B2" }), row({ user_name: "B1" }), row({ kind: "CREATED", user_name: "A" })]);
    expect(s.map((x) => `${x.label} ${x.row.user_name} ${x.times}`)).toEqual(["Created A 1", "Last edited B2 2", "Cancelled C 1"]);
  });
});
