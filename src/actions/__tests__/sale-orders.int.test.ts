/**
 * Step 2 (migration 072) through the REAL server actions: sales order -> confirm & reserve -> reserved stock blocks
 * other sales -> invoice against the order -> close; MFMS DD number; retail counter memo; print data.
 */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, today, form, mustSucceed, tenantId, idByName, seedStock, licenceCustomer, stockOf } from "@/test/int/helpers";
import { createSalesOrder, confirmSalesOrder, closeSalesOrder, releaseSalesOrderReservation, getSalesOrders } from "@/actions/sales-orders";
import {
  createSalesInvoice, postSalesInvoice, setInvoiceMfmsDd, getMfmsDdPending, getOrdersToInvoice, createCounterMemo, getInvoiceForPrint, getSalesInvoices,
} from "@/actions/sales-invoices";
import { getMfmsPending, getSalesExport, setInvoiceMfmsReceipt } from "@/actions/daily-work";
import { addParty } from "@/actions/parties";
import { addLocation } from "@/actions/locations";
import { addProduct } from "@/actions/products";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";

const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
const nextYear = new Date(Date.now() + 365 * 864e5).toISOString().slice(0, 10);

beforeAll(async () => {
  for (const u of ["admin", "viewer"] as const) await signInAs(u);
  actAs("admin");
  ids.tenant = await tenantId();
  stock = await seedStock("SO", 100, 10);                       // 100 bags of a fertilizer at a fresh location
  mustSucceed(await addParty({}, form({ name: `SO Customer ${tag}`, party_type: "CUSTOMER", is_customer: "true",
    gst_status: "UNREGISTERED", state_code: "27" })), "addParty");
  ids.customer = await idByName("parties", `SO Customer ${tag}`);
  await licenceCustomer(ids.customer);

  // a retail counter with a pesticide sold in cases of 20
  mustSucceed(await addLocation({}, form({ name: `Counter ${tag}`, code: `CT${tag}`.slice(0, 20), location_type: "OWN", ownership: "OWN",
    is_retail_counter: "on" })), "addLocation counter");
  ids.counter = await idByName("locations", `Counter ${tag}`);
  mustSucceed(await addProduct({}, form({ name: `Pest ${tag}`, product_code: `PS${tag}`.slice(0, 20), category: "PESTICIDE", hsn_code: "3808",
    unit_of_measure: "BTL", gst_rate: 18, tax_status: "TAXABLE", mrp: 250, selling_price: 200, purchase_price: 120,
    units_per_case: 20, batch_required: true })), "addProduct pesticide");
  ids.pest = await idByName("products", `Pest ${tag}`);
  const pi = await createPurchaseInvoice({}, form({ supplier_id: stock.supplier, supplier_type: "REGISTERED", invoice_date: today,
    supplier_invoice_no: `SP-${tag}`, received_at_location: ids.counter, is_interstate: false },
    [{ product_id: ids.pest, hsn_code: "3808", batch_number: `PB-${tag}`, expiry_date: nextYear, received_qty: 30, free_qty: 0,
       unit_of_measure: "BTL", unit_price: 120, gst_rate: 18 }]));
  mustSucceed(pi, "createPurchaseInvoice pesticide");
  mustSucceed(await postPurchaseInvoice(pi.invoiceId!), "postPurchaseInvoice pesticide");
});

describe("master data for step 2", () => {
  it("stores units per case and the retail-counter flag", async () => {
    expect((await admin.from("products").select("units_per_case").eq("id", ids.pest).single()).data!.units_per_case).toBe(20);
    expect((await admin.from("locations").select("is_retail_counter").eq("id", ids.counter).single()).data!.is_retail_counter).toBe(true);
  });
});

