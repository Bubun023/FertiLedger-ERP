/** Edit / cancel / delete by user rights, through the real actions (the rules themselves are tested in e2e_entry_rights.sql). */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { admin, form, idByName, mustSucceed, seedStock, stockOf, tag, today } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { cancelEntry, deleteEntry, getEntryForEdit, getEntryRights, getMyEntryRights, saveEntryRights } from "@/actions/entries";
import { NO_RIGHT, type EntryForEdit, type EntryType } from "@/lib/entries";
import { getOrgUsers } from "@/actions/admin";
import { addParty, approveParties } from "@/actions/parties";
import { createSalesInvoice, getSalesInvoices, postSalesInvoice } from "@/actions/sales-invoices";
import { createQuotation, createSalesOrder, getQuotations } from "@/actions/sales-orders";
import { createJournalVoucher, createPaymentReceipt, postJournalVoucher, postPaymentReceipt } from "@/actions/accounting";
import { licenceCustomer } from "@/test/int/helpers";

let stock: Awaited<ReturnType<typeof seedStock>>, customer = "", salesUser = "";
const load = async (t: EntryType, id: string): Promise<EntryForEdit> => {
  const r = await getEntryForEdit(t, id);
  if (!r.entry) throw new Error(r.error);
  return r.entry;
};
const correcting = (e: EntryForEdit, reason: string) => ({ entry_id: e.id, entry_seen: e.seen, entry_reason: reason });
const line = (qty: number) => ({ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty, unit_of_measure: "BAG", unit_price: 20, discount_percent: 0, gst_rate: 5 });
const invoice = (qty: number, extra: Record<string, string> = {}, id?: string) => createSalesInvoice({}, form({
  invoice_date: today, sale_type: "CREDIT", customer_id: customer, from_location: stock.location, is_interstate: false, payment_terms_days: 15, ...extra }, [{ ...line(qty), id }]));

