// Credit limit at posting (migrations 078, 087) through the real actions.
import { beforeAll, describe, expect, it } from "vitest";
import { istToday } from "@/lib/daily-work";
import { admin, tag, form, mustSucceed, seedStock, licenceCustomer, idByName } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { approveCreditOverride, getCreditExcess, getCreditExcessSales, getCreditHolds, getCreditPositions, loadCreditPosition } from "@/actions/credit";
import { createSalesInvoice, postSalesInvoice } from "@/actions/sales-invoices";
import { addParty, getParties } from "@/actions/parties";
import { getDailyPack } from "@/actions/daily-pack";
import { isCreditBlock } from "@/lib/credit";

const today = istToday();   // the report counts days in Indian time
const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
async function draft(qty: number, sale_type = "CREDIT", customer_id = ids.customer) {
  const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type, customer_id, from_location: stock.location, is_interstate: false },
    [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty, unit_of_measure: "BAG", unit_price: 300, gst_rate: 5 }]));   // 315 a bag
  mustSucceed(r, "createSalesInvoice");
  return r.invoiceId!;
}

beforeAll(async () => {
  for (const u of ["admin", "sales", "viewer"] as const) await signInAs(u);
  actAs("admin");
  mustSucceed(await addParty({}, form({ name: `Credit Cust ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", credit_limit: 4000 })), "addParty");
  ids.customer = await idByName("parties", `Credit Cust ${tag}`);
  await admin.from("parties").update({ approval_status: "APPROVED" }).eq("id", ids.customer);
  await licenceCustomer(ids.customer);
  stock = await seedStock("CR", 200, 10);
});

describe("credit limit", () => {
  it("posts beyond the limit with a warning, and records who did it", async () => {
    const first = await postSalesInvoice(await draft(10));
    mustSucceed(first, "3,150 of 4,000");
    expect(first.creditOver).toBeUndefined();
    expect(await loadCreditPosition(ids.customer)).toMatchObject({ used: 3150, available: 850, status: "WITHIN" });
    ids.over = await draft(5);
    actAs("sales");
    const r = await postSalesInvoice(ids.over);
    mustSucceed(r, "sales posts 725 over");
    expect(r.creditOver).toEqual({ dues_after: 4725, credit_limit: 4000, cash_only: false });
    expect((await getCreditExcess()).find((e) => e.party_id === ids.customer)).toMatchObject({ used: 4725, over_by: 725, over_since: today, days_over: 0, sales_over: 1, sales_extra: 725 });
    const s = (await getCreditExcessSales(today, today)).find((e) => e.invoice_id === ids.over)!;
    expect(s).toMatchObject({ dues_before: 3150, amount: 1575, extra_credit: 725, approval_reason: null });
    expect(s.posted_by_name).toMatch(/Sales/);
    actAs("admin");
    expect((await getCreditPositions()).find((p) => p.party_id === ids.customer)).toMatchObject({ available: -725, status: "OVER" });
    expect((await getCreditHolds()).some((h) => h.party_id === ids.customer)).toBe(false);
  });
  it("shows both in the day-end pack", async () => {
    const p = await getDailyPack(today);
    expect(p.excess.find((e) => e.party_id === ids.customer)).toMatchObject({ over_by: 725 });
    expect(p.excessSales.some((e) => e.invoice_id === ids.over)).toBe(true);
  }, 60_000);
  it("a cash-only customer stays blocked until an admin approves, with a reason", async () => {
    mustSucceed(await addParty({}, form({ name: `Cash Buyer ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", credit_cash_only: true })), "addParty");
    const cash = await idByName("parties", `Cash Buyer ${tag}`);
    await admin.from("parties").update({ approval_status: "APPROVED" }).eq("id", cash);
    await licenceCustomer(cash);
    const id = await draft(1, "CREDIT", cash);
    expect(isCreditBlock((await postSalesInvoice(id)).error)).toBe(true);
    expect((await getCreditHolds()).find((h) => h.invoice_id === id)).toMatchObject({ over_by: 315 });
    actAs("sales");
    expect((await approveCreditOverride(id, "Dealer will pay on Friday")).error ?? "").toMatch(/Only a Super Admin/);
    actAs("admin");
    expect((await approveCreditOverride(id, "ok")).error ?? "").toMatch(/reason/);
    mustSucceed(await approveCreditOverride(id, "Dealer will pay on Friday"), "approve");
    actAs("sales");
    mustSucceed(await postSalesInvoice(id), "sales posts the approved invoice");
    actAs("admin");
    expect((await getCreditExcessSales(today, today)).find((e) => e.invoice_id === id)).toMatchObject({ cash_only: true, extra_credit: 315, approval_reason: "Dealer will pay on Friday" });
  });
  it("does not check a cash sale", async () => {
    mustSucceed(await postSalesInvoice(await draft(5, "CASH")), "cash sale");
  });
  it("cash-only is saved from the party form", async () => {
    mustSucceed(await addParty({}, form({ name: `Cash Cust ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", credit_cash_only: true })), "addParty");
    const p = (await getParties()).find((x) => x.name === `Cash Cust ${tag}`)!;
    expect(p.credit_cash_only).toBe(true);
    expect(await loadCreditPosition(p.id)).toMatchObject({ available: 0, cash_only: true });
  });
});
