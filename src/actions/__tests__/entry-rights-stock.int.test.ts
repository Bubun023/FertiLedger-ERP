/** Edit / cancel / delete of stock documents and master data through the real actions (the rules themselves: e2e_entry_rights_stock.sql). */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { admin, form, idByName, mustSucceed, seedStock, stockOf, tag, today } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { cancelEntry, deleteEntry, getEntryForEdit, restoreEntry, saveEntryRights } from "@/actions/entries";
import type { EntryForEdit, EntryType } from "@/lib/entries";
import { getOrgUsers } from "@/actions/admin";
import { addParty, getParties, updateParty } from "@/actions/parties";
import { addLocation, getLocations } from "@/actions/locations";
import { createStockAdjustment, getStockAdjustments } from "@/actions/inventory";
import { createStockJournal, getStockJournals } from "@/actions/stock-journals";
import { createMemoPurchase, getMemoPurchases, postMemoPurchase } from "@/actions/memo";
import { createDeliveryChallan, createStockTransfer, createTransporter, dispatchStockTransfer, getDeliveryChallans, getStockTransfers, getTransporters, receiveStockTransfer, updateTransporter } from "@/actions/logistics";

let stock: Awaited<ReturnType<typeof seedStock>>, shop = "", supplier = "", stockUser = "";
const load = async (t: EntryType, id: string): Promise<EntryForEdit> => {
  const r = await getEntryForEdit(t, id);
  if (!r.entry) throw new Error(r.error);
  return r.entry;
};
const why = (e: EntryForEdit, reason: string) => ({ id: e.id, seen: e.seen, reason, creditReason: null });
const here = () => stockOf({ batchId: stock.batch, locationId: stock.location } as Parameters<typeof stockOf>[0]);

beforeAll(async () => {
  await signInAs("stock"); await signInAs("admin");
  stock = await seedStock("ERS", 100, 10);
  mustSucceed(await addLocation({}, form({ name: `ERS Shop ${tag}`, location_type: "OWN", ownership: "OWN", state: "West Bengal" })), "addLocation");
  shop = await idByName("locations", `ERS Shop ${tag}`);
  mustSucceed(await addParty({}, form({ name: `ERS Supplier ${tag}`, party_type: "SUPPLIER", is_supplier: true, gst_status: "UNREGISTERED", state_code: "27" })), "addParty");
  supplier = await idByName("parties", `ERS Supplier ${tag}`);
  stockUser = (await getOrgUsers()).find((u) => u.email === "stock@fertiledger.test")!.user_id;
}, 60000);
afterAll(async () => { await admin.from("entry_rights").delete().eq("user_id", stockUser); });

