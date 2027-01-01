"use server";

import { partyFilters, type PartyList } from "@/lib/party-list";
import { VOUCHER_PAGE_SIZE, type RawFilters } from "@/lib/voucher-list";
import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext, writeAuditLog } from "./context";
import { panFromGstin, readLoas, readSimpleParty, type LoaInput, type LoaLevel } from "@/lib/party-master";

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
  is_distributor:         z.boolean().default(false),

  // Fertilizer authorization (Phase A). Blank = not yet classified.
  fert_authorization:     z.preprocess(
    (v) => (v === "" || v === undefined || v === null ? null : v),
    z.enum(["WHOLESALER", "RETAILER", "WHOLESALE_RETAIL", "FARMER", "COOPERATIVE", "FPO", "INSTITUTIONAL"]).nullable(),
  ),

  // A supplier is a company or another wholesaler (purchase analytics, 098). Blank = not marked.
  supplier_kind:          z.enum(["COMPANY", "WHOLESALER"]).optional().or(z.literal("")),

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
  phone_contact:          opt(80),
  alt_phone_contact:      opt(80),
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
  place_of_business:      opt(150),

  // How a party without an LOA was verified
  verification_mode:      z.enum(["LOA", "TRADE_LICENCE_PAN", "AADHAAR_PAN"]).optional().or(z.literal("")),
  trade_licence_no:       opt(60),

  // Credit terms
  credit_limit:           z.number().min(0).default(0),
  credit_days:            z.number().int().min(0).max(365).default(0),
  credit_cash_only:       z.boolean().default(false),
  payment_terms_text:     opt(200),

  // MFMS / FMS identifiers
  mfms_id:                z.string().trim().regex(/^\d{6,7}$/, "MFMS ID must be 6 or 7 digits").optional().or(z.literal("")),
  mfms_id_retail:         z.string().trim().regex(/^\d{6,7}$/, "Retail MFMS ID must be 6 or 7 digits").optional().or(z.literal("")),
  fms_dealer_id:          opt(50),
  fms_retailer_id:        opt(50),
});

export type PartyFormState = {
  success?: boolean;
  error?: string;
  /** the party is in the list although its LOAs failed: saving the same form again corrects that party */
  savedId?: string;
  /** saved, but something still needs attention (e.g. not approved because details are missing) */
  warning?: string;
  fieldErrors?: Record<string, string[]>;
};

const TEXT_FIELDS = [
  "name", "proprietor_name", "code", "alias", "fert_authorization", "gstin", "pan", "state_code", "place_of_supply",
  "gst_concern_name", "gst_proprietor_name", "gst_address", "phone", "alt_phone", "email", "website", "addr_village",
  "post_office", "police_station", "sub_division", "address", "state", "district", "pincode", "payment_terms_text",
  "mfms_id", "mfms_id_retail", "fms_dealer_id", "fms_retailer_id", "place_of_business", "phone_contact", "alt_phone_contact", "verification_mode",
  "trade_licence_no", "supplier_kind",
] as const;
const FLAG_FIELDS = [
  "is_customer", "is_supplier", "is_cf_agent", "is_transporter", "is_wholesaler_licensed", "is_retailer_licensed", "is_institutional", "is_distributor", "credit_cash_only",
] as const;

type Parsed = { row: Record<string, unknown>; loaApplicable: boolean; loas: LoaInput[]; loaPending: boolean };

