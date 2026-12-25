"use server";

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext, writeAuditLog } from "./context";
import { panFromGstin, readLoas, type LoaInput } from "@/lib/party-master";

// ─── Zod Schemas ──────────────────────────────────────────────
const GSTIN_REGEX = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[1-9A-Z]{1}Z[0-9A-Z]{1}$/;
const PAN_REGEX   = /^[A-Z]{5}[0-9]{4}[A-Z]{1}$/;
const opt = (max: number) => z.string().trim().max(max).optional().or(z.literal(""));

const PartySchema = z.object({
  // Core identity: name = concern name (LOA)
  name:                   z.string().trim().min(1, "Concern name is required").max(200),
  proprietor_name:        opt(200),
  code:                   opt(20),
  alias:                  opt(200),

  // Legacy type (kept for backwards compat — new records use multi-role flags)
  party_type:             z.enum(["CUSTOMER", "SUPPLIER", "CF_AGENT", "BOTH"]),

  // Multi-role flags
  is_customer:            z.boolean().default(false),
  is_supplier:            z.boolean().default(false),
  is_cf_agent:            z.boolean().default(false),
  is_transporter:         z.boolean().default(false),
  is_wholesaler_licensed: z.boolean().default(false),
  is_retailer_licensed:   z.boolean().default(false),
  is_institutional:       z.boolean().default(false),

  // Fertilizer authorization (Phase A). Blank = not yet classified.
  fert_authorization:     z.preprocess(
    (v) => (v === "" || v === undefined || v === null ? null : v),
    z.enum(["WHOLESALER", "RETAILER", "WHOLESALE_RETAIL", "FARMER", "COOPERATIVE", "FPO", "INSTITUTIONAL"]).nullable(),
  ),

  // GST profile (PAN is taken from the GSTIN when there is one)
  gstin:                  z.string().regex(GSTIN_REGEX, "Invalid GSTIN").optional().or(z.literal("")),
  gst_status:             z.enum(["REGULAR","COMPOSITION","UNREGISTERED","EXEMPT","SUSPENDED","CANCELLED"]).default("UNREGISTERED"),
  pan:                    z.string().regex(PAN_REGEX, "Invalid PAN format").optional().or(z.literal("")),
  state_code:             z.string().length(2).optional().or(z.literal("")),
  place_of_supply:        z.string().length(2).optional().or(z.literal("")),
  gst_concern_name:       opt(200),
  gst_proprietor_name:    opt(200),
  gst_address:            opt(500),

  // Contact
  phone:                  opt(15),
  alt_phone:              opt(15),
  email:                  z.string().email("Invalid email").optional().or(z.literal("")),
  website:                z.string().url("Invalid URL").optional().or(z.literal("")),

  // Address: AT / PO / PS / sub-division / district / PIN (+ street line)
  addr_village:           opt(100),
  post_office:            opt(100),
  police_station:         opt(100),
  sub_division:           opt(100),
  address:                opt(500),
  state:                  opt(50),
  district:               opt(60),
  pincode:                z.string().trim().regex(/^\d{6}$/, "PIN must be 6 digits").optional().or(z.literal("")),

  // Credit terms
  credit_limit:           z.number().min(0).default(0),
  credit_days:            z.number().int().min(0).max(365).default(0),
  payment_terms_text:     opt(200),

  // MFMS / FMS identifiers
  mfms_id:                z.string().trim().regex(/^\d{6,7}$/, "MFMS ID must be 6 or 7 digits").optional().or(z.literal("")),
  fms_dealer_id:          opt(50),
  fms_retailer_id:        opt(50),
});

export type PartyFormState = {
  success?: boolean;
  error?: string;
  fieldErrors?: Record<string, string[]>;
};

const TEXT_FIELDS = [
  "name", "proprietor_name", "code", "alias", "fert_authorization", "gstin", "pan", "state_code", "place_of_supply",
  "gst_concern_name", "gst_proprietor_name", "gst_address", "phone", "alt_phone", "email", "website", "addr_village",
  "post_office", "police_station", "sub_division", "address", "state", "district", "pincode", "payment_terms_text",
  "mfms_id", "fms_dealer_id", "fms_retailer_id",
] as const;
const FLAG_FIELDS = [
  "is_customer", "is_supplier", "is_cf_agent", "is_transporter", "is_wholesaler_licensed", "is_retailer_licensed", "is_institutional",
] as const;

type Parsed = { row: Record<string, unknown>; loaApplicable: boolean; loas: LoaInput[]; loaPending: boolean };

