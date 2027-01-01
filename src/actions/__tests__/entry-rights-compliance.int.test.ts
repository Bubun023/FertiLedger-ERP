/** Edit / cancel of gate passes, C&F claims, return requests and licences through the real actions (the rules themselves: e2e_entry_rights_compliance.sql). */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { admin, form, idByName, licenceCustomer, mustSucceed, seedStock, tag, today } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { cancelEntry, deleteEntry, getEntryForEdit, restoreEntry, saveEntryRights } from "@/actions/entries";
import type { EntryForEdit, EntryType } from "@/lib/entries";
import { getOrgUsers } from "@/actions/admin";
import { addParty } from "@/actions/parties";
import { addLocation } from "@/actions/locations";
import { createSalesInvoice, postSalesInvoice } from "@/actions/sales-invoices";
import { correctGatePass, getGatePasses, issueGatePass } from "@/actions/gate-passes";
import { correctCfClaim, getCfClaims, raiseCfClaim, updateCfClaim } from "@/actions/cf-dispatch";
import { approveReturnRequest, correctReturnRequest, createReturnRequest, getReturnRegister, getReturnRequestDetail, getReturnableLines, verifyReturnCompliance, verifyReturnCustody } from "@/actions/sales-returns";
import { addLicence, getLicences, updateLicence } from "@/actions/licences";

let stock: Awaited<ReturnType<typeof seedStock>>, dealer = "", depot = "", invoice = "", stockUser = "";
const load = async (t: EntryType, id: string): Promise<EntryForEdit> => {
  const r = await getEntryForEdit(t, id);
  if (!r.entry) throw new Error(r.error);
  return r.entry;
};
const why = (e: EntryForEdit, reason: string) => ({ id: e.id, seen: e.seen, reason, creditReason: null });

