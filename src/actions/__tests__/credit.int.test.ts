// Credit limit at posting (migration 078) through the real actions.
import { beforeAll, describe, expect, it } from "vitest";
import { admin, tag, today, form, mustSucceed, seedStock, licenceCustomer, idByName } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { approveCreditOverride, getCreditHolds, getCreditPositions, loadCreditPosition } from "@/actions/credit";
import { createSalesInvoice, postSalesInvoice } from "@/actions/sales-invoices";
import { addParty, getParties } from "@/actions/parties";
import { isCreditBlock } from "@/lib/credit";

const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
async function draft(qty: number, sale_type = "CREDIT") {
  const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type, customer_id: ids.customer, from_location: stock.location, is_interstate: false },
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
  it("posts inside the limit and blocks beyond it, for everyone", async () => {
    mustSucceed(await postSalesInvoice(await draft(10)), "3,150 of 4,000");
    expect(await loadCreditPosition(ids.customer)).toMatchObject({ used: 3150, available: 850, status: "WITHIN" });
    ids.over = await draft(5);
    actAs("sales");
    const r = await postSalesInvoice(ids.over);
    expect(isCreditBlock(r.error)).toBe(true);
    expect(r.error).toContain("725.00 over");
    actAs("admin");
    expect(isCreditBlock((await postSalesInvoice(ids.over)).error)).toBe(true);
    expect((await getCreditHolds()).find((h) => h.invoice_id === ids.over)).toMatchObject({ over_by: 725, dues_after: 4725 });
  });
  it("only an admin approves, with a reason; then sales can post it", async () => {
    actAs("sales");
    expect((await approveCreditOverride(ids.over, "Dealer will pay on Friday")).error ?? "").toMatch(/Only a Super Admin/);
    actAs("admin");
    expect((await approveCreditOverride(ids.over, "ok")).error ?? "").toMatch(/reason/);
    mustSucceed(await approveCreditOverride(ids.over, "Dealer will pay on Friday"), "approve");
    expect((await getCreditHolds()).some((h) => h.invoice_id === ids.over)).toBe(false);
    actAs("sales");
    mustSucceed(await postSalesInvoice(ids.over), "sales posts the approved invoice");
    actAs("admin");
    expect((await getCreditPositions()).find((p) => p.party_id === ids.customer)).toMatchObject({ used: 4725, available: -725, status: "OVER" });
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