/** Reads and validates the whole party form (or CSV row), LOA block included. */
function readPartyForm(fd: FormData): { fieldErrors: Record<string, string[]> } | Parsed {
  const get = (k: string) => (fd.get(k) as string | null) ?? null;
  const raw: Record<string, unknown> = {
    party_type: get("party_type") || "CUSTOMER",
    gst_status: get("gst_status") || "UNREGISTERED",
    credit_limit: Number(get("credit_limit") || 0),
    credit_days: Number(get("credit_days") || 0),
  };
  for (const k of TEXT_FIELDS) raw[k] = (get(k) ?? "").trim();
  for (const k of FLAG_FIELDS) raw[k] = get(k) === "true";
  raw.gstin = String(raw.gstin).toUpperCase();
  raw.pan = String(raw.pan).toUpperCase();
  // PAN comes from the GSTIN (chars 3-12); the typed PAN is used only without a GSTIN
  const derived = panFromGstin(String(raw.gstin));
  if (derived) raw.pan = derived;

  const parsed = PartySchema.safeParse(raw);
  const loa = readLoas(get);
  // an LOA dealer whose LOA papers are still to come: saved without an LOA, so fertilizer stays blocked for it
  const loaPending = get("loa_pending") === "true" && loa.applicable && loa.loas.length === 0;
  if (loaPending) delete loa.errors.loa_applicable;
  const fieldErrors: Record<string, string[]> = { ...(parsed.success ? {} : parsed.error.flatten().fieldErrors), ...loa.errors };
  if (parsed.success && loa.loas.some((l) => l.type === "FERTILIZER") && !parsed.data.mfms_id) {
    fieldErrors.mfms_id = ["Enter the MFMS ID (6-7 digits) for a party with a fertilizer LOA"];
  }
  if (!parsed.success || Object.keys(fieldErrors).length) return { fieldErrors };

  const d = parsed.data;
  const nz = (v: string | undefined) => (v ? v : null);
  return {
    loaApplicable: loa.applicable,
    loas: loa.loas,
    loaPending,
    row: {
      name: d.name, proprietor_name: nz(d.proprietor_name), code: nz(d.code), alias: nz(d.alias),
      party_type: d.party_type,
      is_customer: d.is_customer, is_supplier: d.is_supplier, is_cf_agent: d.is_cf_agent, is_transporter: d.is_transporter,
      is_wholesaler_licensed: d.is_wholesaler_licensed, is_retailer_licensed: d.is_retailer_licensed, is_institutional: d.is_institutional,
      fert_authorization: d.fert_authorization,
      gstin: nz(d.gstin), gst_status: d.gst_status, pan: nz(d.pan), state_code: nz(d.state_code), place_of_supply: nz(d.place_of_supply),
      gst_concern_name: nz(d.gst_concern_name), gst_proprietor_name: nz(d.gst_proprietor_name), gst_address: nz(d.gst_address),
      phone: nz(d.phone), alt_phone: nz(d.alt_phone), email: nz(d.email), website: nz(d.website),
      addr_village: nz(d.addr_village), post_office: nz(d.post_office), police_station: nz(d.police_station),
      sub_division: nz(d.sub_division), address: nz(d.address), state: nz(d.state), district: nz(d.district), pincode: nz(d.pincode),
      credit_limit: d.credit_limit, credit_days: d.credit_days, payment_terms_text: nz(d.payment_terms_text),
      mfms_id: nz(d.mfms_id), fms_dealer_id: nz(d.fms_dealer_id), fms_retailer_id: nz(d.fms_retailer_id),
      loa_applicable: loa.applicable,
    },
  };
}

async function saveLoas(partyId: string, p: Parsed) {
  if (p.loaPending) return;
  const supabase = createClient();
  const { error } = await supabase.rpc("save_party_loas", { p_party: partyId, p_applicable: p.loaApplicable, p_loas: p.loas });
  if (error) throw new Error(error.message);
}

// ─── Add Party ────────────────────────────────────────────────
export async function addParty(
  _prev: PartyFormState,
  formData: FormData
): Promise<PartyFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const p = readPartyForm(formData);
    if ("fieldErrors" in p) return { fieldErrors: p.fieldErrors, error: firstError(p.fieldErrors) };

    const data = { ...p.row, tenant_id: ctx.tenantId, organisation_id: ctx.organisationId, created_by: ctx.userId };
    const { data: inserted, error } = await supabase.from("parties").insert([data]).select("id").single();
    if (error) throw new Error(error.message);

    try { await saveLoas(inserted.id, p); }
    catch (e) {
      revalidatePath("/master-data/parties");
      return { error: `Party saved, but its LOA details were not: ${e instanceof Error ? e.message : e}. Edit the party to add them.` };
    }

    await writeAuditLog({ ctx, action: "INSERT", tableName: "parties", recordId: inserted?.id, newValues: { ...data, loas: p.loas } });
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to add party.") };
  }
}

