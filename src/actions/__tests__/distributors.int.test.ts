/** Migration 102 through the real actions: a distributor on the party form, the licence check, a sale, a return, a purchase, the report. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, form, idByName, mustSucceed, seedStock, tag, today } from "@/test/int/helpers";
import { getDistributorTrade, type DistributorTrade } from "@/actions/distributors";
import { addParty, getParties, updateParty } from "@/actions/parties";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";
import { createSalesInvoice, postSalesInvoice } from "@/actions/sales-invoices";
import { addDays } from "@/lib/ist";

const n5 = (k: number) => String((Date.now() + k) % 100000).padStart(5, "0");
const name = `Other District Dist ${tag}`, W = `F${n5(31)}`, FMS = String(3000000 + (Date.now() % 6000000));
const lic = { loa_fertw_number: W, loa_fertw_issue_date: "2024-04-01", loa_fertw_expiry_date: "2029-03-31", mfms_wholesale: FMS };
const party = (extra: Record<string, string> = {}) => form({ name, buyer_kind: "DISTRIBUTOR", is_customer: "true", is_supplier: "true", supplier_kind: "WHOLESALER", gst_status: "UNREGISTERED", district: "Hooghly", ...extra });
const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
const trade = async (from = today, to = today) => { const r = await getDistributorTrade({ from, to }); if ("error" in r) throw new Error(r.error); return r as DistributorTrade; };
const mine = (t: DistributorTrade) => t.rows.find((r) => r.party_id === ids.dist && r.product_id === stock.product);

beforeAll(async () => {
  for (const u of ["admin", "manager", "viewer"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("DIST", 100);
});

describe("other distributors (102)", () => {
  it("is saved as a wholesaler marked as distributor", async () => {
    mustSucceed(await addParty({}, party({ no_licence: "PENDING" })), "addParty");
    const p = (await getParties()).find((x) => x.name === name)!;
    ids.dist = p.id;
    expect(p).toMatchObject({ is_distributor: true, fert_authorization: "WHOLESALER", is_wholesaler_licensed: true, is_retailer_licensed: false });
  });
  it("gets no fertilizer without a checked wholesale licence", async () => {
    const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CREDIT", customer_id: ids.dist, from_location: stock.location, is_interstate: false },
      [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty: 40, unit_of_measure: "BAG", unit_price: 20, discount_percent: 0, gst_rate: 5 }]));
    mustSucceed(r, "createSalesInvoice");
    ids.inv = r.invoiceId!;
    expect((await postSalesInvoice(ids.inv)).error ?? "").toMatch(/licen/i);
    expect(mine(await trade())).toBeUndefined();
    mustSucceed(await updateParty(ids.dist, {}, party(lic)), "licence entered");
    expect((await postSalesInvoice(ids.inv)).error ?? "").toMatch(/licen|verif|hold/i);
    mustSucceed(await updateParty(ids.dist, {}, party({ ...lic, loa_fertw_verified: "true" })), "licence checked");
    mustSucceed(await postSalesInvoice(ids.inv), "postSalesInvoice");
  });
  it("the report shows the real quantities, both ways", async () => {
    const pi = await createPurchaseInvoice({}, form({ supplier_id: ids.dist, supplier_type: "UNREGISTERED", invoice_date: today, supplier_invoice_no: `D-${tag}`, received_at_location: stock.location, is_interstate: false },
      [{ product_id: stock.product, hsn_code: "3102", batch_number: `D-${tag}`, received_qty: 30, free_qty: 2, unit_of_measure: "BAG", unit_price: 10, gst_rate: 5 }]));
    mustSucceed(pi, "createPurchaseInvoice");
    mustSucceed(await postPurchaseInvoice(pi.invoiceId!), "postPurchaseInvoice");
    actAs("manager");
    const t = await trade();
    expect(mine(t)).toMatchObject({ sold: 40, sold_value: 800, bought: 32, bought_value: 300, waiting: 0 });
    expect(t.parties.find((p) => p.id === ids.dist)).toMatchObject({ is_distributor: true, licence: W, valid_to: "2029-03-31", verified: true, district: "Hooghly" });
    expect(mine(await trade("2020-01-01", addDays(today, -1)))).toBeUndefined();
    expect(t.parties.some((p) => p.name.startsWith("Kisan Fertilisers"))).toBe(false);
  });
  it("counts as a distributor among the kinds of buyers, and the mark needs a wholesaler", async () => {
    actAs("admin");
    const { error } = await admin.from("parties").update({ fert_authorization: "RETAILER" }).eq("id", ids.dist);
    expect(error?.message).toMatch(/distributor_is_wholesaler/);
    // turned into an ordinary shop again: the mark goes
    mustSucceed(await updateParty(ids.dist, {}, party({ ...lic, buyer_kind: "SHOP", is_wholesaler_licensed: "true" })), "back to a shop");
    expect((await getParties()).find((x) => x.id === ids.dist)).toMatchObject({ is_distributor: false, fert_authorization: "WHOLESALER" });
  });
  it("refuses wrong dates", async () => {
    expect(await getDistributorTrade({ from: "2027-01-02", to: "2027-01-01" })).toMatchObject({ error: expect.stringMatching(/before the start/) });
    expect(await idByName("parties", name)).toBe(ids.dist);
  });
});
