// Handwritten challans -> stock out -> one invoice for several -> returns -> correction (migration 088) through the real actions.
import { beforeAll, describe, expect, it } from "vitest";
import { admin, form, glBalance, idByName, licenceCustomer, mustSucceed, seedStock, stockOf, tag } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { addParty } from "@/actions/parties";
import { approveSaleChallan, cancelChallanReturn, getChallanControls, getOpenChallans, getSaleChallans, loadSaleChallan, postSaleChallan, returnChallanGoods, saveSaleChallan, setChallanInvoiceDays } from "@/actions/sale-challans";
import { createSalesInvoice, getInvoiceForPrint, postSalesInvoice } from "@/actions/sales-invoices";
import { confirmSalesOrder, createSalesOrder } from "@/actions/sales-orders";
import { cancelEntry, deleteEntry, getEntryForEdit } from "@/actions/entries";
import { getDailyPack } from "@/actions/daily-pack";
import { istToday } from "@/lib/daily-work";
import { invoiceItems, paperNo } from "@/lib/sale-challans";

const today = istToday();   // the server counts in Indian time
const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>, at1025 = 0;
const book = `B${tag}`;
const input = (no: string, qty: number, party = ids.dealer, so?: { so_id: string; so_line_id: string }) => ({ challan_date: today, book_no: book, manual_no: no, party_id: party, from_location: stock.location, vehicle_number: "wb25a1234",
  so_id: so?.so_id, lines: [{ product_id: stock.product, batch_id: stock.batch, qty, unit_of_measure: "BAG", unit_rate: 100, so_line_id: so?.so_line_id }] });
const open = async () => (await getOpenChallans()).filter((c) => c.book_no === book);
const save = async (...a: Parameters<typeof saveSaleChallan>) => { const r = await saveSaleChallan(...a); mustSucceed(r, "save challan"); return r.success ? r.id : ""; };
const delivered = async () => Math.round((await glBalance("1025") - at1025) * 100) / 100;

