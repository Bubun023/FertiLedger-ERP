import { istToday } from "@/lib/ist";
import { adminClient } from "./session";

export const admin = adminClient();
export const tag = Date.now().toString(36).toUpperCase();
export const today = istToday();

/** FormData with simple string fields plus a JSON "lines" field - the shape the older form-based actions expect. */
export function form(fields: Record<string, string | number | boolean>, lines?: unknown[]) {
  const fd = new FormData();
  for (const [k, v] of Object.entries(fields)) fd.set(k, String(v));
  if (lines) fd.set("lines", JSON.stringify(lines));
  return fd;
}

type Result = { success?: boolean; error?: string; fieldErrors?: Record<string, string[]> };
/** Fails with the action's own message (and field errors) instead of an opaque "expected true". */
export function mustSucceed(r: Result, what: string) {
  if (!r.success) throw new Error(`${what} failed: ${r.error ?? JSON.stringify(r.fieldErrors)}`);
}

export async function tenantId() {
  return (await admin.from("tenants").select("id").eq("slug", "demo").single()).data!.id as string;
}
export async function idByName(table: string, name: string) {
  const { data, error } = await admin.from(table).select("id").eq("name", name).eq("tenant_id", await tenantId()).single();
  if (error || !data) throw new Error(`${table} "${name}" not found: ${error?.message}`);
  return data.id as string;
}
/** Fertilizer sales need a classified buyer with a valid, verified licence (migrations 057/058): give a test customer both. */
export async function licenceCustomer(partyId: string) {
  const { data: p, error: pe } = await admin.from("parties").update({ fert_authorization: "RETAILER" })
    .eq("id", partyId).select("tenant_id, organisation_id").single();
  if (pe || !p) throw new Error(`could not classify customer: ${pe?.message}`);
  const from = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
  const to = new Date(Date.now() + 365 * 864e5).toISOString().slice(0, 10);
  const { error } = await admin.from("licences").insert({
    tenant_id: p.tenant_id, organisation_id: p.organisation_id, licence_number: `TEST-LIC-${partyId.slice(0, 8)}`,
    licence_type: "FERTILIZER_RETAIL", valid_from: from, valid_to: to,
    entity_type: "PARTY", entity_id: partyId, party_id: partyId, verification_status: "VERIFIED", status: "ACTIVE",
  });
  if (error) throw new Error(`could not add a licence for the customer: ${error.message}`);
}
export async function stockOf(opts: { batchId?: string; productId?: string; locationId?: string }) {
  let q = admin.from("stock_balance").select("balance_qty");
  if (opts.batchId) q = q.eq("batch_id", opts.batchId);
  if (opts.productId) q = q.eq("product_id", opts.productId);
  if (opts.locationId) q = q.eq("location_id", opts.locationId);
  const { data } = await q;
  return (data ?? []).reduce((s, r) => s + Number(r.balance_qty), 0);
}
export async function glBalance(code: string) {
  const { data } = await admin.from("vw_trial_balance").select("period_debit, period_credit").eq("account_code", code).eq("tenant_id", await tenantId());
  return Math.round((data ?? []).reduce((s, r) => s + Number(r.period_debit) - Number(r.period_credit), 0) * 100) / 100;
}

/**
 * Builds fresh stock through the real actions: a location, a product and a posted purchase invoice of `qty` bags.
 * Returns the ids so a test can sell / adjust / transfer it without depending on other tests or leftovers.
 */
export async function seedStock(label: string, qty = 100, unitPrice = 10) {
  const { addLocation } = await import("@/actions/locations");
  const { addProduct } = await import("@/actions/products");
  const { createPurchaseInvoice, postPurchaseInvoice } = await import("@/actions/purchase-invoices");
  const key = `${label}${tag}`;
  mustSucceed(await addLocation({}, form({ name: `Loc ${key}`, code: key.slice(0, 20), location_type: "OWN", ownership: "OWN" })), "addLocation");
  mustSucceed(await addProduct({}, form({ name: `Prod ${key}`, product_code: key.slice(0, 20), category: "FERTILIZER", hsn_code: "3102",
    unit_of_measure: "BAG", gst_rate: 5, tax_status: "TAXABLE", mrp: 300, selling_price: 20, purchase_price: unitPrice, batch_required: true })), "addProduct");
  const location = await idByName("locations", `Loc ${key}`);
  const product = await idByName("products", `Prod ${key}`);
  const supplier = await idByName("parties", "Kisan Fertilisers Ltd");
  const pi = await createPurchaseInvoice({}, form({ supplier_id: supplier, supplier_type: "REGISTERED", invoice_date: today,
    supplier_invoice_no: `S-${key}`, received_at_location: location, is_interstate: false },
    [{ product_id: product, hsn_code: "3102", batch_number: `B-${key}`, received_qty: qty, free_qty: 0, unit_of_measure: "BAG", unit_price: unitPrice, gst_rate: 5 }]));
  mustSucceed(pi, "createPurchaseInvoice");
  mustSucceed(await postPurchaseInvoice(pi.invoiceId!), "postPurchaseInvoice");
  const batch = (await admin.from("batch_register").select("id").eq("batch_number", `B-${key}`).single()).data!.id as string;
  return { location, product, supplier, batch, key };
}
