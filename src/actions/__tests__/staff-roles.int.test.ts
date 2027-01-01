// Staff grades (migration 089) through the real actions: what a CO-2 / DO-2 enters stays a draft, the seniors post it.
import { beforeAll, describe, expect, it } from "vitest";
import { admin, form, idByName, mustSucceed, seedStock, stockOf, tag, today } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { addParty } from "@/actions/parties";
import { addFarmer, revealFarmerKyc } from "@/actions/farmers";
import { addProduct } from "@/actions/products";
import { createPaymentReceipt, postPaymentReceipt } from "@/actions/accounting";
import { createSalesInvoice, postSalesInvoice } from "@/actions/sales-invoices";
import { confirmSalesOrder, createSalesOrder } from "@/actions/sales-orders";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";
import { saveSaleChallan } from "@/actions/sale-challans";
import { cancelEntry } from "@/actions/entries";
import { getDailyChecklist, getOpenDrafts } from "@/actions/daily-work";
import { changeUserRole, createInvitation, lockPeriod, revokeInvitation } from "@/actions/admin";
import { verhoeffCheckDigit } from "@/lib/kyc-crypto";
import { istToday } from "@/lib/daily-work";

const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
const DRAFTS = /drafts only/;
const eleven = `6${Date.now().toString().slice(-10)}`;
const aadhaar = eleven + verhoeffCheckDigit(eleven);
const invoice = (qty: number) => form({ invoice_date: today, sale_type: "CREDIT", customer_id: ids.cust, from_location: stock.location, is_interstate: false },
  [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty, unit_of_measure: "BAG", unit_price: 100, discount_percent: 0, gst_rate: 5 }]);
const latest = async (table: string, by: string) => (await admin.from(table).select("id, status").eq(by, ids.cust).order("created_at", { ascending: false }).limit(1).single()).data as { id: string; status: string };