beforeAll(async () => {
  for (const u of ["admin", "sales", "stock", "viewer"] as const) await signInAs(u);
  actAs("admin");
  at1025 = await glBalance("1025");
  stock = await seedStock("SCH", 100, 10);
  for (const name of ["Dealer", "NoLoa"]) mustSucceed(await addParty({}, form({ name: `Ch ${name} ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", address: "Station Road" })), "addParty");
  ids.dealer = await idByName("parties", `Ch Dealer ${tag}`); ids.other = await idByName("parties", `Ch NoLoa ${tag}`);
  await licenceCustomer(ids.dealer);
  await admin.from("parties").update({ approval_status: "APPROVED" }).in("id", [ids.dealer, ids.other]);
});

describe("deliveries on challan", () => {
  it("goods leave the stock on the challan, a draft moves nothing", async () => {
    actAs("viewer");
    expect(await saveSaleChallan(input("1", 5), false)).toMatchObject({ success: false });
    actAs("sales");
    expect(await saveSaleChallan({ ...input("1", 5), manual_no: " " }, true)).toMatchObject({ success: false, error: expect.stringContaining("paper challan") });
    expect(await saveSaleChallan(input("1", 101), true)).toMatchObject({ success: false, error: expect.stringMatching(/stock/i) });
    ids.one = await save(input("1", 30), true);
    expect(await stockOf({ productId: stock.product })).toBe(70);
    expect(await delivered()).toBe(300);
    expect(await saveSaleChallan(input("1", 5), true)).toMatchObject({ success: false, error: expect.stringMatching(/already/i) });
    ids.two = await save(input("4", 20), false);
    expect(await stockOf({ productId: stock.product })).toBe(70);
    expect((await getSaleChallans()).drafts.map((c) => c.id)).toContain(ids.two);
    expect((await open()).map((c) => c.id)).toEqual([ids.one]);
    mustSucceed(await postSaleChallan(ids.two), "post draft");
    expect(await open()).toMatchObject([{ party_id: ids.dealer, pending_qty: 30, state: "PENDING", age_days: 0, overdue: false, vehicle_number: "WB25A1234", lines: [{ pending_qty: 30, unit_rate: 100, batch_id: stock.batch }] }, { pending_qty: 20 }]);
    expect((await getChallanControls()).gaps.filter((g) => g.book_no === book)).toMatchObject([{ missing_from: 2, missing_to: 3, missing: 2 }]);
  });
  it("a dealer without a licence needs an admin", async () => {
    actAs("sales");
    expect(await saveSaleChallan(input("2", 5, ids.other), true)).toMatchObject({ success: false, error: expect.stringMatching(/^Challan (on hold|blocked):/) });
    const id = await save(input("2", 5, ids.other), false);
    expect(await approveSaleChallan(id, "Licence is with us", "L-1")).toMatchObject({ success: false });
    expect(await postSaleChallan(id)).toMatchObject({ success: false });
    actAs("admin");
    mustSucceed(await approveSaleChallan(id, "Licence is with us", "L-1"), "approve");
    mustSucceed(await postSaleChallan(id), "post approved");
    mustSucceed(await cancelEntry("sale_challans", id, "Goods were not sent"), "cancel");
    expect(await stockOf({ productId: stock.product })).toBe(50);
  });
  it("goods that came back are not invoiced; the return can be cancelled", async () => {
    actAs("sales");
    const c = (await open()).find((x) => x.id === ids.two)!;
    const back = (qty: number) => returnChallanGoods({ challan_id: c.id, return_date: today, location_id: stock.location, reason: "Party needed fewer", lines: [{ line_id: c.lines[0].id, qty }] });
    expect(await back(21)).toMatchObject({ success: false });
    actAs("admin");
    mustSucceed(await back(8), "return"); mustSucceed(await back(2), "second return");
    const d = (await loadSaleChallan(c.id))!;
    expect(d.returns).toHaveLength(2);
    mustSucceed(await cancelChallanReturn(d.returns.find((r) => r.qty === 2)!.id, "Entered twice"), "cancel return");
    expect((await open()).find((x) => x.id === c.id)).toMatchObject({ state: "PENDING", pending_qty: 12, returned_qty: 8 });
    expect(await stockOf({ productId: stock.product })).toBe(58);
  });
  it("one invoice for both challans moves no stock and names them on the print", async () => {
    actAs("admin");
    const mine = await open();
    const { header, items } = invoiceItems(mine, []);
    const inv = async (lines: typeof items) => { const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CREDIT", customer_id: ids.dealer, from_location: header, is_interstate: false },
      lines.map((l) => ({ ...l, hsn_code: "3102", gst_rate: 5 })))); mustSucceed(r, "invoice"); return r.invoiceId!; };
    const wrong = await inv([{ ...items[0], qty: 31 }]);
    expect((await open()).map((c) => c.draft_invoices)).toEqual([expect.stringMatching(/^INV\//), null]);
    expect((await postSalesInvoice(wrong)).error ?? "").toMatch(/challan/i);
    mustSucceed(await deleteEntry("sales_invoices", wrong), "delete the draft");
    ids.inv = await inv(items);
    mustSucceed(await postSalesInvoice(ids.inv), "post invoice");
    expect(await stockOf({ productId: stock.product })).toBe(58);
    expect(await delivered()).toBe(0);
    expect(await open()).toEqual([]);
    expect((await getSaleChallans()).latest.find((c) => c.id === ids.one)).toMatchObject({ state: "INVOICED", billed_qty: 30 });
    expect((await getInvoiceForPrint(ids.inv))!.challans).toEqual(mine.map((c) => `${paperNo(c)} dated ${today.split("-").reverse().join("-")}`));
    expect(await cancelEntry("sale_challans", ids.one, "Try to cancel")).toMatchObject({ success: false, error: expect.stringMatching(/invoice/i) });
    mustSucceed(await cancelEntry("sales_invoices", ids.inv, "Wrong rate"), "cancel invoice");
    expect(await stockOf({ productId: stock.product })).toBe(58);
    expect((await open()).map((c) => c.pending_qty)).toEqual([30, 12]);
  });
  it("a posted challan is corrected under the same number", async () => {
    const e = (await getEntryForEdit("sale_challans", ids.one)).entry!;
    const i = input("1", 25);
    const r = await saveSaleChallan({ ...i, lines: [{ ...i.lines[0], id: e.lines[0].id }] }, true, { id: ids.one, seen: e.header.updated_at, reason: "Counted again: 25 bags", creditReason: null });
    mustSucceed(r, "correct");
    expect(r).toMatchObject({ number: e.number });
    expect(await stockOf({ productId: stock.product })).toBe(63);
    expect(await delivered()).toBe(370);
  });
  it("supplies a sales order", async () => {
    const o = await createSalesOrder({}, form({ customer_id: ids.dealer, order_date: today, from_location: stock.location, is_credit_sale: true, payment_terms_days: 15 },
      [{ product_id: stock.product, hsn_code: "3102", ordered_qty: 10, unit_of_measure: "BAG", unit_price: 25, gst_rate: 5 }]));
    mustSucceed(o, "order");
    const l = (await admin.from("sales_order_lines").select("id, so_id").eq("product_id", stock.product).single()).data!;
    mustSucceed(await confirmSalesOrder(l.so_id), "confirm");
    await save(input("5", 10, ids.dealer, { so_id: l.so_id, so_line_id: l.id }), true);
    expect((await admin.from("sales_order_lines").select("invoiced_qty, reserved_qty").eq("id", l.id).single()).data).toEqual({ invoiced_qty: 10, reserved_qty: 0 });
  });
  it("the daily pack lists the deliveries; only an admin changes the days", async () => {
    const p = await getDailyPack(today);
    expect(p.challans.filter((c) => c.paper.startsWith(book)).map((c) => [c.paper, c.value, c.invoices])).toEqual([[`${book}-1`, 2500, null], [`${book}-4`, 2000, null], [`${book}-5`, 1000, null]]);
    const { days } = await getChallanControls();
    actAs("sales");
    expect(await setChallanInvoiceDays(9)).toMatchObject({ success: false });
    actAs("admin");
    expect(await setChallanInvoiceDays(1.5)).toMatchObject({ success: false });
    mustSucceed(await setChallanInvoiceDays(9), "days");
    expect((await getChallanControls()).days).toBe(9);
    mustSucceed(await setChallanInvoiceDays(days), "days back");
  });
});
