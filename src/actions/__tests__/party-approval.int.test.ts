/** Migration 076 through the REAL server actions: approval, GST / LOA names on the invoice, pickers, documents, history. */
import { beforeAll, describe, expect, it, vi } from "vitest";
import { PDFDocument } from "pdf-lib";
import { signInAs, actAs } from "@/test/int/session";
import { admin, form, mustSucceed, seedStock, tag, today } from "@/test/int/helpers";
import { addParty, approveParties, getParties, getPartyHistory, rejectParty, updateParty } from "@/actions/parties";
import { deletePartyDocument, downloadPartyDocument, getPartyDocuments, uploadPartyDocument } from "@/actions/party-documents";
import { getFormLookups } from "@/actions/lookups";
import { createSalesInvoice, getInvoiceForPrint, postSalesInvoice } from "@/actions/sales-invoices";

// the local stack has no Storage service: keep the encrypted files in memory
const store = vi.hoisted(() => new Map<string, Uint8Array>());
vi.mock("@/lib/kyc-document-store", () => ({
  putKycObject: async (p: string, b: Uint8Array) => { store.set(p, b); },
  getKycObject: async (p: string) => store.get(p)!,
  removeKycObjects: async (ps: string[]) => { ps.forEach((p) => store.delete(p)); },
}));

const n = Date.now() % 100000;
const LOA = `F${String(n).padStart(5, "0")}`;
const MFMS = String(200000 + n);
const PAN = `AAAC${String.fromCharCode(65 + (n % 26))}${String(n).slice(-4).padStart(4, "0")}D`;
const GSTIN = `27${PAN}1Z5`;
const concern = `Krishi Bhandar ${tag}`;
const fields = (extra: Record<string, string | boolean> = {}) => form({
  name: concern, proprietor_name: "Ashoke Dhara", party_type: "CUSTOMER", is_customer: true, fert_authorization: "RETAILER", gst_status: "REGULAR",
  gstin: GSTIN, gst_concern_name: concern, gst_proprietor_name: "Ashoke Dhara", gst_address: "Main Road, Pune", mfms_id: MFMS,
  addr_village: "Wadgaon", district: "Pune", pincode: "411001", phone: "9000000001", phone_contact: "Proprietor", place_of_business: "Station Road",
  loa_applicable: true, loa_fert_number: LOA, loa_fert_issue_date: "2024-04-01", loa_fert_expiry_date: "2099-03-31", ...extra,
});
const mine = async () => (await getParties()).find((p) => p.name === concern)!;
let stock: Awaited<ReturnType<typeof seedStock>>;
const draft = async () => {
  const p = await mine();
  const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CREDIT", customer_id: p.id, customer_gstin: GSTIN, customer_state_code: "27",
    from_location: stock.location, is_interstate: false }, [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty: 1, unit_of_measure: "BAG", unit_price: 20, gst_rate: 5 }]));
  mustSucceed(r, "createSalesInvoice");
  return r.invoiceId!;
};