/** Reads and validates the whole party form (or CSV row), LOA block included. */
function readPartyForm(fd: FormData): { fieldErrors: Record<string, string[]> } | Parsed {
  const field = (k: string) => (fd.get(k) as string | null) ?? null;
  // the form asks once what the party is; a CSV file gives the columns themselves
  const simple = readSimpleParty(field);
  const get = (k: string) => simple?.values[k] ?? field(k);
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
  raw.verification_mode = String(raw.verification_mode).toUpperCase();
  // PAN comes from the GSTIN (chars 3-12); the typed PAN is used only without a GSTIN
  const derived = panFromGstin(String(raw.gstin));
  if (derived) raw.pan = derived;

  const parsed = PartySchema.safeParse(raw);
  const loa = readLoas(get);
  // an LOA dealer whose LOA papers are still to come: saved without an LOA, so fertilizer stays blocked for it
  const loaPending = get("loa_pending") === "true" && loa.applicable && loa.loas.length === 0;
  if (loaPending) delete loa.errors.loa_applicable;
  const fieldErrors: Record<string, string[]> = { ...(parsed.success ? {} : parsed.error.flatten().fieldErrors), ...loa.errors, ...simple?.errors };
  if (parsed.success && !simple) {
    const levels = loa.loas.filter((l) => l.type === "FERTILIZER");
    if (levels.length && !parsed.data.mfms_id) fieldErrors.mfms_id = ["Enter the FMS (MFMS) ID, 6 or 7 digits: a party with a fertilizer licence needs it"];
    else if (levels.length > 1 && (!parsed.data.mfms_id_retail || parsed.data.mfms_id_retail === parsed.data.mfms_id)) {
      fieldErrors.mfms_id_retail = ["Enter the retail FMS ID too (mfms_id_retail): wholesale and retail have separate IDs"];
    }
  }
  if (parsed.success && parsed.data.is_distributor && !["WHOLESALER", "WHOLESALE_RETAIL"].includes(parsed.data.fert_authorization ?? "")) {
    fieldErrors.fert_authorization = ["A distributor is a wholesaler: give WHOLESALER or WHOLESALE_RETAIL"];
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
      is_distributor: d.is_distributor,
      fert_authorization: d.fert_authorization, supplier_kind: d.is_supplier ? nz(d.supplier_kind) : null,
      gstin: nz(d.gstin), gst_status: d.gst_status, pan: nz(d.pan), state_code: nz(d.state_code), place_of_supply: nz(d.place_of_supply),
      gst_concern_name: nz(d.gst_concern_name), gst_proprietor_name: nz(d.gst_proprietor_name), gst_address: nz(d.gst_address),
      phone: nz(d.phone), alt_phone: nz(d.alt_phone), email: nz(d.email), website: nz(d.website),
      addr_village: nz(d.addr_village), post_office: nz(d.post_office), police_station: nz(d.police_station),
      sub_division: nz(d.sub_division), address: nz(d.address), state: nz(d.state), district: nz(d.district), pincode: nz(d.pincode),
      credit_limit: d.credit_limit, credit_days: d.credit_days, credit_cash_only: d.credit_cash_only, payment_terms_text: nz(d.payment_terms_text),
      mfms_id: nz(d.mfms_id), mfms_id_retail: nz(d.mfms_id_retail), fms_dealer_id: nz(d.fms_dealer_id), fms_retailer_id: nz(d.fms_retailer_id),
      loa_applicable: loa.applicable,
      place_of_business: nz(d.place_of_business), phone_contact: nz(d.phone_contact), alt_phone_contact: nz(d.alt_phone_contact),
      verification_mode: nz(d.verification_mode), trade_licence_no: nz(d.trade_licence_no),
    },
  };
}

async function saveLoas(partyId: string, p: Parsed) {
  if (p.loaPending) return;
  const supabase = createClient();
  const { error } = await supabase.rpc("save_party_loas", { p_party: partyId, p_applicable: p.loaApplicable, p_loas: p.loas });
  if (error) throw new Error(error.message);
}

/** An admin may approve in the same step (form tick "approve_now"); what is missing comes back as a warning. */
async function approveOnSave(partyId: string, fd: FormData): Promise<string | undefined> {
  if (fd.get("approve_now") !== "true") return undefined;
  const r = await approveParties([partyId], String(fd.get("approval_note") ?? ""));
  if (!r.success) return `Saved, but not approved: ${r.error}`;
  return r.skipped.length ? `Saved, still waiting for approval. Missing or to check: ${r.skipped[0].issues.join(", ")}` : undefined;
}

// ─── Approval (migration 076) ─────────────────────────────────
export type ApprovalResult =
  | { success: true; approved: number; skipped: { id: string; name: string; issues: string[] }[] }
  | { success: false; error: string };

/** Approves complete parties; with a note (10+ characters) also those with something missing. Admins only (checked in the database). */
export async function approveParties(ids: string[], note: string): Promise<ApprovalResult> {
  try {
    if (!z.array(z.string().uuid()).min(1).max(1000).safeParse(ids).success) return { success: false, error: "Choose the parties to approve" };
    const ctx = await getUserContext();
    const { data, error } = await createClient().rpc("approve_parties", { p_ids: ids, p_note: note.trim() || null });
    if (error) throw new Error(error.message);
    const r = data as { approved: number; skipped: { id: string; name: string; issues: string[] }[] };
    await writeAuditLog({ ctx, action: "APPROVE", tableName: "parties", recordId: ids.length === 1 ? ids[0] : undefined,
                          newValues: { approved: r.approved, skipped: r.skipped.length }, reason: note.trim() || undefined });
    revalidatePath("/master-data/parties");
    return { success: true, ...r };
  } catch (err: unknown) {
    return { success: false, error: dbErrorMessage(err, "Could not approve.") };
  }
}

