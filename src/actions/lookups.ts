"use server";

// One place that feeds the pickers on data-entry forms (instead of asking the user to paste record IDs).
// Everything is scoped to the signed-in user's tenant + organisation; RLS applies as well.

import { createClient } from "@/lib/supabase/server";
import { getUserContext } from "./context";
import { partySearchText } from "@/lib/party-master";

export interface LookupParty {
  id: string; name: string; code: string | null; gstin: string | null;
  isCustomer: boolean; isSupplier: boolean; isCfAgent: boolean; isTransporter: boolean;
  /** only an APPROVED party can be billed by everybody (migration 076) */
  approval: "PENDING" | "APPROVED" | "REJECTED";
  /** extra words the picker's filter box finds the party by */
  search: string;
}
export interface LookupLocation { id: string; name: string; code: string | null; type: string; ownership: string | null; isRetailCounter: boolean }
export interface LookupProduct {
  id: string; name: string; code: string | null; hsn: string; uom: string; gstRate: number; price: number; mrp: number | null;
  purchasePrice: number; category: string;
  /** units in one case / carton (migration 072); null = sold by the unit only */
  unitsPerCase: number | null;
  /** kg in one unit, when stock is kept in bags / packets with a pack size in KG; null = no conversion to tonnes */
  kgPerUnit: number | null;
  packSize: number | null;
}
export interface LookupBatch {
  id: string; batchNumber: string; productId: string; locationId: string; qty: number; cost: number; expiry: string | null;
}
export interface LookupAccount { id: string; code: string; name: string; type: string; controlType: string | null }
export interface LookupTransporter { id: string; name: string; code: string | null }
export interface LookupFarmer { id: string; name: string; code: string | null; village: string | null; phone: string | null }
export interface FormLookups {
  parties: LookupParty[]; locations: LookupLocation[]; products: LookupProduct[]; batches: LookupBatch[];
  accounts: LookupAccount[]; transporters: LookupTransporter[]; farmers: LookupFarmer[];
}

type Need = keyof FormLookups;

/** Picker data for forms. Ask only for what the form needs: getFormLookups(["parties", "products"]). */
export async function getFormLookups(need: Need[] = ["parties", "locations", "products"]): Promise<FormLookups> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const want = new Set(need);
  const skip = Promise.resolve({ data: [] as never[], error: null });

  const [pa, lo, pr, ba, ac, tr, fa] = await Promise.all([
    want.has("parties") ? supabase.from("parties")
      .select("id, name, display_name, code, gstin, party_type, is_customer, is_supplier, is_cf_agent, is_transporter, approval_status, gst_name, proprietor_name, pan, mfms_id, mfms_id_retail, place_of_business, addr_village, post_office, police_station, sub_division, district, phone, alt_phone, licences!licences_party_id_fkey(licence_number)")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("is_active", true).order("display_name") : skip,
    want.has("locations") ? supabase.from("locations")
      .select("id, name, code, location_type, ownership, is_retail_counter")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("is_active", true).order("name") : skip,
    want.has("products") ? supabase.from("products")
      .select("id, name, product_code, hsn_code, unit_of_measure, gst_rate, selling_price, purchase_price, mrp, category, units_per_case, pack_size, pack_uom")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("is_active", true).order("name") : skip,
    want.has("batches") ? supabase.from("batch_register")
      .select("id, batch_number, product_id, location_id, current_qty, landing_cost_per_unit, purchase_rate, expiry_date")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("status", "OPEN").gt("current_qty", 0)
      .order("expiry_date", { ascending: true, nullsFirst: false }) : skip,
    want.has("accounts") ? supabase.from("chart_of_accounts")
      .select("id, account_code, account_name, account_type, control_type")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("is_active", true).order("account_code") : skip,
    want.has("transporters") ? supabase.from("transporters")
      .select("id, transporter_code, legal_name")
      .eq("tenant_id", ctx.tenantId).eq("is_active", true).order("legal_name") : skip,
    want.has("farmers") ? supabase.from("farmers")
      .select("id, farmer_code, first_name, last_name, village, phone")
      .eq("tenant_id", ctx.tenantId).eq("is_active", true).order("first_name") : skip,
  ]);
  for (const [label, r] of [["parties", pa], ["locations", lo], ["products", pr], ["batches", ba], ["accounts", ac],
                            ["transporters", tr], ["farmers", fa]] as const) {
    if (r.error) throw new Error(`Lookup ${label}: ${r.error.message}`);
  }

  /* eslint-disable @typescript-eslint/no-explicit-any */
  return {
    parties: (pa.data as any[]).map((p) => ({
      // pickers show the display name (proprietor(concern) - MFMS / LOA numbers, or - village), migration 071
      id: p.id, name: p.display_name ?? p.name, code: p.code ?? null, gstin: p.gstin ?? null,
      isCustomer: !!p.is_customer || ["CUSTOMER", "BOTH"].includes(p.party_type),
      isSupplier: !!p.is_supplier || ["SUPPLIER", "BOTH"].includes(p.party_type),
      isCfAgent: !!p.is_cf_agent || p.party_type === "CF_AGENT",
      isTransporter: !!p.is_transporter,
      approval: p.approval_status ?? "APPROVED", search: partySearchText({ ...p, loas: p.licences }),
    })),
    locations: (lo.data as any[]).map((l) => ({ id: l.id, name: l.name, code: l.code ?? null, type: l.location_type, ownership: l.ownership ?? null,
                                               isRetailCounter: !!l.is_retail_counter })),
    products: (pr.data as any[]).map((p) => ({
      id: p.id, name: p.name, code: p.product_code ?? null, hsn: p.hsn_code ?? "", uom: p.unit_of_measure,
      gstRate: Number(p.gst_rate ?? 0), price: Number(p.selling_price ?? p.mrp ?? 0), mrp: p.mrp == null ? null : Number(p.mrp),
      purchasePrice: Number(p.purchase_price ?? 0),
      category: p.category,
      packSize: Number(p.pack_size) > 0 ? Number(p.pack_size) : null,
      unitsPerCase: p.units_per_case == null ? null : Number(p.units_per_case),
      kgPerUnit: Number(p.pack_size) > 0 && /^kgs?$/i.test((p.pack_uom ?? "").trim()) && !/^(mt|to|ton|tonne|kgs?|qtl|quintal)$/i.test((p.unit_of_measure ?? "").trim()) ? Number(p.pack_size) : null,
    })),
    batches: (ba.data as any[]).map((b) => ({
      id: b.id, batchNumber: b.batch_number, productId: b.product_id, locationId: b.location_id, qty: Number(b.current_qty),
      cost: Number(b.landing_cost_per_unit || b.purchase_rate || 0), expiry: b.expiry_date ?? null,
    })),
    accounts: (ac.data as any[]).map((a) => ({ id: a.id, code: a.account_code, name: a.account_name, type: a.account_type, controlType: a.control_type ?? null })),
    transporters: (tr.data as any[]).map((t) => ({ id: t.id, name: t.legal_name, code: t.transporter_code ?? null })),
    farmers: (fa.data as any[]).map((f) => ({
      id: f.id, name: [f.first_name, f.last_name].filter(Boolean).join(" "), code: f.farmer_code ?? null,
      village: f.village ?? null, phone: f.phone ?? null,
    })),
  };
  /* eslint-enable @typescript-eslint/no-explicit-any */
}