beforeAll(async () => {
  for (const u of ["admin", "sales"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("PAPR", 20);
});

describe("party approval (076)", () => {
  it("a party added by a sales user waits for approval and cannot be billed by that user", async () => {
    actAs("sales");
    mustSucceed(await addParty({}, fields({ approve_now: true })), "addParty");   // the tick is ignored: only admins approve
    const p = await mine();
    expect(p).toMatchObject({ approval_status: "PENDING", gst_name: `${concern}(Ashoke Dhara)-${MFMS}`, issues: ["LOA copy"],
                              place_of_business: "Station Road", phone_contact: "Proprietor" });
    const look = (await getFormLookups(["parties"])).parties.find((x) => x.id === p.id)!;
    expect(look.approval).toBe("PENDING");
    expect(look.search).toContain("station road");
    actAs("admin");   // a verified LOA alone is not an approval
    mustSucceed(await updateParty(p.id, {}, fields({ loa_fert_verified: true })), "admin verifies the LOA");
    actAs("sales");
    expect((await postSalesInvoice(await draft())).error).toMatch(/waiting for approval/);
    expect(await approveParties([p.id], "Trying it as a sales user")).toMatchObject({ success: false });
  });

  it("documents: stored encrypted, handed out as a watermarked copy, unmasked Aadhaar refused", async () => {
    const p = await mine();
    const pdf = await PDFDocument.create(); pdf.addPage([300, 300]);
    const bytes = Buffer.from(await pdf.save());
    const up = (docType: string, masked = "false") => {
      const fd = new FormData();
      fd.set("partyId", p.id); fd.set("docType", docType); fd.set("masked", masked);
      fd.set("file", new File([bytes], "loa.pdf", { type: "application/pdf" }));
      return uploadPartyDocument(fd);
    };
    expect(await up("AADHAAR_CARD")).toMatchObject({ success: false, error: expect.stringMatching(/blacked out/) });
    expect(store.size).toBe(0);   // a refused file is not kept
    mustSucceed(await up("LOA"), "uploadPartyDocument");
    expect(Buffer.from(Array.from(store.values())[0]).includes("%PDF")).toBe(false);
    const [doc] = await getPartyDocuments(p.id);
    const copy = await downloadPartyDocument(doc.id, "Checking the renewal date");
    if (!copy.success) throw new Error(copy.error);
    expect(Buffer.from(copy.base64, "base64").subarray(0, 4).toString()).toBe("%PDF");
    expect((await mine()).issues).toEqual([]);

    actAs("admin");
    mustSucceed(await up("OTHER").then((r) => ({ success: !r.success })), "the same file twice is refused");
    mustSucceed(await deletePartyDocument(doc.id, "Replaced by a better scan"), "deletePartyDocument");
    expect(store.size).toBe(0);
    mustSucceed(await up("LOA"), "upload again");
  });

  it("an admin approves; the invoice bills the GST name and ships to the LOA name", async () => {
    actAs("admin");
    const p = await mine();
    expect(await approveParties([p.id], "")).toMatchObject({ success: true, approved: 1 });
    expect((await mine()).approval_status).toBe("APPROVED");

    actAs("sales");
    const id = await draft();
    mustSucceed(await postSalesInvoice(id), "postSalesInvoice");
    const print = await getInvoiceForPrint(id);
    expect(print!.customer).toMatchObject({ name: `${concern}(Ashoke Dhara)-${MFMS}`, address: "Main Road, Pune", gstin: GSTIN });
    expect(print!.shipTo!.name).toBe(`Ashoke Dhara(${concern}) - ${MFMS}`);
    expect(print!.shipTo!.address).toMatch(/Place of business Station Road, AT Wadgaon/);
  });

  it("a non-admin's change sends the party back; history shows who changed what; rejected parties are closed", async () => {
    const p = await mine();
    mustSucceed(await updateParty(p.id, {}, fields({ phone: "9000000002" })), "new phone");
    expect((await mine()).approval_status).toBe("APPROVED");
    mustSucceed(await updateParty(p.id, {}, fields({ credit_limit: "50000" })), "new credit limit");
    expect((await mine()).approval_status).toBe("PENDING");
    const h = await getPartyHistory(p.id);
    expect(h.some((x) => x.changes.credit_limit?.[1] === 50000 && x.user_name)).toBe(true);

    actAs("admin");
    const id = await draft();
    mustSucceed(await rejectParty(p.id, "Licence found to be cancelled"), "rejectParty");
    expect((await postSalesInvoice(id)).error).toMatch(/was rejected/);
  });

  it("an admin approves while saving, and is told what is missing", async () => {
    const r = await addParty({}, form({ name: `Bare ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED", approve_now: true }));
    expect(r.success).toBe(true);
    expect(r.warning).toMatch(/still waiting for approval.*phone/);
    const again = await addParty({}, form({ name: `Bare2 ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED",
                                            approve_now: true, approval_note: "Known customer for years" }));
    expect(again.warning).toBeUndefined();
    const { data } = await admin.from("parties").select("approval_status").eq("name", `Bare2 ${tag}`).single();
    expect(data!.approval_status).toBe("APPROVED");
  });
});