// ─── Update Party ─────────────────────────────────────────────
export async function updateParty(
  id: string,
  _prev: PartyFormState,
  formData: FormData
): Promise<PartyFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const p = readPartyForm(formData);
    if ("fieldErrors" in p) return { fieldErrors: p.fieldErrors, error: firstError(p.fieldErrors) };

    if (p.loaPending) {
      const { count, error } = await supabase.from("licences").select("id", { count: "exact", head: true })
        .eq("party_id", id).eq("tenant_id", ctx.tenantId).eq("is_loa", true).eq("is_active", true);
      if (error) throw new Error(error.message);
      if (count) return { error: "This party already has an LOA on file: reload the page and edit it again" };
    }

    const data = { ...p.row, updated_by: ctx.userId, updated_at: new Date().toISOString() };
    const { error } = await supabase.from("parties").update(data).eq("id", id).eq("tenant_id", ctx.tenantId);
    if (error) throw new Error(error.message);
    await saveLoas(id, p);

    await writeAuditLog({ ctx, action: "UPDATE", tableName: "parties", recordId: id, newValues: { ...data, loas: p.loas } });
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to update party.") };
  }
}

function firstError(fe: Record<string, string[]>): string {
  const [k, v] = Object.entries(fe)[0] ?? [];
  return k ? `${k}: ${v?.[0] ?? "invalid"}` : "Check the form";
}

// ─── Archive Party ────────────────────────────────────────────
export async function archiveParty(id: string): Promise<PartyFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const { error } = await supabase
      .from("parties")
      .update({ is_active: false, archived_at: new Date().toISOString(), updated_by: ctx.userId })
      .eq("id", id).eq("tenant_id", ctx.tenantId);

    if (error) throw new Error(error.message);

    await writeAuditLog({ ctx, action: "ARCHIVE", tableName: "parties", recordId: id });
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to archive party.") };
  }
}

// ─── Restore Party ────────────────────────────────────────────
export async function restoreParty(id: string): Promise<PartyFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const { error } = await supabase
      .from("parties")
      .update({ is_active: true, archived_at: null, updated_by: ctx.userId })
      .eq("id", id).eq("tenant_id", ctx.tenantId);

    if (error) throw new Error(error.message);

    await writeAuditLog({ ctx, action: "RESTORE", tableName: "parties", recordId: id });
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to restore party.") };
  }
}

// ─── Get Parties ──────────────────────────────────────────────
export type PartyLoa = {
  id: string; licence_type: "FERTILIZER" | "PESTICIDE" | "SEED"; licence_number: string;
  valid_from: string | null; valid_to: string | null; renewal_date: string | null;
  verification_status: string | null; status: string | null; is_loa: boolean; is_active: boolean;
};
export type PartyRecord = {
  id: string; name: string; display_name: string | null; proprietor_name: string | null; code: string | null; alias: string | null;
  party_type: string; is_customer: boolean; is_supplier: boolean; is_cf_agent: boolean; is_transporter: boolean;
  is_wholesaler_licensed: boolean; is_retailer_licensed: boolean; fert_authorization: string | null;
  gstin: string | null; gst_status: string; pan: string | null; state_code: string | null; place_of_supply: string | null;
  gst_concern_name: string | null; gst_proprietor_name: string | null; gst_address: string | null;
  phone: string | null; alt_phone: string | null; email: string | null; website: string | null;
  addr_village: string | null; post_office: string | null; police_station: string | null; sub_division: string | null;
  address: string | null; state: string | null; district: string | null; pincode: string | null;
  credit_limit: number; credit_days: number; payment_terms_text: string | null;
  mfms_id: string | null; fms_dealer_id: string | null; fms_retailer_id: string | null;
  loa_applicable: boolean; is_active: boolean; created_at: string;
  loas: PartyLoa[];
};

export async function getParties(includeArchived = false): Promise<PartyRecord[]> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    let query = supabase
      .from("parties")
      .select("id,name,display_name,proprietor_name,code,alias,party_type,is_customer,is_supplier,is_cf_agent,is_transporter,is_wholesaler_licensed,is_retailer_licensed,fert_authorization,gstin,gst_status,pan,state_code,place_of_supply,gst_concern_name,gst_proprietor_name,gst_address,phone,alt_phone,email,website,addr_village,post_office,police_station,sub_division,address,state,district,pincode,credit_limit,credit_days,payment_terms_text,mfms_id,fms_dealer_id,fms_retailer_id,loa_applicable,is_active,created_at," +
        "licences!licences_party_id_fkey(id,licence_type,licence_number,valid_from,valid_to,renewal_date,verification_status,status,is_loa,is_active)")
      .eq("tenant_id", ctx.tenantId)
      .order("display_name", { ascending: true });

    if (!includeArchived) query = query.eq("is_active", true);

    const { data, error } = await query;
    if (error) throw new Error(error.message);
    // only the active LOAs travel with the party (other licences stay on the Licences screen)
    const rows = (data ?? []) as unknown as (Record<string, unknown> & { licences?: PartyLoa[] })[];
    return rows.map(({ licences, ...p }) => ({
      ...p,
      loas: (licences ?? []).filter((l) => l.is_loa && l.is_active),
    })) as unknown as PartyRecord[];
  } catch (err) {
    // an empty list here would read as "no parties yet"
    console.error("[parties] getParties error:", err);
    throw new Error(dbErrorMessage(err, "Could not load the parties."));
  }
}
