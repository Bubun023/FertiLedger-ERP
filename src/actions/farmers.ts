"use server";
// Farmer master + KYC privacy (Phase E, migration 062).
// Ordinary fields are written to `farmers` directly (RLS + column grants + farmer_kyc permissions).
// Aadhaar / PAN never go to the database in plain form: the full number is encrypted HERE (lib/kyc-crypto, key in
// KYC_ENCRYPTION_KEY) and stored through set_farmer_kyc; showing it again goes through reveal_farmer_kyc (needs
// farmer_kyc_sensitive.read and a purpose, logged). Consent, export and retention are database functions too.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { farmerFilters, type FarmerFilters, type FarmerList, type FarmerRecord } from "@/lib/farmer-list";
import { VOUCHER_PAGE_SIZE, type RawFilters } from "@/lib/voucher-list";
import { dbErrorMessage } from "@/lib/db-error";
import { istToday } from "@/lib/daily-work";
import { getUserContext, writeAuditLog } from "./context";
import { flushKycDocumentRemovals } from "./farmer-documents";
import {
  aadhaarError, decryptKyc, encryptKyc, kycFingerprint, kycKey, KycKeyError, maskPan, normaliseAadhaar, normalisePan, panError,
} from "@/lib/kyc-crypto";

type Result<T = object> = ({ success: true } & T) | { success: false; error: string };
const fail = (e: unknown, fallback: string) => ({ success: false as const, error: e instanceof Error ? e.message : fallback });
const opt = (max: number) => z.string().trim().max(max).optional().or(z.literal(""));

// ─── Zod Schema ───────────────────────────────────────────────
const FarmerSchema = z.object({
  first_name:             z.string().trim().min(1, "First name is required").max(100),
  last_name:              opt(100),
  father_spouse_name:     opt(100),
  phone:                  z.string().regex(/^[6-9]\d{9}$/, "Valid 10-digit mobile required").optional().or(z.literal("")),
  alt_phone:              z.string().regex(/^[6-9]\d{9}$/, "Valid 10-digit mobile required").optional().or(z.literal("")),
  village:                opt(100),
  gram_panchayat:         opt(100),
  block_name:             opt(100),
  district:               opt(100),
  state:                  opt(50),
  pin:                    z.string().regex(/^\d{6}$/, "PIN must be 6 digits").optional().or(z.literal("")),
  farmer_registration_no: opt(50),
  land_category:          z.enum(["OWNER","TENANT","SHARECROPPER","OTHER"]).default("OWNER"),
  cultivated_area_acres:  z.number().min(0).max(9999).optional().nullable(),
  primary_crop:           opt(100),
  primary_season:         opt(50),
  land_record_ref:        opt(100),
  kisan_credit_card_ref:  opt(100),
  fpo_membership_no:      opt(50),
  preferred_retailer_id:  z.string().uuid().optional().or(z.literal("")),
  kyc_status:             z.enum(["NOT_COLLECTED","PARTIAL","COMPLETE","VERIFIED"]).default("NOT_COLLECTED"),
  // migration 071: PO / PS, and Independent vs Linked (to a non-LOA retailer)
  post_office:            opt(100),
  police_station:         opt(100),
  farmer_type:            z.enum(["INDEPENDENT", "LINKED"]).default("INDEPENDENT"),
  linked_retailer_id:     z.string().uuid("Pick the retailer").optional().or(z.literal("")),
}).superRefine((d, ctx) => {
  if (d.farmer_type === "LINKED" && !d.linked_retailer_id) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ["linked_retailer_id"], message: "A linked farmer needs the retailer it is linked to" });
  }
});

// KYC part of the form: optional; the full numbers are never sent back to the browser.
const KycSchema = z.object({
  aadhaar_full:     z.string().optional().or(z.literal("")),
  aadhaar_last4:    z.string().regex(/^\d{4}$/, "Enter exactly 4 digits").optional().or(z.literal("")),
  aadhaar_ref:      opt(100),
  aadhaar_purpose:  opt(200),
  pan_full:         z.string().optional().or(z.literal("")),
  pan_purpose:      opt(200),
  consent_mode:     z.enum(["WRITTEN", "DIGITAL", "THUMB_IMPRESSION"]).optional().or(z.literal("")),
  consent_date:     z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional().or(z.literal("")),
  consent_doc_ref:  opt(100),
});