beforeAll(async () => {
  await signInAs("stock"); await signInAs("admin");
  stock = await seedStock("ERC", 100, 10);
  mustSucceed(await addParty({}, form({ name: `ERC Dealer ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", state_code: "27" })), "addParty");
  dealer = await idByName("parties", `ERC Dealer ${tag}`);
  await licenceCustomer(dealer);
  mustSucceed(await addLocation({}, form({ name: `ERC Depot ${tag}`, location_type: "CF_DEPOT", ownership: "CF_AGENT", state: "West Bengal" })), "addLocation");
  depot = await idByName("locations", `ERC Depot ${tag}`);
  const si = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CREDIT", customer_id: dealer, customer_name: `ERC Dealer ${tag}`, customer_state_code: "27", place_of_supply: "27", from_location: stock.location },
    [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty: 40, unit_of_measure: "BAG", unit_price: 20, discount_percent: 0, gst_rate: 5 }]));
  mustSucceed(si, "createSalesInvoice");
  invoice = si.invoiceId!;
  mustSucceed(await postSalesInvoice(invoice), "postSalesInvoice");
  stockUser = (await getOrgUsers()).find((u) => u.email === "stock@fertiledger.test")!.user_id;
}, 60000);
afterAll(async () => { await admin.from("entry_rights").delete().eq("user_id", stockUser); });

describe("papers", () => {
  beforeAll(() => actAs("admin"));

  it("gate pass: corrected, cancelled, issued again", async () => {
    const mine = async () => (await getGatePasses()).filter((g) => g.reference_doc_id === invoice);
    mustSucceed(await issueGatePass({ referenceType: "SALE_INVOICE", referenceId: invoice, passType: "OUTWARD_SALE", vehicleNo: "WB01AB1234", totalPackages: 40 }), "issue");
    const [g] = await mine();
    const res = await correctGatePass({ vehicleNo: "wb 02 cd 5678", driverName: "Ravi", totalPackages: 41 }, why(await load("gate_passes", g.id), "Another vehicle came"));
    expect(res).toMatchObject({ success: true, gatePassNo: g.gate_pass_no });
    expect((await mine())[0]).toMatchObject({ vehicle_no: "WB02CD5678", driver_name: "Ravi", total_packages: 41, status: "ISSUED", corrected_at: expect.any(String) });
    expect(await deleteEntry("gate_passes", g.id)).toMatchObject({ success: false });
    mustSucceed(await cancelEntry("gate_passes", g.id, "It went back empty"), "cancel");
    expect((await mine())[0]).toMatchObject({ status: "CANCELLED", is_voided: true, cancel_reason: "It went back empty" });
    mustSucceed(await issueGatePass({ referenceType: "SALE_INVOICE", referenceId: invoice, passType: "OUTWARD_SALE", vehicleNo: "WB03EF1111" }), "issue again");
  });

  it("claim: corrected while open, only the outcome once settled, cancelled", async () => {
    const claim = { locationId: depot, againstPartyId: dealer, claimType: "SHORTAGE" as const, productId: stock.product, qty: 2, value: 20, description: `Two bags short ${tag}` };
    const res = await raiseCfClaim(claim); mustSucceed(res, "raise");
    const mine = async () => (await getCfClaims()).find((c) => c.claim_no === (res as { claimNo: string }).claimNo)!;
    const { id } = await mine();
    mustSucceed(await correctCfClaim({ claim: { ...claim, qty: 3, value: 30 } }, why(await load("cf_claims", id), "Three bags were short")), "correct");
    expect(await mine()).toMatchObject({ qty: 3, claim_value: 30, status: "OPEN" });
    mustSucceed(await updateCfClaim({ claimId: id, status: "SETTLED", amount: 25, reference: "CN-7" }), "settle");
    const e = await load("cf_claims", id);
    expect(e.blocker).toMatch(/settled/);
    expect(await correctCfClaim({ claim: { ...claim, qty: 9 } }, why(e, "Nine bags"))).toMatchObject({ success: false, error: expect.stringMatching(/already settled/) });
    mustSucceed(await correctCfClaim({ outcome: { settledAmount: 27, reference: "CN-8" } }, why(e, "Read the note wrongly")), "correct the outcome");
    expect(await mine()).toMatchObject({ settled_amount: 27, settlement_ref: "CN-8", status: "SETTLED" });
    mustSucceed(await cancelEntry("cf_claims", id, "Claimed twice"), "cancel");
    expect(await mine()).toMatchObject({ status: "CANCELLED", cancel_reason: "Claimed twice" });
  });

  it("return request: other quantities open the checks again; cancelled, the quantity is free", async () => {
    const [line] = await getReturnableLines(invoice);
    const head = { requestDate: today, reasonCode: "NOT_SOLD" as const, reasonDetail: "Could not sell before the season ended", partyLetterRef: `ERC-${tag}`, goodsDelivered: true, goodsMarketable: true, buyerItcClaimed: false };
    const rq = await createReturnRequest({ invoiceId: invoice, ...head, lines: [{ originalLineId: line.id, requestedQty: 10, soldByBuyerQty: 0 }] });
    mustSucceed(rq, "create");
    const id = (rq as { requestId: string }).requestId;
    const mine = async () => (await getReturnRegister({ show: "every", q: (rq as { requestNo: string }).requestNo })).rows.find((r) => r.request_id === id)!;
    mustSucceed(await verifyReturnCompliance({ requestId: id, passed: true, ifmsStatus: "NOT_APPLICABLE" }), "compliance");
    const d = await getReturnRequestDetail(id);
    mustSucceed(await verifyReturnCustody({ requestId: id, actualStatus: "RETURNED_PHYSICALLY", returnLocationId: stock.location, lines: [{ lineId: d!.lines[0].id, verifiedQty: 10 }] }), "custody");
    mustSucceed(await approveReturnRequest(id, "Owner", "Counted at the godown"), "approve");
    expect((await getReturnableLines(invoice))[0].open).toBe(30);
    expect((await getReturnableLines(invoice, id))[0].open).toBe(40);
    const lines = (q: number) => [{ id: d!.lines[0].id, originalLineId: line.id, requestedQty: q, soldByBuyerQty: 0 }];
    mustSucceed(await correctReturnRequest({ ...head, partyLetterRef: `ERC2-${tag}`, lines: lines(10) }, why(await load("sales_return_requests", id), "Number on the letter")), "letter");
    expect(await mine()).toMatchObject({ status: "APPROVED", custody_status: "VERIFIED", party_letter_ref: `ERC2-${tag}` });
    mustSucceed(await correctReturnRequest({ ...head, partyLetterRef: `ERC2-${tag}`, lines: lines(12) }, why(await load("sales_return_requests", id), "Twelve bags came")), "quantity");
    expect(await mine()).toMatchObject({ status: "SUBMITTED", compliance_status: "PENDING", custody_status: "PENDING", requested_qty: 12, verified_qty: null });
    mustSucceed(await cancelEntry("sales_return_requests", id, "The party keeps them"), "cancel");
    expect(await mine()).toMatchObject({ status: "CANCELLED", cancel_reason: "The party keeps them" });
    expect((await getReturnableLines(invoice))[0].open).toBe(40);
  });
});

describe("licences", () => {
  const fields = (no: string, extra = {}) => form({ licence_number: no, licence_type: "PESTICIDE", entity_type: "PARTY", entity_id: dealer, valid_from: "2020-01-01", valid_to: "2021-12-31", approved_premises: "Shop 4", ...extra });
  const find = async (no: string, archived = false) => (await getLicences(archived)).find((l) => l.licence_number === no);

  it("a user without the right may finish a new one but not change an old one", async () => {
    actAs("admin"); const no = `ERC-L-${tag}`;
    mustSucceed(await addLicence({}, fields(no, { verification_status: "VERIFIED" })), "add");
    const l = (await find(no))!;
    expect(l.approved_premises).toBe("Shop 4");
    actAs("stock");
    expect(await updateLicence(l.id, {}, fields(no, { valid_to: "2025-12-31", verification_status: "VERIFIED" }))).toMatchObject({ error: expect.stringMatching(/do not have the right/) });
    expect(await cancelEntry("licences", l.id, "Not wanted")).toMatchObject({ success: false });
    mustSucceed(await addLicence({}, fields(`${no}-S`)), "stock user adds");
    mustSucceed(await updateLicence((await find(`${no}-S`))!.id, {}, fields(`${no}-S`, { issuing_authority: "District" })), "and finishes it");
    actAs("admin");
    mustSucceed(await saveEntryRights(stockUser, "STOCK_MANAGER", { licences: { edit: true, cancel: true, delete: true } }), "give the right");
    actAs("stock");
    mustSucceed(await updateLicence(l.id, {}, fields(no, { valid_to: "2025-12-31", verification_status: "VERIFIED" })), "update");
    expect((await find(no))!.verification_status).toBe("UNVERIFIED");
    mustSucceed(await cancelEntry("licences", l.id, "Given up by the party"), "archive");
    expect(await find(no)).toBeUndefined(); expect(await find(no, true)).toBeTruthy();
    expect(await addLicence({}, fields(no))).toMatchObject({ error: expect.stringMatching(/already on file/) });
    mustSucceed(await restoreEntry("licences", l.id), "restore");
    mustSucceed(await deleteEntry("licences", l.id, "Entered twice"), "delete");
    expect(await find(no)).toBeUndefined();
  });
});
