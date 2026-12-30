// Receipt series, cheque diary, unidentified money and later allocation (migration 077) through the real actions.
import { beforeAll, describe, expect, it } from "vitest";
import { admin, tag, today, form, mustSucceed, seedStock, licenceCustomer, idByName, glBalance, tenantId } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { createPaymentReceipt, getPaymentReceipts, identifyReceipt, linkReceiptOrder, loadPartyOrders, postPaymentReceipt, type CreateReceiptInput } from "@/actions/accounting";
import { cancelEntry } from "@/actions/entries";
import { clearCheque, depositCheque, getChequeDiary, returnCheque } from "@/actions/cheques";
import { getReceiptAllocationInfo, saveReceiptAllocations } from "@/actions/receipt-allocations";
import { createSalesInvoice, postSalesInvoice } from "@/actions/sales-invoices";
import { addParty } from "@/actions/parties";

const ids = {} as Record<string, string>;
const chq = String(Date.now()).slice(-6);
const other = String((Number(chq) + 1) % 1000000).padStart(6, "0");
type Draft = { id: string; receipt_no: string; status: string };

async function make(over: Partial<CreateReceiptInput>, post = true): Promise<Draft> {
  const r = await createPaymentReceipt({ receipt_date: today, receipt_type: "RECEIPT", party_id: ids.customer, payment_mode: "UPI", amount: 100, ...over });
  mustSucceed(r, "createPaymentReceipt");
  const d = r.data as Draft;
  if (post) mustSucceed(await postPaymentReceipt(d.id), "postPaymentReceipt");
  return d;
}
const outstanding = async () => Number((await admin.from("sales_invoices").select("outstanding_amount").eq("id", ids.invoice).single()).data!.outstanding_amount);
const inDiary = async (receiptId: string) => (await getChequeDiary()).find((c) => c.receipt_id === receiptId)!;
const cheque = (no: string) => ({ payment_mode: "CHEQUE" as const, cheque_no: no, cheque_date: today, bank_name: "SBI", amount: 1000 });