export type FarmerFormState = {
  success?: boolean;
  error?: string;
  /** the farmer is in the list although something else failed: saving the same form again corrects that farmer */
  savedId?: string;
  fieldErrors?: Record<string, string[]>;
};

const s = (fd: FormData, k: string) => ((fd.get(k) as string | null) ?? "").trim();

function readForm(fd: FormData, linkedRetailerId: string) {
  const type = s(fd, "farmer_type").toUpperCase() || (linkedRetailerId ? "LINKED" : "INDEPENDENT");
  const farmer = FarmerSchema.safeParse({
    first_name: s(fd, "first_name"), last_name: s(fd, "last_name"), father_spouse_name: s(fd, "father_spouse_name"),
    phone: s(fd, "phone"), alt_phone: s(fd, "alt_phone"), village: s(fd, "village"), gram_panchayat: s(fd, "gram_panchayat"),
    block_name: s(fd, "block_name"), district: s(fd, "district"), state: s(fd, "state"), pin: s(fd, "pin"),
    farmer_registration_no: s(fd, "farmer_registration_no"), land_category: s(fd, "land_category") || "OWNER",
    cultivated_area_acres: s(fd, "cultivated_area_acres") ? Number(s(fd, "cultivated_area_acres")) : null,
    primary_crop: s(fd, "primary_crop"), primary_season: s(fd, "primary_season"), land_record_ref: s(fd, "land_record_ref"),
    kisan_credit_card_ref: s(fd, "kisan_credit_card_ref"), fpo_membership_no: s(fd, "fpo_membership_no"),
    preferred_retailer_id: s(fd, "preferred_retailer_id"), kyc_status: s(fd, "kyc_status") || "NOT_COLLECTED",
    post_office: s(fd, "post_office"), police_station: s(fd, "police_station"),
    farmer_type: type, linked_retailer_id: type === "LINKED" ? linkedRetailerId : "",
  });
  const kyc = KycSchema.safeParse({
    aadhaar_full: s(fd, "aadhaar_full"), aadhaar_last4: s(fd, "aadhaar_last4"), aadhaar_ref: s(fd, "aadhaar_ref"),
    aadhaar_purpose: s(fd, "aadhaar_purpose"), pan_full: s(fd, "pan_full"), pan_purpose: s(fd, "pan_purpose"),
    consent_mode: s(fd, "consent_mode"), consent_date: s(fd, "consent_date"), consent_doc_ref: s(fd, "consent_doc_ref"),
  });
  return { farmer, kyc };
}

function farmerRow(d: z.infer<typeof FarmerSchema>, fd: FormData) {
  return {
    // the form no longer shows "Preferred retailer" (replaced by the linked retailer): keep the stored value
    ...(fd.has("preferred_retailer_id") ? { preferred_retailer_id: d.preferred_retailer_id || null } : {}),
    post_office: d.post_office || null, police_station: d.police_station || null,
    farmer_type: d.farmer_type, linked_retailer_id: d.farmer_type === "LINKED" ? d.linked_retailer_id || null : null,
    first_name: d.first_name, last_name: d.last_name || "", father_spouse_name: d.father_spouse_name || null,
    phone: d.phone || null, alt_phone: d.alt_phone || null, village: d.village || null, gram_panchayat: d.gram_panchayat || null,
    block_name: d.block_name || null, district: d.district || null, state: d.state || null, pin: d.pin || null,
    farmer_registration_no: d.farmer_registration_no || null, land_category: d.land_category,
    cultivated_area_acres: d.cultivated_area_acres ?? null, land_area_acres: d.cultivated_area_acres ?? null,
    primary_crop: d.primary_crop || null, primary_season: d.primary_season || null, land_record_ref: d.land_record_ref || null,
    kisan_credit_card_ref: d.kisan_credit_card_ref || null, fpo_membership_no: d.fpo_membership_no || null,
    kyc_status: d.kyc_status,
  };
}