beforeAll(async () => {
  for (const u of ["admin", "branch", "manager", "co1", "co2", "do1", "do2"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("STF", 100, 10);
});

describe("CO-2 makes drafts only", () => {
  it("adds a customer (waits for approval) and a farmer with KYC, but no product", async () => {
    actAs("co2");
    mustSucceed(await addParty({}, form({ name: `Staff Cust ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", address: "Station Road" })), "addParty");
    ids.cust = await idByName("parties", `Staff Cust ${tag}`);
    expect((await admin.from("parties").select("approval_status").eq("id", ids.cust).single()).data).toEqual({ approval_status: "PENDING" });
    mustSucceed(await addFarmer({}, form({ first_name: `Staff${tag}`, last_name: "Das", aadhaar_full: aadhaar, aadhaar_purpose: "DBT subsidy sale", consent_mode: "WRITTEN", consent_date: today, consent_doc_ref: `CF-${tag}` })), "addFarmer");
    ids.farmer = (await admin.from("farmers").select("id").eq("first_name", `Staff${tag}`).single()).data!.id;
    expect(JSON.stringify(await addProduct({}, form({ name: `Staff Prod ${tag}`, category: "PESTICIDE", hsn_code: "3808", unit_of_measure: "BTL", gst_rate: 18 })))).toMatch(DRAFTS);
    expect(await admin.from("products").select("id").eq("name", `Staff Prod ${tag}`)).toMatchObject({ data: [] });
    // the sales below are about the grade, not about licences
    const { licenceCustomer } = await import("@/test/int/helpers");
    await licenceCustomer(ids.cust);
    await admin.from("parties").update({ approval_status: "APPROVED" }).eq("id", ids.cust);
  });
  it("invoice, order, receipt and challan stay drafts", async () => {
    actAs("co2");
    mustSucceed(await createSalesInvoice({}, invoice(5)), "createSalesInvoice");
    ids.inv = (await latest("sales_invoices", "customer_id")).id;
    expect(JSON.stringify(await postSalesInvoice(ids.inv))).toMatch(DRAFTS);
    mustSucceed(await createSalesOrder({}, form({ order_date: today, customer_id: ids.cust, from_location: stock.location },
      [{ product_id: stock.product, ordered_qty: 2, unit_of_measure: "BAG", unit_price: 100, discount_percent: 0, gst_rate: 5 }])), "createSalesOrder");
    ids.so = (await latest("sales_orders", "customer_id")).id;
    expect(JSON.stringify(await confirmSalesOrder(ids.so))).toMatch(DRAFTS);
    mustSucceed(await createPaymentReceipt({ receipt_date: today, receipt_type: "RECEIPT", receipt_purpose: "ADVANCE", party_id: ids.cust, payment_mode: "CASH", amount: 50 } as Parameters<typeof createPaymentReceipt>[0]), "receipt");
    ids.rec = (await latest("payment_receipts", "party_id")).id;
    expect(JSON.stringify(await postPaymentReceipt(ids.rec))).toMatch(DRAFTS);
    const challan = { challan_date: istToday(), book_no: "", manual_no: `S${tag}`, party_id: ids.cust, from_location: stock.location, vehicle_number: "", lines: [{ product_id: stock.product, batch_id: stock.batch, qty: 3, unit_of_measure: "BAG", unit_rate: 100 }] } as Parameters<typeof saveSaleChallan>[0];
    expect(await saveSaleChallan(challan, true)).toMatchObject({ success: false });
    const saved = await saveSaleChallan(challan, false); mustSucceed(saved, "challan draft");
    ids.ch = saved.success ? saved.id : "";
    expect(await stockOf({ productId: stock.product })).toBe(100);
  });
  it("purchases belong to the data operators", async () => {
    const pi = () => form({ invoice_date: today, supplier_id: ids.sup, supplier_invoice_no: `SI-${tag}`, received_at_location: stock.location, is_interstate: false, reverse_charge: false },
      [{ product_id: stock.product, hsn_code: "3102", received_qty: 10, free_qty: 0, unit_of_measure: "BAG", unit_price: 10, discount_percent: 0, gst_rate: 5, batch_number: `ST-${tag}` }]);
    actAs("admin");
    mustSucceed(await addParty({}, form({ name: `Staff Sup ${tag}`, party_type: "SUPPLIER", is_supplier: true, gst_status: "UNREGISTERED" })), "supplier");
    ids.sup = await idByName("parties", `Staff Sup ${tag}`);
    await admin.from("parties").update({ approval_status: "APPROVED" }).eq("id", ids.sup);
    actAs("co2");
    expect(JSON.stringify(await createPurchaseInvoice({}, pi()))).toMatch(/does not make/);
    actAs("do2");
    mustSucceed(await createPurchaseInvoice({}, pi()), "createPurchaseInvoice");
    ids.pi = (await admin.from("purchase_invoices").select("id").eq("supplier_id", ids.sup).single()).data!.id;
    expect(JSON.stringify(await postPurchaseInvoice(ids.pi))).toMatch(DRAFTS);
    actAs("co1");
    expect(JSON.stringify(await postPurchaseInvoice(ids.pi))).toMatch(/permission/);
    actAs("do1");
    mustSucceed(await postPurchaseInvoice(ids.pi), "DO-1 posts");
  });
});

describe("the seniors", () => {
  it("see the drafts and post them", async () => {
    actAs("co1");
    const mine = (await getOpenDrafts()).filter((d) => d.junior && [ids.inv, ids.so, ids.rec, ids.ch].includes(d.id));
    expect(mine.map((d) => d.entry_type).sort()).toEqual(["payment_receipts", "sale_challans", "sales_invoices", "sales_orders"]);
    expect(mine.find((d) => d.id === ids.inv)).toMatchObject({ maker: "Demo CO-2", maker_role: "CO_2", amount: 525, party: `Staff Cust ${tag}` });
    expect((await getDailyChecklist()).find((r) => r.item === "STAFF_DRAFTS")!.pending).toBeGreaterThanOrEqual(4);
    mustSucceed(await postSalesInvoice(ids.inv), "post invoice");
    mustSucceed(await confirmSalesOrder(ids.so), "confirm order");
    mustSucceed(await postPaymentReceipt(ids.rec), "post receipt");
    expect(await stockOf({ productId: stock.product })).toBe(105);
    actAs("co2");
    expect(await cancelEntry("sales_invoices", ids.inv, "entered by mistake")).toMatchObject({ success: false });
  });
  it("CO-1 and the Manager read a full Aadhaar, CO-2 does not", async () => {
    actAs("co2");
    expect((await revealFarmerKyc(ids.farmer, "AADHAAR", "Checking subsidy claim")).success).toBe(false);
    for (const u of ["co1", "manager"] as const) {
      actAs(u);
      expect(await revealFarmerKyc(ids.farmer, "AADHAAR", "Checking subsidy claim")).toMatchObject({ success: true });
    }
  });
  it("users, months and the Super Admin role stay with the admins", async () => {
    const me = (await admin.from("user_profiles").select("id").eq("full_name", "Demo Manager").single()).data!.id;
    const boss = (await admin.from("user_profiles").select("id").eq("full_name", "Demo Admin").single()).data!.id;
    actAs("manager");
    expect(await changeUserRole(me, "SUPER_ADMIN")).toHaveProperty("error");
    expect(await createInvitation(`x${tag}@fertiledger.test`, "CO_2")).toHaveProperty("error");
    expect(await lockPeriod(2019, 4)).toHaveProperty("error");
    actAs("branch");
    expect(await changeUserRole(boss, "VIEWER")).toMatchObject({ error: expect.stringMatching(/Only a Super Admin/) });
    expect(await createInvitation(`x${tag}@fertiledger.test`, "SUPER_ADMIN")).toMatchObject({ error: expect.stringMatching(/Only a Super Admin/) });
    const inv = await createInvitation(`x${tag}@fertiledger.test`, "CO_2");
    expect(inv.error).toBeUndefined();
    await revokeInvitation(inv.data!.id);
  });
});
