import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { computeLine } from "../gst";
import { addDays, autoRound, computePurchaseLine, daysBetween, purchaseTotals, type PurchaseLineInput } from "../purchase-line";

const base: PurchaseLineInput = { qty: 100, unitPrice: 300, gstRate: 5, isInterstate: false };
const gstOf = (c: { cgst: number; sgst: number; igst: number }) => Math.round((c.cgst + c.sgst + c.igst) * 100) / 100;

describe("purchase line", () => {
  it("a plain percent before GST is what it always was", () => {
    for (const [qty, unitPrice, pct, gstRate] of [[100, 300, 0, 5], [7, 33.33, 2.5, 18], [1.5, 999.99, 12.34, 12]]) {
      const { lineTotal, taxable, igst, gross, discount } = computeLine({ qty, unitPrice, discountPercent: pct, gstRate, isInterstate: true });
      expect(computePurchaseLine({ qty, unitPrice, gstRate, isInterstate: true, discountValue: pct })).toMatchObject({ lineTotal, taxable, igst, gross, discount, error: null });
      const c = computePurchaseLine({ qty, unitPrice, gstRate, isInterstate: false, discountValue: pct });
      expect([c.taxable, c.cgst]).toEqual([taxable, c.sgst]);
    }
  });
  it("a company's bill: 29 tonnes = 580 bags, rebate Rs 1,000 a tonne, GST rounded half by half, to the paisa", () => {
    const bill = { taxable: 1158619.02, cgst: 28965.48, sgst: 28965.48, lineTotal: 1216549.98, gross: 1187619.02, discount: 29000 };
    const bags = { qty: 580, gstRate: 5, isInterstate: false, discountType: "AMOUNT" as const, discountValue: 29000 };
    expect(computePurchaseLine({ ...bags, unitPrice: 2047.619 })).toMatchObject(bill);
    expect(computePurchaseLine({ ...bags, unitPrice: 0, enteredTotal: 1216549.98 })).toMatchObject({ ...bill, unitPrice: 2047.619 });
  });
  it("rupees off before GST", () => {
    expect(computePurchaseLine({ ...base, discountType: "AMOUNT", discountValue: 200 })).toMatchObject({ gross: 30000, discount: 200, taxable: 29800, cgst: 745, sgst: 745, lineTotal: 31290 });
  });
  it("the client's bill: amount 29,790 with 5% GST inside, GST inside", () => {
    const c = computePurchaseLine({ ...base, unitPrice: 0, enteredTotal: 29790 });
    expect([c.taxable, gstOf(c), c.lineTotal, c.unitPrice]).toEqual([28371.42, 1418.58, 29790, 283.7142]);
  });
  it("a typed total is kept to the paisa, whatever the discount, and typing the rate back gives the same", () => {
    for (const enteredTotal of [100, 29790, 139107.88, 1224576.06, 0.01]) for (const gstRate of [0, 5, 18]) for (const qty of [1, 3, 47.5, 4500])
      for (const totalBasis of ["AFTER_TAX", "BEFORE_TAX"] as const) for (const [discountType, discountValue] of [["PERCENT", 0.671], ["AMOUNT", 200]] as const) {
        const c = computePurchaseLine({ qty, unitPrice: 0, gstRate, isInterstate: true, enteredTotal, totalBasis, discountType, discountValue });
        expect(totalBasis === "AFTER_TAX" ? c.lineTotal : c.taxable).toBe(enteredTotal);
        expect(Math.round((c.gross - c.discount - c.taxable) * 100) + 0).toBe(0);
        expect(Math.abs(gstOf(c) - (c.taxable * gstRate) / 100)).toBeLessThan(0.0151);
        const again = computePurchaseLine({ qty, unitPrice: c.unitPrice, gstRate, isInterstate: true, discountType, discountValue });
        expect(Math.abs(again.taxable - c.taxable)).toBeLessThanOrEqual(0.02 + qty * 0.00006);
      }
  });
  it("round-off changes what is paid, not the GST", () => {
    const c = computePurchaseLine({ qty: 3, unitPrice: 33.33, gstRate: 5, isInterstate: false, roundMode: "AUTO" });
    expect([c.taxable, c.lineTotal, c.roundOff, gstOf(c)]).toEqual([99.99, 105, 0.01, 5]);
    expect(computePurchaseLine({ ...base, roundMode: "MANUAL", roundOff: -0.12 }).lineTotal).toBe(31499.88);
    expect(computePurchaseLine({ ...base, roundMode: "MANUAL", roundOff: 11 }).error).toContain("at most");
  });
  it("refuses a discount above the price", () => {
    expect(computePurchaseLine({ ...base, discountType: "AMOUNT", discountValue: 30001 }).error).toContain("more than the price");
    expect(computePurchaseLine({ ...base, discountValue: 100, enteredTotal: 5 }).error).toContain("100%");
  });
  it("reverse charge: no GST in a typed total, and the round-off is on the value", () => {
    const c = computePurchaseLine({ ...base, unitPrice: 300.007, isRcm: true, discountType: "AMOUNT", discountValue: 200, roundMode: "AUTO" });
    expect([c.taxable, c.roundOff, c.payable]).toEqual([29800.7, 0.3, 29801]);
    expect(computePurchaseLine({ ...base, isRcm: true, enteredTotal: 1000 }).taxable).toBe(1000);
  });
});