/** Validates the identity part and encrypts full numbers. Done BEFORE anything is saved. */
function prepareKyc(k: z.infer<typeof KycSchema>, tenantId: string, consentOnFile: boolean):
  { error: string; field?: string } | { rpc: Record<string, string | null> | null; consent: { mode: string; date: string; doc: string } | null } {
  const aadhaar = k.aadhaar_full ? normaliseAadhaar(k.aadhaar_full) : "";
  const pan = k.pan_full ? normalisePan(k.pan_full) : "";
  if (aadhaar) { const e = aadhaarError(aadhaar); if (e) return { error: e, field: "aadhaar_full" }; }
  if (pan) { const e = panError(pan); if (e) return { error: e, field: "pan_full" }; }
  if (aadhaar && (k.aadhaar_purpose ?? "").length < 5) return { error: "Say why the full Aadhaar is needed (e.g. DBT subsidy sale)", field: "aadhaar_purpose" };
  if (pan && (k.pan_purpose ?? "").length < 5) return { error: "Say why the PAN is needed", field: "pan_purpose" };
  // the consent: complete or not at all, and needed for a full number unless it is on file (the database insists on it too)
  if (k.consent_mode || k.consent_date || k.consent_doc_ref || ((aadhaar || pan) && !consentOnFile)) {
    if (!k.consent_mode) return { error: "Choose how the farmer gave the consent", field: "consent_mode" };
    if (!k.consent_date) return { error: "Enter the date of the farmer's consent", field: "consent_date" };
    if (k.consent_date > istToday()) return { error: "The consent date cannot be in the future", field: "consent_date" };
    if (!k.consent_doc_ref) return { error: "Enter the number of the signed consent form", field: "consent_doc_ref" };
  }
  const consent = k.consent_mode && k.consent_date ? { mode: k.consent_mode, date: k.consent_date, doc: k.consent_doc_ref ?? "" } : null;

  let rpc: Record<string, string | null> | null = null;
  if (aadhaar || pan || k.aadhaar_last4 || k.aadhaar_ref) {
    let key: Buffer | null = null;
    if (aadhaar || pan) {
      try { key = kycKey(); } catch (e) { return { error: e instanceof KycKeyError ? e.message : "KYC encryption is not available" }; }
    }
    rpc = {
      p_aadhaar_last4: aadhaar ? aadhaar.slice(-4) : (k.aadhaar_last4 || null),
      p_aadhaar_cipher: aadhaar && key ? encryptKyc(aadhaar, key) : null,
      p_aadhaar_hash: aadhaar && key ? kycFingerprint("AADHAAR", tenantId, aadhaar, key) : null,
      p_aadhaar_ref: k.aadhaar_ref ? k.aadhaar_ref : null,
      p_aadhaar_purpose: aadhaar ? (k.aadhaar_purpose ?? null) : null,
      p_pan_masked: pan ? maskPan(pan) : null,
      p_pan_cipher: pan && key ? encryptKyc(pan, key) : null,
      p_pan_hash: pan && key ? kycFingerprint("PAN", tenantId, pan, key) : null,
      p_pan_purpose: pan ? (k.pan_purpose ?? null) : null,
    };
  }
  return { rpc, consent };
}

async function applyKyc(farmerId: string, prep: { rpc: Record<string, string | null> | null; consent: { mode: string; date: string; doc: string } | null }) {
  const supabase = createClient();
  if (prep.consent) {
    const { error } = await supabase.rpc("record_farmer_consent", {
      p_farmer: farmerId, p_purpose: "KYC_IDENTITY", p_mode: prep.consent.mode, p_date: prep.consent.date,
      p_notice_version: null, p_document_ref: prep.consent.doc || null,
    });
    if (error) throw new Error(error.message);
  }
  if (prep.rpc) {
    const { error } = await supabase.rpc("set_farmer_kyc", { p_farmer: farmerId, ...prep.rpc });
    if (error) throw new Error(error.message);
  }
}

/**
 * The linked retailer: the picker sends linked_retailer_id; a CSV import may send linked_retailer_code instead
 * (the party's code, or its exact concern / display name). The database checks the party is an active, non-LOA customer.
 */
