import { describe, expect, it } from "vitest";
import { dayBefore, goodsSold, packDate, saleDocs, totalsBy, type SaleLine } from "@/lib/daily-pack";

const line = (o: Partial<SaleLine>): SaleLine => ({ doc_type: "INVOICE", doc_number: "INV/1", original_number: null, party: "A", product: "Urea", unit: "BAG",
  qty: 1, taxable: 100, cgst: 2.5, sgst: 2.5, igst: 0, cess: 0, doc_total: null, ...o });

describe("daily pack", () => {
  const lines = [line({ doc_total: 210 }), line({ product: "DAP", qty: 2 }), line({ doc_type: "CREDIT_NOTE", doc_number: "CN/1", original_number: "INV/1", qty: -1, taxable: -100, cgst: -2.5, sgst: -2.5, doc_total: -105 }),
    line({ doc_type: "CREDIT_NOTE", doc_number: "CN/2", product: null, qty: null, taxable: -10, cgst: 0, sgst: 0, doc_total: -10 })];
  it("adds lines up to documents", () => {
    const d = saleDocs(lines, new Map([["INV/1", "CREDIT"]]));
    expect(d.map((x) => [x.type, x.number, x.taxable, x.gst, x.total])).toEqual([["Tax invoice, credit", "INV/1", 200, 10, 210], ["Credit note", "CN/1", -100, -5, -105], ["Credit note", "CN/2", -10, 0, -10]]);
    expect(totalsBy(d, (x) => x.type, (x) => x.total)).toEqual([{ label: "Tax invoice, credit", count: 1, total: 210 }, { label: "Credit note", count: 2, total: -115 }]);
  });
  it("nets returned goods and skips value-only notes", () => {
    expect(goodsSold(lines)).toEqual([{ product: "DAP", unit: "BAG", qty: 2, taxable: 100 }, { product: "Urea", unit: "BAG", qty: 0, taxable: 0 }]);
  });
  it("chooses the day", () => {
    const t = "2026-12-26";
    expect([undefined, "2026-12-01", "2027-01-01", "2026-02-31", "x"].map((d) => packDate(d, t))).toEqual([t, "2026-12-01", t, t, t]);
    expect(dayBefore("2027-01-01")).toBe("2026-12-31");
  });
});