describe("stock documents", () => {
  beforeAll(() => actAs("admin"));

  it("transfer: corrected as draft and after receipt, then cancelled", async () => {
    const no = `ERS-T-${tag}`.toUpperCase();
    const input = (qty: number, item: Record<string, unknown> = {}) => ({ transfer_no: no, transfer_date: today, transfer_type: "INTER_BRANCH", source_location_id: stock.location, destination_location_id: shop,
      items: [{ product_id: stock.product, source_batch_id: stock.batch, unit_of_measure: "BAG", requested_qty: qty, unit_cost: 10, ...item }] }) as Parameters<typeof createStockTransfer>[0];
    mustSucceed(await createStockTransfer(input(20)), "create");
    const mine = async () => (await getStockTransfers()).find((t) => t.transfer_no === no)!;
    const id = (await mine()).id;
    let e = await load("stock_transfers", id);
    mustSucceed(await createStockTransfer(input(30, { id: e.lines[0].id }), why(e, "")), "correct the draft");
    mustSucceed(await dispatchStockTransfer(id), "dispatch");
    mustSucceed(await receiveStockTransfer(id, [{ itemId: e.lines[0].id, received: 28, damaged: 1 }]), "receive");
    expect(await here()).toBe(70);
    e = await load("stock_transfers", id);
    mustSucceed(await createStockTransfer(input(25, { id: e.lines[0].id, damaged_qty: 2, shortage_qty: 0 }), why(e, "Twenty five bags went")), "correct the received one");
    expect(await here()).toBe(75);
    expect(await mine()).toMatchObject({ status: "RECEIVED", corrected_at: expect.any(String), items: [{ received_qty: 23, damaged_qty: 2, shortage_qty: 0 }] });
    mustSucceed(await cancelEntry("stock_transfers", id, "Sent by mistake"), "cancel");
    expect(await here()).toBe(100);
    expect(await mine()).toMatchObject({ status: "CANCELLED", cancel_reason: "Sent by mistake" });
  });

  it("adjustment", async () => {
    const f = { adjustment_date: today, product_id: stock.product, batch_id: stock.batch, location_id: stock.location, reason: "DAMAGE", qty_adjustment: -4 };
    const r = await createStockAdjustment(f);
    if (!r.data) throw new Error(r.error);
    const row = async () => (await getStockAdjustments()).find((a) => a.adjustment_no === r.data!.adjustment_no)!;
    const e = await load("stock_adjustments", (await row()).id);
    expect((await createStockAdjustment({ ...f, qty_adjustment: -6 }, why(e, ""))).error).toMatch(/reason/);
    expect((await createStockAdjustment({ ...f, qty_adjustment: -6 }, why(e, "Six were torn"))).data?.adjustment_no).toBe(r.data.adjustment_no);
    expect(await here()).toBe(94);
    mustSucceed(await cancelEntry("stock_adjustments", e.id, "Counted again"), "cancel");
    expect(await here()).toBe(100);
    expect(await row()).toMatchObject({ status: "CANCELLED", cancelled_by_name: expect.any(String) });
  });

  it("stock journal, with another batch-less line and a kept incoming batch", async () => {
    const j = (out: number, back: number, ids: { out?: string; in?: string } = {}) => ({ date: today, locationId: stock.location, reason: "Billed under another name",
      out: [{ id: ids.out, batchId: stock.batch, qty: out }], in: [{ id: ids.in, productId: stock.product, qty: back }] });
    const r = await createStockJournal(j(10, 10));
    if (!r.success) throw new Error(r.error);
    const row = async () => (await getStockJournals()).find((x) => x.journal_no === r.journalNo)!;
    const e = await load("stock_journals", (await row()).id);
    const line = (d: string) => e.lines.find((l) => l.direction === d)!;
    mustSucceed(await createStockJournal(j(12, 24, { out: line("OUT").id, in: line("IN").id }), why(e, "Twelve went out")), "correct");
    expect(await here()).toBe(88);
    expect(await stockOf({ batchId: line("IN").batch_id } as Parameters<typeof stockOf>[0])).toBe(24);
    expect((await row()).lines.find((l) => l.direction === "IN")).toMatchObject({ batch_id: line("IN").batch_id, unit_cost: 5 });
    mustSucceed(await cancelEntry("stock_journals", e.id, "Not needed"), "cancel");
    expect(await here()).toBe(100);
  });

  it("memo purchase", async () => {
    const m = (qty: number, id?: string) => ({ supplier_id: supplier, received_at_location: stock.location, memo_date: today, supplier_ref: `CH-${tag}`,
      lines: [{ id, product_id: stock.product, qty, rate: 9 }] });
    const r = await createMemoPurchase(m(5));
    if (!r.success) throw new Error(r.error);
    const row = async () => (await getMemoPurchases()).find((x) => x.memo_no === r.memoNo)!;
    const { id } = await row();
    mustSucceed(await postMemoPurchase(id), "post");
    const e = await load("memo_purchases", id);
    mustSucceed(await createMemoPurchase(m(8, e.lines[0].id), why(e, "Eight bags came")), "correct");
    expect(await row()).toMatchObject({ status: "POSTED", total_value: 72 });
    mustSucceed(await cancelEntry("memo_purchases", id, "Entered twice"), "cancel");
    expect(await stockOf({ batchId: e.lines[0].batch_id } as Parameters<typeof stockOf>[0])).toBe(0);
  });

  it("delivery challan", async () => {
    const no = `ERS-C-${tag}`.toUpperCase();
    const c = (qty: number, id?: string) => ({ challan_no: no, challan_date: today, purpose: "OTHER_PERMITTED", dispatch_location_id: stock.location, consignee_name: "Somebody", delivery_address: "Station Road", place_of_supply_state: "West Bengal",
      items: [{ id, product_id: stock.product, batch_id: stock.batch, unit_of_measure: "BAG", qty, declared_unit_rate: 10 }] }) as Parameters<typeof createDeliveryChallan>[0];
    mustSucceed(await createDeliveryChallan(c(3)), "create");
    const row = async () => (await getDeliveryChallans()).find((x) => x.challan_no === no)!;
    const e = await load("delivery_challans", (await row()).id);
    mustSucceed(await createDeliveryChallan(c(4, e.lines[0].id), why(e, "Four bags")), "correct");
    expect(await row()).toMatchObject({ status: "DISPATCHED", total_qty: 4, approximate_value: 40 });
    mustSucceed(await cancelEntry("delivery_challans", e.id, "Lorry did not go"), "cancel");
    expect((await row()).status).toBe("CANCELLED");
  });
});