async function resolveLinkedRetailer(fd: FormData, tenantId: string): Promise<{ id: string } | { error: string }> {
  const id = s(fd, "linked_retailer_id");
  const code = s(fd, "linked_retailer_code");
  if (id || !code) return { id };
  const supabase = createClient();
  const { data, error } = await supabase.from("parties").select("id,code,name,display_name")
    .eq("tenant_id", tenantId).eq("is_active", true)
    .or(`code.eq.${JSON.stringify(code)},name.eq.${JSON.stringify(code)},display_name.eq.${JSON.stringify(code)}`);
  if (error) return { error: error.message };
  const hits = data ?? [];
  const byCode = hits.filter((p) => p.code === code);
  const pick = byCode.length ? byCode : hits;
  if (pick.length === 0) return { error: `No active party with code or name "${code}"` };
  if (pick.length > 1) return { error: `More than one party matches "${code}": use the party code` };
  return { id: pick[0].id };
}

// ─── Generate Farmer Code ─────────────────────────────────────
async function generateFarmerCode(orgId: string, tenantId: string): Promise<string> {
  try {
    const supabase = createClient();
    const { count } = await supabase
      .from("farmers")
      .select("id", { count: "exact", head: true })
      .eq("organisation_id", orgId)
      .eq("tenant_id", tenantId);
    const n = (count ?? 0) + 1;
    return `FRM-${String(n).padStart(6, "0")}`;
  } catch {
    return `FRM-${Date.now()}`;
  }
}

// ─── Add Farmer ───────────────────────────────────────────────
export async function addFarmer(prev: FarmerFormState, formData: FormData): Promise<FarmerFormState> {
  if (prev.savedId) {
    const r = await updateFarmer(prev.savedId, {}, formData);
    return r.success ? r : { ...r, savedId: prev.savedId };
  }
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const link = await resolveLinkedRetailer(formData, ctx.tenantId);
    if ("error" in link) return { fieldErrors: { linked_retailer_code: [link.error] }, error: link.error };
    const { farmer, kyc } = readForm(formData, link.id);
    if (!farmer.success) {
      const fe = farmer.error.flatten().fieldErrors;
      return { fieldErrors: fe, error: Object.values(fe)[0]?.[0] };
    }
    if (!kyc.success) {
      const ke = kyc.error.flatten().fieldErrors;
      return { fieldErrors: ke, error: Object.values(ke)[0]?.[0] };
    }
    const prep = prepareKyc(kyc.data, ctx.tenantId, false);
    if ("error" in prep) return prep.field ? { fieldErrors: { [prep.field]: [prep.error] }, error: prep.error } : { error: prep.error };

    const data = {
      ...farmerRow(farmer.data, formData),
      tenant_id: ctx.tenantId, organisation_id: ctx.organisationId,
      farmer_code: await generateFarmerCode(ctx.organisationId, ctx.tenantId),
      created_by: ctx.userId,
    };
    const { data: inserted, error } = await supabase.from("farmers").insert([data]).select("id").single();
    if (error) throw new Error(error.message);

    try { await applyKyc(inserted.id, prep); }
    catch (e) {
      revalidatePath("/master-data/farmers");
      return { savedId: inserted.id, error: `Farmer ${data.farmer_code} saved, but the identity details were not: ${e instanceof Error ? e.message : e}. Edit the farmer to add them.` };
    }

    await writeAuditLog({ ctx, action: "INSERT", tableName: "farmers", recordId: inserted.id,
      newValues: { ...data, kyc: prep.rpc ? "[recorded via set_farmer_kyc]" : null } });
    revalidatePath("/master-data/farmers");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to add farmer.") };
  }
}