export async function rejectParty(id: string, reason: string): Promise<PartyFormState> {
  try {
    const ctx = await getUserContext();
    const { error } = await createClient().rpc("reject_party", { p_party: id, p_reason: reason });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "REJECT", tableName: "parties", recordId: id, reason });
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Could not reject the party.") };
  }
}

export type PartyChange = { id: string; changes: Record<string, [unknown, unknown]>; note: string | null; changed_at: string; user_name: string | null };

export async function getPartyHistory(partyId: string): Promise<PartyChange[]> {
  if (!z.string().uuid().safeParse(partyId).success) throw new Error("Party not found");
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("party_change_log").select("id,changes,note,changed_at,changed_by")
    .eq("tenant_id", ctx.tenantId).eq("party_id", partyId).order("changed_at", { ascending: false }).limit(200);
  if (error) throw new Error(dbErrorMessage(error, "Could not load the history."));
  const ids = Array.from(new Set((data ?? []).map((r) => r.changed_by as string | null).filter((x): x is string => !!x)));
  const { data: users } = ids.length ? await supabase.from("user_profiles").select("id,full_name").in("id", ids) : { data: [] };
  const names = new Map((users ?? []).map((u) => [u.id as string, u.full_name as string | null]));
  return (data ?? []).map((r) => ({ id: r.id, changes: r.changes, note: r.note, changed_at: r.changed_at,
                                    user_name: r.changed_by ? names.get(r.changed_by) ?? null : null }));
}

// ─── Add Party ────────────────────────────────────────────────
export async function addParty(
  prev: PartyFormState,
  formData: FormData
): Promise<PartyFormState> {
  if (prev.savedId) {
    const r = await updateParty(prev.savedId, {}, formData);
    return r.success ? r : { ...r, savedId: prev.savedId };
  }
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
      return { savedId: inserted.id, error: `Party saved, but its licence details were not: ${e instanceof Error ? e.message : e}. Edit the party to add them.` };
    }

    await writeAuditLog({ ctx, action: "INSERT", tableName: "parties", recordId: inserted?.id, newValues: { ...data, loas: p.loas } });
    const warning = await approveOnSave(inserted.id, formData);
    revalidatePath("/master-data/parties");
    return { success: true, warning };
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
      if (count) return { error: "This party has a licence number on file. Keep the number, or choose one of the No licence answers" };
    }

    const data = { ...p.row, updated_by: ctx.userId, updated_at: new Date().toISOString() };
    const { error } = await supabase.from("parties").update(data).eq("id", id).eq("tenant_id", ctx.tenantId);
    if (error) throw new Error(error.message);
    await saveLoas(id, p);

    await writeAuditLog({ ctx, action: "UPDATE", tableName: "parties", recordId: id, newValues: { ...data, loas: p.loas } });
    const warning = await approveOnSave(id, formData);
    revalidatePath("/master-data/parties");
    return { success: true, warning };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to update party.") };
  }
}

function firstError(fe: Record<string, string[]>): string {
  const [k, v] = Object.entries(fe)[0] ?? [];
  const m = v?.[0] ?? "Not valid";
  // our own messages are sentences; zod's standard ones need the name of the field
  return k ? (/^(String|Number|Expected|Required|Invalid (input|enum))/.test(m) ? `${k.replace(/_/g, " ")}: ${m}` : m) : "Check the form";
}

// ─── Get Parties ──────────────────────────────────────────────
export type PartyLoa = {
  id: string; licence_type: "FERTILIZER" | "PESTICIDE" | "SEED"; licence_number: string;
  valid_from: string | null; valid_to: string | null; renewal_date: string | null;
  /** fertilizer only (090) */
  loa_level: LoaLevel | null;
  verification_status: string | null; status: string | null; is_loa: boolean; is_active: boolean;
};
export type PartyRecord = {
  id: string; name: string; display_name: string | null; proprietor_name: string | null; code: string | null; alias: string | null;
  party_type: string; is_customer: boolean; is_supplier: boolean; is_cf_agent: boolean; is_transporter: boolean;
  is_wholesaler_licensed: boolean; is_retailer_licensed: boolean; is_distributor: boolean; fert_authorization: string | null; supplier_kind: string | null;
  gstin: string | null; gst_status: string; pan: string | null; state_code: string | null; place_of_supply: string | null;
  gst_concern_name: string | null; gst_proprietor_name: string | null; gst_address: string | null;
  phone: string | null; alt_phone: string | null; email: string | null; website: string | null;
  addr_village: string | null; post_office: string | null; police_station: string | null; sub_division: string | null;
  address: string | null; state: string | null; district: string | null; pincode: string | null;
  credit_limit: number; credit_days: number; credit_cash_only: boolean; payment_terms_text: string | null;
  mfms_id: string | null; mfms_id_retail: string | null; fms_dealer_id: string | null; fms_retailer_id: string | null;
  loa_applicable: boolean; is_active: boolean; created_at: string;
  place_of_business: string | null; phone_contact: string | null; alt_phone_contact: string | null; gst_name: string | null;
  verification_mode: string | null; trade_licence_no: string | null;
  approval_status: "PENDING" | "APPROVED" | "REJECTED"; approval_note: string | null; approved_at: string | null;
  /** what is still missing or to check, for a party that is not approved */
  issues: string[];
  loas: PartyLoa[];
};

