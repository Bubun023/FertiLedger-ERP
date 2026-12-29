import { describe, expect, it } from "vitest";
import { ageText, cannotInvoiceTogether, challanIssue, invoiceItems, paperNo, type ChallanLine, type OpenChallan } from "@/lib/sale-challans";

const line = (o: Partial<ChallanLine>) => ({ id: "l", product_id: "p", batch_id: "b", batch_number: "B1", expiry_date: null, unit_of_measure: "BAG", unit_rate: 0, pending_qty: 5, ...o }) as ChallanLine;
const challan = (o: Partial<OpenChallan>) => ({ id: "c", challan_no: "SCH/26-27/00001", book_no: null, manual_no: "101", challan_date: "2026-12-24", party_id: "A", from_location: "L1", pending_qty: 5, lines: [line({})], ...o }) as OpenChallan;
const products = [{ id: "p", hsn: "3102", gstRate: 5, price: 300 }];

describe("challans on one invoice", () => {
  it("must be of one party with something left", () => {
    expect(cannotInvoiceTogether([])).toMatch(/at least one/);
    expect(cannotInvoiceTogether([challan({}), challan({ party_id: "B" })])).toMatch(/one party/);
    expect(cannotInvoiceTogether([challan({ pending_qty: 0 })])).toMatch(/Nothing is left/);
    expect(cannotInvoiceTogether([challan({ draft_invoices: "INV/26-27/00009" })])).toMatch(/INV\/26-27\/00009 is already made/);
    expect(cannotInvoiceTogether([challan({}), challan({})])).toBeNull();
  });
  it("become items, oldest delivery first, only what is pending", () => {
    const { header, items } = invoiceItems([
      challan({ id: "2", manual_no: "105", challan_date: "2026-12-26", from_location: "L2", lines: [line({ id: "l3", unit_rate: 290 })] }),
      challan({ id: "1", book_no: "B2", lines: [line({ id: "l1" }), line({ id: "l2", pending_qty: 0 })] }),
    ], products);
    expect(header).toBe("L1");
    expect(items.map((i) => [i.challan_line_id, i.location_id, i.unit_price, i.challan])).toEqual([["l1", "", 300, "B2-101 of 24-12-2026"], ["l3", "L2", 290, "105 of 26-12-2026"]]);
    expect(items[0]).toMatchObject({ hsn_code: "3102", gst_rate: 5, qty: 5, batch_id: "b" });
  });
});
it("small texts", () => {
  expect([paperNo({ book_no: "7", manual_no: "12" }), paperNo({ book_no: null, manual_no: "12" })]).toEqual(["7-12", "12"]);
  expect([ageText(0), ageText(1), ageText(9), ageText(null)]).toEqual(["today", "1 day", "9 days", ""]);
  expect([challanIssue("Challan blocked: no licence"), challanIssue("Challan on hold: x"), challanIssue("Not enough stock"), challanIssue(undefined)]).toEqual(["BLOCK", "HOLD", null, null]);
});