describe("master data", () => {
  it("staff need the right; the admin gives it", async () => {
    const f = () => form({ name: `ERS Supplier ${tag}`, party_type: "SUPPLIER", is_supplier: true, gst_status: "UNREGISTERED", state_code: "27", phone: "9000000002" });
    actAs("stock");
    expect((await updateParty(supplier, {}, f())).error).toMatch(/do not have the right/);
    expect(await cancelEntry("parties", supplier, "not ours")).toMatchObject({ success: false });
    actAs("admin");
    mustSucceed(await saveEntryRights(stockUser, "STOCK_MANAGER", { parties: { edit: true, cancel: false, delete: false } }), "give");
    actAs("stock");
    mustSucceed(await updateParty(supplier, {}, f()), "update");
    expect((await cancelEntry("parties", supplier, "not ours")).success).toBe(false);
  });

  it("archive, restore, and delete only what was never used", async () => {
    actAs("admin");
    expect(await deleteEntry("parties", supplier)).toMatchObject({ success: false, error: expect.stringMatching(/already used/) });
    mustSucceed(await cancelEntry("parties", supplier, "No longer supplies"), "archive");
    expect((await getParties()).some((p) => p.id === supplier)).toBe(false);
    expect((await getParties(true)).some((p) => p.id === supplier)).toBe(true);
    mustSucceed(await restoreEntry("parties", supplier), "restore");
    expect((await getParties()).some((p) => p.id === supplier)).toBe(true);

    mustSucceed(await addLocation({}, form({ name: `ERS Typo ${tag}`, location_type: "OWN", ownership: "OWN" })), "addLocation");
    const typo = await idByName("locations", `ERS Typo ${tag}`);
    mustSucceed(await deleteEntry("locations", typo, "typed twice"), "delete");
    expect((await getLocations(true)).some((l) => l.id === typo)).toBe(false);
  });

  it("transporter: corrected and archived", async () => {
    const t = { transporter_code: `ERS${tag}`.slice(0, 30), legal_name: `ERS Lorry ${tag}` };
    mustSucceed(await createTransporter(t), "create");
    const row = async () => (await getTransporters()).find((x) => x.legal_name.startsWith(`ERS Lorry ${tag}`))!;
    const { id } = await row();
    mustSucceed(await updateTransporter(id, { ...t, legal_name: `ERS Lorry ${tag} Pvt Ltd`, mobile: "9000000003" }), "update");
    mustSucceed(await cancelEntry("transporters", id, "Closed down"), "archive");
    expect(await row()).toMatchObject({ is_active: false, mobile: "9000000003", legal_name: `ERS Lorry ${tag} Pvt Ltd` });
  });
});