describe("sales order reservation", () => {
  it("creates a draft order and confirming it reserves the stock", async () => {
    const r = await createSalesOrder({}, form({ customer_id: ids.customer, order_date: today, from_location: stock.location, payment_terms_days: 0 },
      [{ product_id: stock.product, hsn_code: "3102", ordered_qty: 60, unit_of_measure: "BAG", unit_price: 20, gst_rate: 5 }]));
    mustSucceed(r, "createSalesOrder");
    ids.so = r.soId!;
    const c = await confirmSalesOrder(ids.so);
    if (!c.success) throw new Error(c.error);
    expect(c.result.fully_reserved).toBe(true);
    const line = (await admin.from("sales_order_lines").select("id, reserved_qty").eq("so_id", ids.so).single()).data!;
    ids.soLine = line.id;
    expect(Number(line.reserved_qty)).toBe(60);
    expect((await getOrdersToInvoice()).find((o) => o.id === ids.so)?.lines[0].pending_qty).toBe(60);
    const listed = (await getSalesOrders({ status: "CONFIRMED", show: "open" })).rows.find((o) => o.id === ids.so);
    expect(listed).toMatchObject({ is_open: true, pending: 60, reserved: 60 });
    expect(listed?.lines).toHaveLength(1);
  });

  it("a viewer cannot confirm or reserve", async () => {
    actAs("viewer");
    const r = await releaseSalesOrderReservation(ids.so);
    actAs("admin");
    expect(r.success).not.toBe(true);
  });

  it("reserved stock cannot go to another sale", async () => {
    const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CASH", customer_id: ids.customer, from_location: stock.location,
      is_interstate: false }, [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty: 50, unit_of_measure: "BAG", unit_price: 20, gst_rate: 5 }]));
    mustSucceed(r, "createSalesInvoice (direct)");
    expect(r.invoiceNumber).toMatch(/^INV\/\d{2}-\d{2}\/\d{5}$/);
    ids.direct = r.invoiceId!;
    const p = await postSalesInvoice(ids.direct);
    expect(p.success).not.toBe(true);
    expect(p.error).toMatch(/reserved for sales orders/);
    expect(await stockOf({ batchId: stock.batch })).toBe(100);
  });

  it("invoices part of the order against it", async () => {
    const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CASH", customer_id: ids.customer, from_location: stock.location,
      so_id: ids.so, is_interstate: false },
      [{ product_id: stock.product, so_line_id: ids.soLine, hsn_code: "3102", batch_id: stock.batch, qty: 40, unit_of_measure: "BAG", unit_price: 20, gst_rate: 5 }]));
    mustSucceed(r, "createSalesInvoice (from order)");
    ids.fromOrder = r.invoiceId!;
    mustSucceed(await postSalesInvoice(ids.fromOrder), "postSalesInvoice (from order)");
    const so = (await admin.from("sales_orders").select("status").eq("id", ids.so).single()).data!;
    expect(so.status).toBe("PARTIALLY_INVOICED");
    const line = (await admin.from("sales_order_lines").select("invoiced_qty, reserved_qty").eq("id", ids.soLine).single()).data!;
    expect([Number(line.invoiced_qty), Number(line.reserved_qty)]).toEqual([40, 20]);
  });

  it("closing the order frees its stock for the waiting invoice", async () => {
    mustSucceed(await closeSalesOrder(ids.so), "closeSalesOrder");
    expect(Number((await admin.from("sales_order_lines").select("reserved_qty").eq("id", ids.soLine).single()).data!.reserved_qty)).toBe(0);
    mustSucceed(await postSalesInvoice(ids.direct), "postSalesInvoice (direct, after close)");
    expect(await stockOf({ batchId: stock.batch })).toBe(10);
  });
});