describe("purchase totals", () => {
  const l = (o: Partial<PurchaseLineInput>) => computePurchaseLine({ ...base, ...o });
  it("automatic, typed, and together with item round-offs", () => {
    const lines = [l({ qty: 1, unitPrice: 100.37 }), l({ qty: 1, unitPrice: 50.11, roundMode: "AUTO" })];
    const auto = purchaseTotals(lines, { otherCharges: 12.5, isRcm: false, roundMode: "AUTO", roundOff: 0 });
    expect(Number.isInteger(auto.net)).toBe(true);
    expect(auto.net).toBeCloseTo(auto.taxable + auto.gst + 12.5 + auto.roundOff, 2);
    expect(auto.roundOff).toBeCloseTo(auto.lineRound + auto.invoiceRound, 2);
    expect(purchaseTotals([l({ enteredTotal: 139108 })], { otherCharges: 0, isRcm: false, roundMode: "MANUAL", roundOff: -0.12 }).net).toBe(139107.88);
    expect(purchaseTotals(lines, { otherCharges: 0, isRcm: false, roundMode: "MANUAL", roundOff: 50 }).error).toContain("at most");
    expect(purchaseTotals([lines[0], l({ discountType: "AMOUNT", discountValue: 1e9 })], { otherCharges: 0, isRcm: false, roundMode: "NONE", roundOff: 0 }).error).toContain("Item 2");
  });
  it("nearest rupee", () => { expect([12.49, 12.5, 1224576.06, 7].map(autoRound)).toEqual([-0.49, 0.5, -0.06, 0]); });
});

it("due date and days", () => {
  expect(addDays("2027-01-01", 30)).toBe("2027-01-31");
  expect(daysBetween("2027-01-01", "2027-03-01")).toBe(59);
  expect([addDays("", 3), addDays("2027-01-01", NaN), daysBetween("2027-01-01", "")]).toEqual(["", "", null]);
});

it("the standard accounts of migration 097 are those of the app", () => {
  const pick = (file: string, re: RegExp) => Array.from(readFileSync(file, "utf8").matchAll(re)).map((m) => m.slice(1).map((x) => x ?? "").join("|")).sort();
  const app = pick("src/actions/accounting.ts", /\{\s*code:\s*'(\d+)',\s*name:\s*'([^']+)',\s*type:\s*'(\w+)',\s*group:\s*'([^']+)',\s*ctrl:\s*(?:'(\w+)'|null)\s*\}/g);
  expect(app.length).toBeGreaterThan(30);
  expect(pick("supabase/migrations/097_purchase_form_and_accounts.sql", /\('(\d{4})', '([^']+)', '(\w+)', '([^']+)', (?:'(\w+)'|NULL)\)/g)).toEqual(app);
});
