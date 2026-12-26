// Order short of stock -> company allocation -> approval -> set aside -> lifting -> company papers (migration 081) through the real actions.
import { beforeAll, describe, expect, it } from "vitest";
import { admin, tag, today, form, mustSucceed, seedStock, stockOf, idByName } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { closeCompanyAllocation, decideCompanyAllocation, getCompanyAllocations, getShortOrders, recordCompanyLifting, saveCompanyAllocation, setAllocationOrder, setLiftingMfmsRef } from "@/actions/company-allocations";
import { confirmSalesOrder, createSalesOrder } from "@/actions/sales-orders";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";
import { getMatchCandidates, settleMemo } from "@/actions/memo";

const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
const get = async () => (await getCompanyAllocations(ids.alloc))[0];
const short = async () => (await getShortOrders()).find((o) => o.product_id === stock.product);
const lifting = (qty: number, ref: string) => ({ allocation_id: ids.alloc, lift_date: today, location_id: stock.location, dispatch_ref: ref, vehicle_number: "wb25a1234",
  lines: [{ line_id: ids.line, qty, rate: 11 }] });

beforeAll(async () => {
  for (const u of ["admin", "stock", "sales", "viewer"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("ALC", 30, 10);
  const customer = await idByName("parties", "Green Valley Retail");
  const r = await createSalesOrder({}, form({ customer_id: customer, order_date: today, from_location: stock.location, is_credit_sale: true, payment_terms_days: 15 },
    [{ product_id: stock.product, hsn_code: "3102", ordered_qty: 100, unit_of_measure: "BAG", unit_price: 25, gst_rate: 5 }]));
  mustSucceed(r, "createSalesOrder");
  ids.so = (await admin.from("sales_order_lines").select("id, so_id").eq("product_id", stock.product).single()).data!.so_id;
  mustSucceed(await confirmSalesOrder(ids.so), "confirm");
});

describe("company allocations", () => {
  it("an order without enough stock is listed", async () => {
    expect(await short()).toMatchObject({ pending_qty: 100, reserved_qty: 30, allocated_qty: 0, short_qty: 70, in_stock: 0 });
  });
  it("the stock manager enters one, the admin approves the version on the screen", async () => {
    const input = { supplier_id: stock.supplier, company_ref: `RO-${tag}`, allocation_date: today, source_type: "RAIL_RACK" as const, source_name: "Bongaon", lines: [{ product_id: stock.product, qty: 80, rate: 11 }] };
    actAs("sales");
    expect(await saveCompanyAllocation(input)).toMatchObject({ success: false, error: expect.stringContaining("Only an admin") });
    actAs("stock");
    const r = await saveCompanyAllocation(input);
    mustSucceed(r, "save");
    if (!r.success) return;
    expect(r).toMatchObject({ status: "PENDING", number: expect.stringMatching(/^ALC\/\d\d-\d\d\/\d{5}$/) });
    ids.alloc = r.id;
    mustSucceed(await saveCompanyAllocation({ ...input, id: r.id, lines: [{ product_id: stock.product, qty: 90, rate: 11 }] }), "correct");
    expect(await saveCompanyAllocation(input)).toMatchObject({ success: false, error: expect.stringContaining("already entered") });
    expect(await decideCompanyAllocation(r.id, true, 2)).toMatchObject({ success: false });
    actAs("admin");
    expect(await decideCompanyAllocation(r.id, true, 1)).toMatchObject({ success: false, error: expect.stringContaining("was changed") });
    mustSucceed(await decideCompanyAllocation(r.id, true, 2), "approve");
    ids.line = (await get()).lines[0].id;
  });
  it("sales sets it aside; the lifting comes into stock and is reserved for the order", async () => {
    actAs("sales");
    const o = (await short())!;
    expect(await setAllocationOrder(ids.line, o.so_line_id, 71)).toMatchObject({ success: false, error: expect.stringContaining("short of only 70") });
    mustSucceed(await setAllocationOrder(ids.line, o.so_line_id, 70), "set aside");
    expect(await short()).toBeUndefined();
    expect(await recordCompanyLifting(lifting(80, `CH1-${tag}`))).toMatchObject({ success: false });
    actAs("stock");
    expect(await recordCompanyLifting(lifting(91, `CH1-${tag}`))).toMatchObject({ success: false, error: expect.stringContaining("only 90 BAG left") });
    const r = await recordCompanyLifting(lifting(80, `CH1-${tag}`));
    mustSucceed(r, "lift");
    expect(r).toMatchObject({ memoNo: expect.stringMatching(/^MEMO-/), orders: [{ qty: 70, reserved: 70 }] });
    expect(await stockOf({ productId: stock.product })).toBe(110);
    expect((await admin.from("sales_order_lines").select("reserved_qty").eq("so_id", ids.so).single()).data).toEqual({ reserved_qty: 100 });
    expect(await get()).toMatchObject({ status: "APPROVED", lines: [{ lifted_qty: 80, orders: [{ qty: 70, lifted_qty: 70 }] }], liftings: [{ vehicle_number: "WB25A1234", invoice_pending: true, mfms_pending: true, invoices: null }] });
  });
  it("the company's MFMS reference and invoice complete it", async () => {
    const f = (await get()).liftings[0];
    mustSucceed(await setLiftingMfmsRef(f.id, "MF-1"), "mfms");
    expect(await setLiftingMfmsRef(f.id, "MF-2")).toMatchObject({ success: false, error: expect.stringContaining("why") });
    actAs("admin");
    const pi = await createPurchaseInvoice({}, form({ supplier_id: stock.supplier, supplier_type: "REGISTERED", invoice_date: today, supplier_invoice_no: `FC-${tag}`, received_at_location: stock.location, is_interstate: false },
      [{ product_id: stock.product, hsn_code: "3102", batch_number: `FC-${tag}`, received_qty: 80, free_qty: 0, unit_of_measure: "BAG", unit_price: 11, gst_rate: 5 }]));
    mustSucceed(pi, "invoice"); mustSucceed(await postPurchaseInvoice(pi.invoiceId!), "post invoice");
    const inv = (await getMatchCandidates(stock.supplier)).find((i) => i.id === pi.invoiceId)!;
    const memoLine = (await admin.from("memo_purchase_lines").select("id").eq("memo_id", f.memo_id).single()).data!.id;
    mustSucceed(await settleMemo({ memoId: f.memo_id, invoiceId: inv.id, lines: [{ memoLineId: memoLine, invoiceLineId: inv.lines[0].id, units: 80 }] }), "match");
    expect((await get()).liftings[0]).toMatchObject({ mfms_ref: "MF-1", mfms_pending: false, invoice_pending: false, invoices: `FC-${tag}`, items: [{ qty: 80, billed: 80, pending: 0 }] });
    expect(await stockOf({ productId: stock.product })).toBe(110);
  });
  it("the rest is closed; a viewer only reads", async () => {
    actAs("viewer");
    expect(await closeCompanyAllocation(ids.alloc, "not needed")).toMatchObject({ success: false });
    expect((await get()).status).toBe("APPROVED");
    actAs("stock");
    mustSucceed(await closeCompanyAllocation(ids.alloc, "company stopped it"), "close");
    expect((await get()).status).toBe("CLOSED");
  });
});