beforeAll(async () => {
  for (const u of ["admin", "sales", "viewer"] as const) await signInAs(u);
  actAs("admin");
  mustSucceed(await addParty({}, form({ name: `Cheque Cust ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED" })), "addParty");
  ids.customer = await idByName("parties", `Cheque Cust ${tag}`);
  await licenceCustomer(ids.customer);
  const stock = await seedStock("CQ", 100, 10);
  const inv = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CREDIT", customer_id: ids.customer, from_location: stock.location, is_interstate: false },
    [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty: 10, unit_of_measure: "BAG", unit_price: 300, gst_rate: 5 }]));   // 3,150
  mustSucceed(inv, "createSalesInvoice");
  ids.invoice = inv.invoiceId!;
  mustSucceed(await postSalesInvoice(ids.invoice), "postSalesInvoice");
  ids.bank = (await admin.from("chart_of_accounts").select("id").eq("tenant_id", await tenantId()).eq("account_code", "1002").single()).data!.id;
});

describe("receipt numbers", () => {
  it("gives each kind its own series and keeps the paper MR number", async () => {
    const adv = await make({ receipt_purpose: "ADVANCE", mr_no: `m ${tag}` }, false);
    expect(adv.receipt_no).toMatch(/^AR-A\/\d\d-\d\d\/\d{5}$/);
    expect((await getPaymentReceipts({ q: `M${tag}` })).rows.find((r) => r.id === adv.id)).toMatchObject({ mr_no: `M${tag}`, receipt_purpose: "ADVANCE" });
    const again = await createPaymentReceipt({ receipt_date: today, receipt_type: "RECEIPT", party_id: null, receipt_purpose: "UNIDENTIFIED", payment_mode: "UPI", amount: 1, mr_no: `M${tag}` });
    expect(again.error ?? "").toMatch(/already used/);
    mustSucceed(await cancelEntry("payment_receipts", adv.id, "typed twice"), "cancel draft");
    expect(await cancelEntry("payment_receipts", adv.id, "typed twice")).toMatchObject({ success: false, error: expect.stringMatching(/already cancelled/i) });
    expect((await make({}, false)).receipt_no).toMatch(/^AR-C\//);
  });
});

describe("cheque diary", () => {
  it("asks for the cheque details", async () => {
    const r = await createPaymentReceipt({ receipt_date: today, receipt_type: "RECEIPT", party_id: ids.customer, payment_mode: "CHEQUE", amount: 5, cheque_no: "12" });
    expect(r.error ?? "").toMatch(/6-digit/);
  });
  it("keeps the money out of the bank until the cheque clears", async () => {
    const [bank, hand, due] = [await glBalance("1002"), await glBalance("1003"), await outstanding()];
    const rc = await make(cheque(chq));
    expect([await glBalance("1002") - bank, await glBalance("1003") - hand, due - await outstanding()].map(Math.round)).toEqual([0, 1000, 1000]);
    const c = await inDiary(rc.id);
    expect(c).toMatchObject({ status: "RECEIVED", cheque_no: chq, receipt_no: rc.receipt_no });
    expect((await clearCheque(c.id, today)).error ?? "").toMatch(/Only a deposited/);
    mustSucceed(await depositCheque(c.id, { account_id: ids.bank, date: today, ref: "S1" }), "deposit");
    mustSucceed(await clearCheque(c.id, today), "clear");
    expect([await glBalance("1002") - bank, await glBalance("1003") - hand].map(Math.round)).toEqual([1000, 0]);
    expect((await inDiary(rc.id)).status).toBe("CLEARED");
  });
  it("opens the invoice again when a cheque bounces", async () => {
    const [due, debtors] = [await outstanding(), await glBalance("1010")];
    const rc = await make(cheque(other));
    const c = await inDiary(rc.id);
    mustSucceed(await depositCheque(c.id, { account_id: ids.bank, date: today }), "deposit");
    mustSucceed(await returnCheque(c.id, { action: "REPRESENT", date: today, reason: "Funds insufficient" }), "represent");
    expect(await inDiary(rc.id)).toMatchObject({ status: "RECEIVED", times_returned: 1 });
    mustSucceed(await depositCheque(c.id, { account_id: ids.bank, date: today }), "deposit again");
    mustSucceed(await returnCheque(c.id, { action: "BOUNCE", date: today, reason: "Funds insufficient", charges: 59, charge_party: true }), "bounce");
    expect(await outstanding()).toBe(due);
    expect(Math.round(await glBalance("1010") - debtors)).toBe(59);
    const done = await inDiary(rc.id);
    expect(done.status).toBe("BOUNCED");
    expect(Number(done.released_allocations[0].amount)).toBe(1000);
    expect((await getReceiptAllocationInfo(rc.id)).error ?? "").toMatch(/did not bring/);
  });
  it("viewers read only; sales may deposit but not clear", async () => {
    const rc = await make(cheque(String((Number(chq) + 2) % 1000000).padStart(6, "0")));
    const c = await inDiary(rc.id);
    actAs("viewer");
    expect((await depositCheque(c.id, { account_id: ids.bank, date: today })).success).toBe(false);
    actAs("sales");
    mustSucceed(await depositCheque(c.id, { account_id: ids.bank, date: today }), "sales deposits");
    expect((await clearCheque(c.id, today)).success).toBe(false);
    actAs("admin");
    mustSucceed(await clearCheque(c.id, today), "clear");
  });
});

describe("advance and unidentified money", () => {
  it("an advance is set against an invoice later", async () => {
    const due = await outstanding();
    const adv = await make({ receipt_purpose: "ADVANCE", amount: 300 });
    expect(await outstanding()).toBe(due);
    expect((await getReceiptAllocationInfo(adv.id)).receipt).toMatchObject({ amount: 300, posted: true });
    expect((await saveReceiptAllocations(adv.id, [{ invoiceId: ids.invoice, amount: 100 }])).error).toBeUndefined();
    expect(await outstanding()).toBe(due - 100);
    expect((await getReceiptAllocationInfo(adv.id)).receipt!.amount).toBe(200);
    expect((await saveReceiptAllocations(adv.id, [{ invoiceId: ids.invoice, amount: 201 }])).error ?? "").toMatch(/more than/);
    expect(await loadPartyOrders(ids.customer)).toEqual([]);
    expect((await linkReceiptOrder(adv.id, "00000000-0000-0000-0000-000000000000")).error ?? "").toMatch(/order not found/i);
  });
  it("unidentified money waits until its payer is known", async () => {
    const [held, debtors] = [await glBalance("2025"), await glBalance("1010")];
    const rc = await make({ receipt_purpose: "UNIDENTIFIED", party_id: null, payment_mode: "NEFT", utr_no: `U${tag}`, amount: 250 });
    expect(rc.receipt_no).toMatch(/^AR-UN\//);
    expect(Math.abs(Math.round(await glBalance("2025") - held))).toBe(250);
    expect(Math.round(await glBalance("1010") - debtors)).toBe(0);
    expect((await getReceiptAllocationInfo(rc.id)).error ?? "").toMatch(/who paid/);
    expect((await identifyReceipt(rc.id, { party_id: ids.customer, date: today, note: "short" })).error ?? "").toMatch(/proof/);
    mustSucceed(await identifyReceipt(rc.id, { party_id: ids.customer, date: today, note: "UTR shown by the party" }), "identify");
    expect(Math.round(await glBalance("2025") - held)).toBe(0);
    expect(Math.abs(Math.round(await glBalance("1010") - debtors))).toBe(250);
    expect((await getReceiptAllocationInfo(rc.id)).receipt!.amount).toBe(250);
  });
});
