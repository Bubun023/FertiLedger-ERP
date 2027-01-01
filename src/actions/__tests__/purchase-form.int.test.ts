/** The purchase form of migration 097 (discount, typed total, round-off, due date) through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, form, glBalance, idByName, mustSucceed, seedStock, today } from "@/test/int/helpers";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";
import { getPurchaseAnalytics } from "@/actions/purchase-analytics";
import { addDays } from "@/lib/purchase-line";
import { sumCells } from "@/lib/purchase-analytics";

let head: Record<string, string | number | boolean>, item: Record<string, unknown>;
beforeAll(async () => {
  await signInAs("admin"); actAs("admin");
  const s = await seedStock("PF");
  head = { supplier_id: await idByName("parties", "Kisan Fertilisers Ltd"), invoice_date: today, received_at_location: s.location };
  item = { product_id: s.product, hsn_code: "3102", received_qty: 100, unit_of_measure: "BAG", unit_price: 300, gst_rate: 5 };
});
const save = async (fields: object, lines: object[]) => {
  const r = await createPurchaseInvoice({}, form({ ...head, ...fields }, lines.map((l) => ({ ...item, ...l }))));
  mustSucceed(r, "createPurchaseInvoice");
  return (await admin.from("purchase_invoices").select("*, lines:purchase_invoice_lines(*)").eq("id", r.invoiceId!).single()).data!;
};

describe("purchase form", () => {
  it("total typed, discount in rupees, item and invoice round-off: posted as paid", async () => {
    const pi = await save({ payment_terms_days: 45, round_mode: "AUTO", other_charges: 10.4 }, [
      { unit_price: 0, entered_total: 29790, total_basis: "AFTER_TAX", discount_type: "AMOUNT", discount_value: 200 },
      { received_qty: 3, unit_price: 33.35, round_mode: "AUTO" }]);
    expect(pi).toMatchObject({ due_date: addDays(today, 45), round_off_auto: true });
    expect(Number.isInteger(Number(pi.net_payable))).toBe(true);
    expect(pi.lines.find((l: { line_no: number }) => l.line_no === 1)).toMatchObject({ entered_total: 29790, line_total: 29790, taxable_amount: 28371.42, cgst_amount: 709.29, sgst_amount: 709.29, discount_type: "AMOUNT", discount_value: 200, discount_basis: "BEFORE_TAX", discount_amount: 200, unit_price: 285.7142 });
    const owed = await glBalance("2001");
    mustSucceed(await postPurchaseInvoice(pi.id), "post");
    expect(Math.round((owed - (await glBalance("2001"))) * 100) / 100).toBe(Number(pi.net_payable));
  });
  it("a correction keeps the typed round-off apart from the items'", async () => {
    const pi = await save({ round_mode: "MANUAL", round_off: -0.12 }, [{ round_mode: "MANUAL", round_off: 0.5 }]);
    expect(pi).toMatchObject({ round_off: 0.38, net_payable: 31500.38, due_date: null });
    const again = await save({ entry_id: pi.id, entry_seen: pi.updated_at, round_mode: "NONE", due_date: today }, [{ id: pi.lines[0].id, discount_value: 0.671 }]);
    expect(again).toMatchObject({ id: pi.id, round_off: 0, due_date: today, total_discount: 201.3 });
  });
  it("refuses what cannot be right", async () => {
    const r = async (f: object, l: object) => (await createPurchaseInvoice({}, form({ ...head, ...f }, [{ ...item, ...l }]))).error;
    expect(await r({}, { discount_type: "AMOUNT", discount_value: 99999 })).toContain("more than the price");
    expect(await r({}, { discount_value: 10, discount_basis: "AFTER_TAX" })).toContain("before GST");
    expect(await r({}, { discount_value: 101 })).toContain("100%");
    expect(await r({ round_mode: "MANUAL", round_off: 40 }, {})).toContain("at most");
  });
});

describe("purchase analytics", () => {
  const load = async (x: object = {}) => {
    const r = await getPurchaseAnalytics({ from: today, to: today, by: "SUPPLIER", ...x });
    if ("error" in r) throw new Error(r.error);
    return r;
  };
  it("a posted bill is counted once under its supplier and its products; a draft is not", async () => {
    const before = await load({ supplier: head.supplier_id }), month = today.slice(0, 7);
    const pi = await save({}, [{}, { received_qty: 10 }]);
    expect((await load({ supplier: head.supplier_id })).drafts).toBe(before.drafts + 1);
    mustSucceed(await postPurchaseInvoice(pi.id), "post");
    const after = await load({ supplier: head.supplier_id });
    expect(after.totals[month].bills - (before.totals[month]?.bills ?? 0)).toBe(1);
    expect(after.totals[month].value - (before.totals[month]?.value ?? 0)).toBeCloseTo(33000, 2);
    expect(after.rows.map((r) => r.id)).toEqual([head.supplier_id]);
    const products = await load({ by: "PRODUCT", supplier: head.supplier_id });
    expect(products.rows.map((r) => r.id)).toContain(item.product_id);
    expect(sumCells(products.totals, "gross")).toBe(sumCells(after.totals, "gross"));
  });
  it("every role that can read purchases may open it; impossible periods are explained", async () => {
    await signInAs("viewer"); actAs("viewer");
    expect((await load()).rows.length).toBeGreaterThan(0);
    expect(await getPurchaseAnalytics({ from: "2027-02-01", to: "2027-01-01", by: "SUPPLIER" })).toEqual({ error: expect.stringContaining("before") });
    expect(await getPurchaseAnalytics({ from: "2020-01-01", to: "2027-01-01", by: "SUPPLIER" })).toEqual({ error: expect.stringContaining("24 months") });
  });
});