/** One page of the Parties list (migration 103). */
export async function getPartyList(raw: RawFilters = {}): Promise<PartyList> {
  const f = partyFilters(raw);
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_parties", {
    p_archived: f.archived, p_approval: f.approval === "ALL" ? null : f.approval, p_district: f.district || null, p_sub_division: f.sub || null,
    p_q: f.q || null, p_page: f.page, p_size: VOUCHER_PAGE_SIZE,
  });
  if (error) throw new Error(dbErrorMessage(error, "Could not load the parties."));
  const { page, ...list } = data as Omit<PartyList, "filters"> & { page: number };
  return { ...list, filters: { ...f, page } };
}

export type PartyName = { id: string; name: string; display_name: string | null; party_type: string; is_customer: boolean; loa_applicable: boolean };
/** Active parties for a picker: names only, without the approval checks. */
export async function getPartyNames(): Promise<PartyName[]> {
  const ctx = await getUserContext();
  const { data, error } = await createClient().from("parties").select("id, name, display_name, party_type, is_customer, loa_applicable")
    .eq("tenant_id", ctx.tenantId).eq("is_active", true).order("display_name", { ascending: true }).order("id");
  if (error) throw new Error(dbErrorMessage(error, "Could not load the parties."));
  return data ?? [];
}

/** Every party with its LOAs and what is missing. For a screen use getPartyList or getPartyNames. */
export async function getParties(includeArchived = false): Promise<PartyRecord[]> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    let query = supabase
      .from("parties")
      .select("id,name,display_name,proprietor_name,code,alias,party_type,is_customer,is_supplier,is_cf_agent,is_transporter,is_wholesaler_licensed,is_retailer_licensed,is_distributor,fert_authorization,supplier_kind,gstin,gst_status,pan,state_code,place_of_supply,gst_concern_name,gst_proprietor_name,gst_address,phone,alt_phone,email,website,addr_village,post_office,police_station,sub_division,address,state,district,pincode,credit_limit,credit_days,credit_cash_only,payment_terms_text,mfms_id,mfms_id_retail,fms_dealer_id,fms_retailer_id,loa_applicable,is_active,created_at,place_of_business,phone_contact,alt_phone_contact,gst_name,verification_mode,trade_licence_no,approval_status,approval_note,approved_at," +
        "licences!licences_party_id_fkey(id,licence_type,licence_number,valid_from,valid_to,renewal_date,loa_level,verification_status,status,is_loa,is_active)")
      .eq("tenant_id", ctx.tenantId)
      .order("display_name", { ascending: true });

    if (!includeArchived) query = query.eq("is_active", true);

    const [{ data, error }, { data: approvals, error: aErr }] = await Promise.all([query, supabase.rpc("rpt_party_approvals")]);
    if (error) throw new Error(error.message);
    if (aErr) throw new Error(aErr.message);
    const issues = new Map(((approvals ?? []) as { party_id: string; issues: string[] }[]).map((a) => [a.party_id, a.issues]));
    // only the active LOAs travel with the party (other licences stay on the Licences screen)
    const rows = (data ?? []) as unknown as (Record<string, unknown> & { licences?: PartyLoa[] })[];
    return rows.map(({ licences, ...p }) => ({
      ...p,
      issues: issues.get(p.id as string) ?? [],
      loas: (licences ?? []).filter((l) => l.is_loa && l.is_active),
    })) as unknown as PartyRecord[];
  } catch (err) {
    // an empty list here would read as "no parties yet"
    console.error("[parties] getParties error:", err);
    throw new Error(dbErrorMessage(err, "Could not load the parties."));
  }
}
