/** Debit notes to suppliers through the real actions (migration 069): goods back, value only, guards, books. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, form, idByName, today, mustSucceed, seedStock, stockOf } from "@/test/int/helpers";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";
import { netRate } from "@/lib/debit-notes";
import {
  createPurchaseReturn, postPurchaseReturn, getPurchaseReturns, getDebitNoteInvoices, getPurchaseReturnableLines,
} from "@/actions/purchase-returns";
import { cancelEntry } from "@/actions/entries";

let stock: Awaited<ReturnType<typeof seedStock>>;
let invoiceId: string;
let lineId: string;

const outstanding = async () => Number((await admin.from("purchase_invoices").select("outstanding_amount").eq("id", invoiceId).single()).data!.outstanding_amount);

beforeAll(async () => {
  for (const u of ["admin", "sales", "viewer"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("DN", 100, 10);          // 100 bags x 10 = 1000 + 5% = 1050
  const inv = (await admin.from("purchase_invoices").select("id").eq("supplier_invoice_no", `S-${stock.key}`).single()).data!;
  invoiceId = inv.id;
  const lines = await getPurchaseReturnableLines(invoiceId);
  lineId = lines[0].invoice_line_id;
});

describe("debit notes", () => {
  it("lists the posted invoice and its returnable line", async () => {
    expect((await getDebitNoteInvoices()).some((i) => i.id === invoiceId)).toBe(true);
    const [l] = await getPurchaseReturnableLines(invoiceId);
    expect(l.bought_qty).toBe(100);
    expect(l.returned_qty).toBe(0);
    expect(l.batch_id).toBe(stock.batch);
  });

  it("returns goods: stock out, supplier debited, invoice outstanding down", async () => {
    const before = await outstanding();
    const r = await createPurchaseReturn({
      original_invoice_id: invoiceId, return_date: today, goods_returned: true, return_from_location: stock.location,
      return_type: "DAMAGED", return_reason: "Torn bags", debit_note_number: "SUP-CN-1",
      lines: [{ invoice_line_id: lineId, qty: 10, unit_price: 10 }],
    });
    mustSucceed(r, "createPurchaseReturn");
    const row = (await getPurchaseReturns()).find((x) => x.id === r.id)!;
    expect(row.status).toBe("DRAFT");
    expect(row.total_amount).toBe(105);

    actAs("sales");
    expect((await postPurchaseReturn(r.id!)).success).toBe(false);   // sales manager has no purchases.post
    actAs("admin");
    mustSucceed(await postPurchaseReturn(r.id!), "postPurchaseReturn");

    expect(await stockOf({ batchId: stock.batch, locationId: stock.location })).toBe(90);
    expect(await outstanding()).toBe(Math.round((before - 105) * 100) / 100);
    expect((await getPurchaseReturnableLines(invoiceId))[0].returned_qty).toBe(10);
    const reg = await admin.from("vw_gst_purchase_register").select("itc_cgst, doc_type").eq("id", r.id!).single();
    expect(reg.data).toMatchObject({ doc_type: "DEBIT_NOTE", itc_cgst: -2.5 });
  });

  it("value-only debit note moves no stock", async () => {
    const r = await createPurchaseReturn({
      original_invoice_id: invoiceId, return_date: today, goods_returned: false,
      return_type: "RATE_DIFFERENCE", return_reason: "Billed Rs 1 above the agreed rate",
      lines: [{ invoice_line_id: lineId, qty: 100, unit_price: 1 }],
    });
    mustSucceed(r, "createPurchaseReturn");
    mustSucceed(await postPurchaseReturn(r.id!), "postPurchaseReturn");
    expect(await stockOf({ batchId: stock.batch, locationId: stock.location })).toBe(90);
  });

  it("refuses returning more than can go back, and cancels a draft", async () => {
    const tooMany = await createPurchaseReturn({
      original_invoice_id: invoiceId, return_date: today, goods_returned: true, return_from_location: stock.location,
      return_type: "EXCESS", return_reason: "Too many", lines: [{ invoice_line_id: lineId, qty: 91, unit_price: 1 }],
    });
    expect(tooMany.success).toBe(false);
    expect(tooMany.error).toMatch(/only 90 can still be returned/);

    const d = await createPurchaseReturn({
      original_invoice_id: invoiceId, return_date: today, goods_returned: true, return_from_location: stock.location,
      return_type: "QUALITY", return_reason: "Will cancel", lines: [{ invoice_line_id: lineId, qty: 1, unit_price: 10 }],
    });
    mustSucceed(d, "createPurchaseReturn");
    mustSucceed(await cancelEntry("purchase_returns", d.id!, "not needed"), "cancelEntry");
    expect((await cancelEntry("purchase_returns", d.id!, "not needed")).success).toBe(false);
    expect((await postPurchaseReturn(d.id!)).success).toBe(false);
  });

  it("a viewer cannot create one", async () => {
    actAs("viewer");
    const r = await createPurchaseReturn({
      original_invoice_id: invoiceId, return_date: today, goods_returned: false,
      return_type: "OTHER", return_reason: "Viewer try", lines: [{ invoice_line_id: lineId, qty: 1, unit_price: 1 }],
    });
    expect(r.success).toBe(false);
    actAs("admin");
  });
});

it.each([["discount and rounded down", {}], ["reverse charge", { is_reverse_charge: true }]])("the whole of a large bill can go back: %s", async (_n, extra) => {
  actAs("admin");
  const pi = await createPurchaseInvoice({}, form({ supplier_id: await idByName("parties", "Kisan Fertilisers Ltd"), invoice_date: today, received_at_location: stock.location,
    round_mode: "MANUAL", round_off: -0.98, ...extra }, [{ product_id: stock.product, hsn_code: "3102", received_qty: 580, free_qty: 7, unit_of_measure: "BAG", unit_price: 2047.619,
    gst_rate: 5, discount_type: "AMOUNT", discount_value: 29000 }]));
  mustSucceed(pi, "createPurchaseInvoice"); mustSucceed(await postPurchaseInvoice(pi.invoiceId!), "post");
  const [l] = await getPurchaseReturnableLines(pi.invoiceId!);
  const r = await createPurchaseReturn({ original_invoice_id: pi.invoiceId!, return_date: today, goods_returned: true, return_from_location: stock.location,
    return_type: "QUALITY", return_reason: "Whole lot", lines: [{ invoice_line_id: l.invoice_line_id, qty: 587, unit_price: netRate(l) }] });
  mustSucceed(r, "createPurchaseReturn"); mustSucceed(await postPurchaseReturn(r.id!), "postPurchaseReturn");
  const { data } = await admin.from("purchase_returns").select("taxable_amount, cgst_amount, sgst_amount").eq("id", r.id!).single();
  expect(data).toEqual({ taxable_amount: 1158619.02, cgst_amount: 28965.48, sgst_amount: 28965.48 });
  expect(Number((await admin.from("purchase_invoices").select("outstanding_amount").eq("id", pi.invoiceId!).single()).data!.outstanding_amount)).toBe(0);
});