// ─── Update Farmer ────────────────────────────────────────────
export async function updateFarmer(id: string, _prev: FarmerFormState, formData: FormData): Promise<FarmerFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const link = await resolveLinkedRetailer(formData, ctx.tenantId);
    if ("error" in link) return { fieldErrors: { linked_retailer_code: [link.error] }, error: link.error };
    const { farmer, kyc } = readForm(formData, link.id);
    if (!farmer.success) {
      const fe = farmer.error.flatten().fieldErrors;
      return { fieldErrors: fe, error: Object.values(fe)[0]?.[0] };
    }
    if (!kyc.success) {
      const ke = kyc.error.flatten().fieldErrors;
      return { fieldErrors: ke, error: Object.values(ke)[0]?.[0] };
    }
    const { data: onFile, error: consentErr } = await supabase.from("farmer_consents").select("id")
      .eq("farmer_id", id).eq("tenant_id", ctx.tenantId).eq("purpose", "KYC_IDENTITY").eq("status", "ACTIVE").limit(1);
    if (consentErr) throw new Error(consentErr.message);
    const prep = prepareKyc(kyc.data, ctx.tenantId, onFile.length > 0);
    if ("error" in prep) return prep.field ? { fieldErrors: { [prep.field]: [prep.error] }, error: prep.error } : { error: prep.error };

    const data = { ...farmerRow(farmer.data, formData), updated_by: ctx.userId, updated_at: new Date().toISOString() };
    const { error } = await supabase.from("farmers").update(data).eq("id", id).eq("tenant_id", ctx.tenantId);
    if (error) throw new Error(error.message);
    await applyKyc(id, prep);

    await writeAuditLog({ ctx, action: "UPDATE", tableName: "farmers", recordId: id,
      newValues: { ...data, kyc: prep.rpc ? "[recorded via set_farmer_kyc]" : null } });
    revalidatePath("/master-data/farmers");
    return { success: true };
  } catch (err: unknown) {
    return { error: dbErrorMessage(err, "Failed to update farmer.") };
  }
}

// ─── Get Farmers ──────────────────────────────────────────────
// Never selects the encrypted / fingerprint columns (users cannot read them anyway).
const FARMER_COLUMNS = [
  "id", "farmer_code", "first_name", "last_name", "father_spouse_name", "phone", "alt_phone", "village", "gram_panchayat",
  "block_name", "district", "state", "pin", "farmer_registration_no", "land_category", "cultivated_area_acres", "primary_crop",
  "primary_season", "land_record_ref", "kisan_credit_card_ref", "fpo_membership_no", "preferred_retailer_id", "aadhaar_last4",
  "post_office", "police_station", "farmer_type", "linked_retailer_id",
  "aadhaar_ref", "has_full_aadhaar", "pan_masked", "has_full_pan", "kyc_status", "consent_date", "consent_mode", "kyc_purged_at",
  "is_active", "created_at",
].join(",");

async function readFarmers(f: FarmerFilters, size: number): Promise<FarmerList> {
  const { data, error } = await createClient().rpc("rpt_farmers", {
    p_archived: f.archived, p_kyc: f.kyc === "ALL" ? null : f.kyc, p_district: f.district || null, p_q: f.q || null, p_page: f.page, p_size: size,
  });
  if (error) throw new Error(dbErrorMessage(error, "Could not load the farmers."));
  const { page, ...list } = data as Omit<FarmerList, "filters"> & { page: number };
  return { ...list, filters: { ...f, page } };
}

/** One page of the Farmers list (migration 104). */
export async function getFarmerList(raw: RawFilters = {}): Promise<FarmerList> {
  await getUserContext();
  return readFarmers(farmerFilters(raw), VOUCHER_PAGE_SIZE);
}

/** What the farmer box shows; `phone` = the last 4 digits. */
export interface FoundFarmer { id: string; name: string; code: string | null; father: string | null; village: string | null; phone: string | null }
/** Active farmers for the search box of a form: the first 20 that match, and how many there are. */
export async function findFarmers(search = ""): Promise<{ rows: FoundFarmer[]; total: number }> {
  await getUserContext();
  const { rows, total } = await readFarmers(farmerFilters({ q: search }), 20);
  return { total, rows: rows.map((f) => ({ id: f.id, name: [f.first_name, f.last_name].filter(Boolean).join(" "), code: f.farmer_code, father: f.father_spouse_name,
                                           village: f.village, phone: f.phone?.slice(-4) ?? null })) };
}