beforeAll(async () => {
  await signInAs("sales"); await signInAs("viewer"); await signInAs("admin");
  stock = await seedStock("ER", 100, 10);
  mustSucceed(await addParty({}, form({ name: `Entry Buyer ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", state_code: "27" })), "addParty");
  customer = await idByName("parties", `Entry Buyer ${tag}`);
  await licenceCustomer(customer);
  mustSucceed(await approveParties([customer], "checked for the test"), "approve");
  salesUser = (await getOrgUsers()).find((u) => u.email === "sales@fertiledger.test")!.user_id;
}, 60000);
afterAll(async () => { await admin.from("entry_rights").delete().eq("user_id", salesUser); });

describe("rights given by the admin", () => {
  let id = "", number = "";
  it("a sales manager may not touch an invoice until the right is given", async () => {
    const r = await invoice(10); mustSucceed(r, "create"); id = r.invoiceId!;
    mustSucceed(await postSalesInvoice(id), "post");
    actAs("sales");
    expect((await getMyEntryRights()).sales_invoices).toEqual(NO_RIGHT);
    expect((await cancelEntry("sales_invoices", id, "not wanted"))).toMatchObject({ success: false, error: expect.stringMatching(/do not have the right/) });
    expect((await saveEntryRights(salesUser, "SALES_MANAGER", { sales_invoices: { edit: true, cancel: true, delete: true } })).success).toBe(false);
    actAs("admin");
    mustSucceed(await saveEntryRights(salesUser, "SALES_MANAGER", { sales_invoices: { edit: true, cancel: false, delete: false }, credit_notes: NO_RIGHT }), "give");
    expect((await getEntryRights())[salesUser]).toEqual({ sales_invoices: { edit: true, cancel: false, delete: false } });      // only what differs
  });

  it("then edits the posted invoice: same number, stock and dues follow", async () => {
    actAs("sales");
    const e = await load("sales_invoices", id); number = e.number;
    expect(e).toMatchObject({ status: "POSTED", blocker: null });
    expect((await invoice(4, correcting(e, ""), e.lines[0].id)).success).toBeFalsy();                                 // a reason is needed
    const r = await invoice(4, correcting(e, "Only four bags went"), e.lines[0].id);
    mustSucceed(r, "correct");
    expect(r).toMatchObject({ corrected: true, invoiceNumber: number });
    expect(await stockOf({ batchId: stock.batch })).toBe(96);
    expect((await getSalesInvoices({ q: number })).rows.find((i) => i.id === id)).toMatchObject({ status: "POSTED", net_receivable: 84, corrected_at: expect.any(String) });
    expect((await invoice(5, correcting(e, "Old screen"), e.lines[0].id)).error ?? "").toMatch(/changed|meanwhile|somebody/i);      // opened before the correction
    expect((await cancelEntry("sales_invoices", id, "not wanted")).success).toBe(false);                              // edit only
  });

  it("the admin cancels it: goods back, still in the list", async () => {
    actAs("admin");
    mustSucceed(await cancelEntry("sales_invoices", id, "Buyer refused"), "cancel");
    expect(await stockOf({ batchId: stock.batch })).toBe(100);
    expect((await getSalesInvoices({ q: number })).rows.find((i) => i.id === id)).toMatchObject({ status: "CANCELLED", cancel_reason: "Buyer refused", cancelled_by_name: expect.any(String) });
    expect((await deleteEntry("sales_invoices", id)).success).toBe(false);
  });
});

describe("the other forms correct their entries", () => {
  beforeAll(() => actAs("admin"));
  const qline = (qty: number, id?: string) => [{ id, product_id: stock.product, description: "Bags", ordered_qty: qty, unit_of_measure: "BAG", unit_price: 20, discount_percent: 0, gst_rate: 5 }];

  it("quotation: create, correct, delete", async () => {
    const f = { customer_id: customer, customer_name: "Entry Buyer", quotation_date: today };
    mustSucceed(await createQuotation({}, form(f, qline(5))), "create");
    const mine = async () => (await getQuotations()).rows.filter((q) => q.customer_id === customer);
    const q = (await mine())[0];
    const e = await load("sales_quotations", q.id);
    mustSucceed(await createQuotation({}, form({ ...f, ...correcting(e, "") }, qline(8, e.lines[0].id))), "correct");
    expect((await mine()).map((x) => [x.quotation_number, Number(x.total_amount)])).toEqual([[q.quotation_number, 168]]);
    mustSucceed(await deleteEntry("sales_quotations", q.id), "delete");
    expect(await mine()).toEqual([]);
  });

  it("sales order: a second item is added", async () => {
    const f = { customer_id: customer, customer_name: "Entry Buyer", order_date: today, from_location: stock.location, is_credit_sale: false, payment_terms_days: 0, advance_received: 0 };
    const r = await createSalesOrder({}, form(f, qline(5))); mustSucceed(r, "create");
    const { data: o } = await admin.from("sales_orders").select("id").eq("order_number", r.soNumber!).eq("customer_id", customer).single();
    const e = await load("sales_orders", o!.id);
    mustSucceed(await createSalesOrder({}, form({ ...f, ...correcting(e, "") }, [...qline(5, e.lines[0].id), ...qline(1)])), "correct");
    const after = await load("sales_orders", o!.id);
    expect(after.lines.map((l) => Number(l.ordered_qty))).toEqual([5, 1]);
    expect(after.lines[0].id).toBe(e.lines[0].id);
    mustSucceed(await cancelEntry("sales_orders", o!.id, "test over"), "cancel");
  });

  it("posted receipt: another amount, same number", async () => {
    const f = { receipt_date: today, receipt_type: "RECEIPT" as const, receipt_purpose: "ADVANCE" as const, party_id: customer, payment_mode: "CASH" as const, amount: 500 };
    const r = await createPaymentReceipt(f); mustSucceed(r, "create");
    const { id, receipt_no } = r.data as { id: string; receipt_no: string };
    mustSucceed(await postPaymentReceipt(id), "post");
    const e = await load("payment_receipts", id);
    const c = await createPaymentReceipt({ ...f, bank_account_id: e.header.bank_account_id, amount: 450 }, { id, seen: e.seen, reason: "450 was paid", creditReason: null });
    mustSucceed(c, "correct");
    expect(c.corrected?.number).toBe(receipt_no);
    expect((await load("payment_receipts", id)).header).toMatchObject({ amount: 450, status: "POSTED" });
    mustSucceed(await cancelEntry("payment_receipts", id, "test over"), "cancel");
  });

  it("posted voucher: another amount; the accounts follow", async () => {
    const { data: acc } = await admin.from("chart_of_accounts").select("id, account_code").in("account_code", ["1001", "4060"]).eq("tenant_id", (await admin.from("tenants").select("id").eq("slug", "demo").single()).data!.id);
    const of = (c: string) => acc!.find((a) => a.account_code === c)!.id as string;
    const jv = (amount: number, ids: string[] = []) => ({ voucher_no: `ER-${tag}`, voucher_date: today, voucher_type: "JOURNAL" as const, narration: "Bank charges", lines: [
      { id: ids[0], account_id: of("4060"), debit_amount: amount, credit_amount: 0 }, { id: ids[1], account_id: of("1001"), debit_amount: 0, credit_amount: amount }] });
    const r = await createJournalVoucher(jv(30)); mustSucceed(r, "create");
    const id = (r.data as { id: string }).id;
    mustSucceed(await postJournalVoucher(id), "post");
    const e = await load("journal_vouchers", id);
    mustSucceed(await createJournalVoucher(jv(25, e.lines.map((l) => l.id)), { id, seen: e.seen, reason: "It was 25", creditReason: null }), "correct");
    const now = await load("journal_vouchers", id);
    expect(now.header).toMatchObject({ voucher_no: `ER-${tag}`, status: "POSTED", total_debit: 25 });
    expect(now.lines.map((l) => Number(l.debit_amount) - Number(l.credit_amount))).toEqual([25, -25]);
    mustSucceed(await cancelEntry("journal_vouchers", id, "test over"), "cancel");
  });
});
