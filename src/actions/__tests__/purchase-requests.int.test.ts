// Purchase request -> owner's approval -> purchase order (migration 080) through the real actions.
import { beforeAll, describe, expect, it } from "vitest";
import { admin, tag, today, form, mustSucceed, seedStock, idByName } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { closePurchaseRequest, decidePurchaseRequest, getPurchaseRequests, savePurchaseRequest, sendPOWithoutRequest } from "@/actions/purchase-requests";
import { createPurchaseOrder, getPurchaseOrders, updatePOStatus } from "@/actions/purchase-orders";
import { cancelEntry } from "@/actions/entries";

const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
const get = async () => (await getPurchaseRequests(ids.req))[0];
async function order(qty: number, request_line_id: string | null) {
  const r = await createPurchaseOrder({}, form({ supplier_id: ids.supplier, po_date: today, payment_terms_days: 30 },
    [{ product_id: stock.product, ordered_qty: qty, unit_of_measure: "BAG", unit_price: 11, gst_rate: 5, request_line_id }]));
  mustSucceed(r, "createPurchaseOrder");
  return r.poId!;
}

beforeAll(async () => {
  for (const u of ["admin", "stock", "sales", "viewer"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("PRQ", 30, 10);
  ids.supplier = await idByName("parties", "Kisan Fertilisers Ltd");
});

describe("purchase requests", () => {
  it("the stock manager raises one, sales cannot", async () => {
    const input = { reason: `Season ${tag}`, supplier_id: ids.supplier, lines: [{ product_id: stock.product, qty: 100, est_rate: 11 }] };
    actAs("sales");
    expect(await savePurchaseRequest(input)).toMatchObject({ success: false, error: expect.stringContaining("Only an admin") });
    actAs("stock");
    const r = await savePurchaseRequest(input);
    mustSucceed(r, "save");
    ids.req = (r as { id: string }).id;
    expect(await get()).toMatchObject({ status: "PENDING", lines: [{ qty: 100, stock: 30, last_rate: 10, uom: "BAG", remaining_qty: 0 }] });
    expect(await decidePurchaseRequest(ids.req, true, { [(await get()).lines[0].id]: 100 })).toMatchObject({ success: false });
  });
  it("the owner approves less; the order may not exceed it", async () => {
    actAs("admin");
    const line = (await get()).lines[0].id;
    mustSucceed(await decidePurchaseRequest(ids.req, true, { [line]: 60 }, "Enough for now"), "approve");
    actAs("stock");
    const big = await order(70, line);
    expect((await updatePOStatus(big, "SENT")).error).toContain("60 BAG");
    actAs("admin");
    mustSucceed(await cancelEntry("purchase_orders", big, "more than approved"), "cancel");
    actAs("stock");
    const po = await order(40, line);
    mustSucceed(await updatePOStatus(po, "SENT"), "send");
    expect(await get()).toMatchObject({ status: "APPROVED", decision_note: "Enough for now", lines: [{ approved_qty: 60, ordered_qty: 40, draft_qty: 0, remaining_qty: 20 }] });
    const listed = (await getPurchaseOrders({ show: "open" })).rows.find((o) => o.id === po)!;
    expect(listed).toMatchObject({ status: "SENT", requests: [expect.stringMatching(/^PRQ\//)] });
    expect((await getPurchaseOrders({ q: listed.requests[0] })).rows.map((o) => o.id).sort()).toEqual([big, po].sort());        // found by its request
    expect((await updatePOStatus(big, "SENT")).error).toMatch(/cancelled/);
  });
  it("without a request only an admin sends it, with a reason", async () => {
    const po = await order(5, null);
    expect((await updatePOStatus(po, "SENT")).error).toMatch(/No approved purchase request/);
    expect(await sendPOWithoutRequest(po, "Farmers are waiting")).toMatchObject({ success: false });
    actAs("admin");
    mustSucceed(await sendPOWithoutRequest(po, "Farmers are waiting"), "waive");
    expect((await admin.from("purchase_orders").select("status, request_waived_reason").eq("id", po).single()).data).toEqual({ status: "SENT", request_waived_reason: "Farmers are waiting" });
  });
  it("the rest is closed by its raiser; a viewer only reads", async () => {
    actAs("viewer");
    expect(await closePurchaseRequest(ids.req, "not needed")).toMatchObject({ success: false });
    expect((await get()).status).toBe("APPROVED");
    actAs("stock");
    mustSucceed(await closePurchaseRequest(ids.req, "enough stock now"), "close");
    expect((await get()).status).toBe("CLOSED");
  });
});