/** Every farmer. For a screen use getFarmerList. */
export async function getFarmers(includeArchived = false) {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    let query = supabase.from("farmers").select(FARMER_COLUMNS).eq("tenant_id", ctx.tenantId).order("first_name", { ascending: true });
    if (!includeArchived) query = query.eq("is_active", true);
    const { data, error } = await query;
    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) {
    // an empty list here would read as "no farmers yet"
    console.error("[farmers] getFarmers error:", err);
    throw new Error(dbErrorMessage(err, "Could not load the farmers."));
  }
}

// ─── KYC rights / settings ────────────────────────────────────
export interface KycRights {
  can_read: boolean; can_create: boolean; can_update: boolean; can_reveal: boolean; is_admin: boolean;
  bulk_export: boolean; retention_years: number;
}

export async function getKycRights(): Promise<KycRights> {
  await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("my_kyc_rights");
  if (error) throw new Error(`KYC rights error: ${error.message}`);
  return data as KycRights;
}

export async function setKycSettings(retentionYears: number, bulkExport: boolean): Promise<Result> {
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("set_kyc_settings", { p_retention_years: retentionYears, p_bulk_export: bulkExport });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "UPDATE", tableName: "organisation_settings", newValues: { kyc_retention_years: retentionYears, kyc_bulk_export: bulkExport } });
    revalidatePath("/admin/kyc-privacy");
    return { success: true };
  } catch (e) { return fail(e, "Could not save the settings."); }
}

// ─── Reveal (authorised, purpose, logged) ─────────────────────
export async function revealFarmerKyc(farmerId: string, field: "AADHAAR" | "PAN", purpose: string): Promise<Result<{ value: string }>> {
  try {
    if (!z.string().uuid().safeParse(farmerId).success) return { success: false, error: "Farmer not found" };
    const ctx = await getUserContext();
    const key = kycKey();
    const supabase = createClient();
    const { data, error } = await supabase.rpc("reveal_farmer_kyc", { p_farmer: farmerId, p_field: field, p_purpose: purpose });
    if (error) throw new Error(error.message);
    const plain = decryptKyc(String(data), key);
    await writeAuditLog({ ctx, action: "VIEW_SENSITIVE", tableName: "farmers", recordId: farmerId, newValues: { field }, reason: purpose });
    const value = field === "AADHAAR" ? `${plain.slice(0, 4)} ${plain.slice(4, 8)} ${plain.slice(8)}` : plain;
    return { success: true, value };
  } catch (e) {
    if (e instanceof Error && /unable to authenticate|bad decrypt/i.test(e.message)) {
      return { success: false, error: "The stored number cannot be read with the current KYC key (was the key changed?)." };
    }
    return fail(e, "Could not show the number.");
  }
}

// ─── Consent ──────────────────────────────────────────────────
export interface FarmerConsent {
  id: string; purpose: string; consent_mode: string; consent_date: string; notice_version: string | null; document_ref: string | null;
  status: string; created_at: string; withdrawn_at: string | null; withdrawn_reason: string | null;
}

export async function getFarmerConsents(farmerId: string): Promise<FarmerConsent[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("farmer_consents")
    .select("id,purpose,consent_mode,consent_date,notice_version,document_ref,status,created_at,withdrawn_at,withdrawn_reason")
    .eq("tenant_id", ctx.tenantId).eq("farmer_id", farmerId).order("created_at", { ascending: false });
  if (error) throw new Error(`Consents error: ${error.message}`);
  return (data ?? []) as FarmerConsent[];
}

const ConsentSchema = z.object({
  farmerId: z.string().uuid(),
  purpose: z.enum(["KYC_IDENTITY", "SUBSIDY_POS", "COMMUNICATION", "OTHER"]),
  mode: z.enum(["WRITTEN", "DIGITAL", "THUMB_IMPRESSION", "VERBAL"]),
  date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Pick the consent date"),
  noticeVersion: opt(50),
  documentRef: opt(100),
});