describe("MFMS DD number", () => {
  it("lists posted fertilizer invoices without a DD number, and records one", async () => {
    const pending = await getMfmsDdPending();
    expect(pending.map((p) => p.id)).toEqual(expect.arrayContaining([ids.fromOrder, ids.direct]));
    expect((await setInvoiceMfmsDd(ids.fromOrder, "x")).error).toMatch(/4-30/);
    mustSucceed(await setInvoiceMfmsDd(ids.fromOrder, `dd-${tag}`), "setInvoiceMfmsDd");
    expect((await getMfmsDdPending()).map((p) => p.id)).not.toContain(ids.fromOrder);
    // the same number cannot go on a second invoice; changing it needs a reason
    expect((await setInvoiceMfmsDd(ids.direct, `DD-${tag}`)).error).toMatch(/already/);
    expect((await setInvoiceMfmsDd(ids.fromOrder, `DD2-${tag}`)).error).toMatch(/reason/);
    mustSucceed(await setInvoiceMfmsDd(ids.fromOrder, `DD2-${tag}`, "typing mistake"), "change DD");
    const inv = (await admin.from("sales_invoices").select("mfms_dd_number, mfms_dd_history").eq("id", ids.fromOrder).single()).data!;
    expect(inv.mfms_dd_number).toBe(`DD2-${tag}`);
    expect(inv.mfms_dd_history).toHaveLength(1);
  });

  it("then waits for the MFMS receipt, records it, and corrects it with a reason", async () => {
    const stage = async (id: string) => (await getMfmsPending()).find((p) => p.id === id)?.stage;
    expect(await stage(ids.direct)).toBe("DD");
    expect(await stage(ids.fromOrder)).toBe("RECEIPT");
    expect((await setInvoiceMfmsReceipt(ids.direct, `RC0-${tag}`, today)).success).toBe(false);          // no DD number yet
    mustSucceed(await setInvoiceMfmsReceipt(ids.fromOrder, `rc-${tag}`, today), "setInvoiceMfmsReceipt");
    expect(await stage(ids.fromOrder)).toBeUndefined();
    expect((await setInvoiceMfmsReceipt(ids.fromOrder, `RC2-${tag}`, today)).success).toBe(false);       // a change needs a reason
    mustSucceed(await setInvoiceMfmsReceipt(ids.fromOrder, `RC2-${tag}`, today, "typing mistake"), "change receipt");
    const listed = (await getSalesInvoices({ q: `RC2-${tag}` })).rows.find((i) => i.id === ids.fromOrder);
    expect(listed).toMatchObject({ mfms_receipt_ref: `RC2-${tag}`, mfms_receipt_date: today });
    const exported = (await getSalesExport(today, today)).filter((r) => r.mfms_receipt_ref === `RC2-${tag}`);
    expect(exported).toHaveLength(1);
    expect(Number(exported[0].taxable)).toBe(800);
  });
});

describe("retail counter memo", () => {
  it("refuses fertilizer on a counter memo", async () => {
    const r = await createCounterMemo({ location_id: ids.counter, lines: [{ product_id: stock.product, qty: 1, unit_price: 20 }] });
    expect(r.error).toMatch(/Farmer Sales/);
  });

  it("saves and posts a counter memo, batches picked automatically", async () => {
    const r = await createCounterMemo({ location_id: ids.counter, buyer_name: "Walk-in", buyer_phone: "9876543210",
      lines: [{ product_id: ids.pest, qty: 25, unit_price: 200 }] });
    mustSucceed(r, "createCounterMemo");
    expect(r.invoiceNumber).toMatch(/^CM\/\d{2}-\d{2}\/\d{5}$/);   // GST series of the financial year, <= 16 chars (073)
    const inv = (await admin.from("sales_invoices").select("status, is_counter_memo, net_receivable").eq("id", r.invoiceId!).single()).data!;
    expect(inv).toMatchObject({ status: "POSTED", is_counter_memo: true, net_receivable: 5900 });
    expect(await stockOf({ productId: ids.pest, locationId: ids.counter })).toBe(5);
    const short = await createCounterMemo({ location_id: ids.counter, lines: [{ product_id: ids.pest, qty: 6, unit_price: 200 }] });
    expect(short.error).toMatch(/not enough/);

    const print = await getInvoiceForPrint(r.invoiceId!);
    expect(print?.invoice.is_counter_memo).toBe(true);
    expect(print?.lines).toHaveLength(1);
    expect(print?.lines[0]).toMatchObject({ qty: 25, hsn_code: "3808", batch_number: `PB-${tag}` });
  });
});