export async function recordFarmerConsent(input: z.input<typeof ConsentSchema>): Promise<Result> {
  try {
    const p = ConsentSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the consent details" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const v = p.data;
    const { error } = await supabase.rpc("record_farmer_consent", {
      p_farmer: v.farmerId, p_purpose: v.purpose, p_mode: v.mode, p_date: v.date,
      p_notice_version: v.noticeVersion || null, p_document_ref: v.documentRef || null,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "INSERT", tableName: "farmer_consents", recordId: v.farmerId, newValues: { purpose: v.purpose, mode: v.mode } });
    revalidatePath("/master-data/farmers");
    return { success: true };
  } catch (e) { return fail(e, "Could not record the consent."); }
}

export async function withdrawFarmerConsent(consentId: string, reason: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(consentId).success) return { success: false, error: "Consent not found" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("withdraw_farmer_consent", { p_consent: consentId, p_reason: reason });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "UPDATE", tableName: "farmer_consents", recordId: consentId, newValues: { status: "WITHDRAWN" }, reason });
    await flushKycDocumentRemovals();   // withdrawing the KYC consent purges identity document copies
    revalidatePath("/master-data/farmers");
    return { success: true };
  } catch (e) { return fail(e, "Could not withdraw the consent."); }
}

// ─── Export (gated + logged) ──────────────────────────────────
/** Every farmer that matches the filters, identity numbers masked. Refused unless bulk export is switched on; logged with the purpose. */
export async function exportFarmers(raw: RawFilters, purpose: string): Promise<Result<{ rows: FarmerRecord[] }>> {
  try {
    await getUserContext();
    const f = farmerFilters(raw), size = 1000;
    const first = await readFarmers({ ...f, page: 1 }, size);
    const { error } = await createClient().rpc("log_kyc_export", { p_rows: first.total, p_purpose: purpose });
    if (error) throw new Error(error.message);
    const rows = [...first.rows];
    for (let page = 2; rows.length < first.total && page <= Math.ceil(first.total / size); page++) rows.push(...(await readFarmers({ ...f, page }, size)).rows);
    return { success: true, rows };
  } catch (e) { return fail(e, "Export refused."); }
}

// ─── Retention + access log ───────────────────────────────────
export interface RetentionCandidate { farmer_id: string; farmer_code: string | null; farmer_name: string; last_activity: string; purged: boolean }

export async function runKycRetention(apply: boolean): Promise<Result<{ rows: RetentionCandidate[] }>> {
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const { data, error } = await supabase.rpc("run_kyc_retention", { p_apply: apply });
    if (error) throw new Error(error.message);
    const rows = (data ?? []) as RetentionCandidate[];
    if (apply) {
      await writeAuditLog({ ctx, action: "PURGE", tableName: "farmers", newValues: { kyc_retention_purged: rows.filter((r) => r.purged).length } });
      await flushKycDocumentRemovals();
      revalidatePath("/admin/kyc-privacy");
    }
    return { success: true, rows };
  } catch (e) { return fail(e, "Could not run the retention check."); }
}

export interface KycLogRow {
  id: string; action: string; purpose: string | null; row_count: number | null; created_at: string; user_id: string | null;
  user_name: string | null;
  farmers: { farmer_code: string | null; first_name: string; last_name: string | null } | null;
  parties: { code: string | null; display_name: string | null } | null;
}

export async function getKycAccessLog(): Promise<KycLogRow[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("kyc_access_log")
    .select("id,action,purpose,row_count,created_at,user_id,farmers(farmer_code,first_name,last_name),parties(code,display_name)")
    .eq("tenant_id", ctx.tenantId).order("created_at", { ascending: false }).limit(500);
  if (error) throw new Error(`KYC log error: ${error.message}`);
  const rows = (data ?? []) as unknown as Omit<KycLogRow, "user_name">[];
  const ids = Array.from(new Set(rows.map((r) => r.user_id).filter((x): x is string => !!x)));
  const names = new Map<string, string>();
  if (ids.length > 0) {
    const { data: profiles } = await supabase.from("user_profiles").select("id,full_name").in("id", ids);
    for (const p of profiles ?? []) names.set(p.id as string, (p.full_name as string) ?? "");
  }
  return rows.map((r) => ({ ...r, user_name: r.user_id ? names.get(r.user_id) ?? null : null }));
}
