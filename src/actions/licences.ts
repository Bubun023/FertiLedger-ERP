"use server";

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { dbErrorMessage } from "@/lib/db-error";

// A plain message for the unique licence number.
const saveError = (e: { code?: string; message: string }) => e.code === "23505"
  ? new Error("This licence number is already on file. Look for it under Archived, or among the LOAs of the party.") : new Error(e.message);

// ─── Zod Schema ───────────────────────────────────────────────
// Roles that may mark a licence VERIFIED (the sale eligibility check trusts only verified licences).
const VERIFIER_ROLES = ["SUPER_ADMIN", "BRANCH_ADMIN"];

// Accepts a JSON array or a comma-separated string from the form; returns a clean list.
function parseList(v: string | null): string[] {
  if (!v) return [];
  try {
    const j = JSON.parse(v);
    if (Array.isArray(j)) return j.map(String).map((s) => s.trim()).filter(Boolean);
  } catch { /* not JSON: fall through */ }
  return v.split(",").map((s) => s.trim()).filter(Boolean);
}

const LicenceSchema = z.object({
  licence_number:       z.string().min(1, "Licence number is required").max(100),
  licence_type:         z.enum(["FERTILIZER","PESTICIDE","SEED","RETAIL","FERTILIZER_WHOLESALE","FERTILIZER_RETAIL","INSECTICIDE","STORAGE"]),
  entity_type:          z.enum(["ORGANISATION","PARTY","BRANCH","LOCATION"]).default("ORGANISATION"),
  entity_id:            z.string().uuid("Invalid entity").optional().or(z.literal("")),
  valid_from:           z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Invalid date"),
  valid_to:             z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Invalid date"),
  issuing_authority:    z.string().max(200).optional().or(z.literal("")),
  approved_premises:    z.string().max(500).optional().or(z.literal("")),
  approved_categories:  z.array(z.string()).default([]),
  approved_districts:   z.array(z.string()).default([]),
  renewal_reminder_days: z.number().int().min(1).max(180).default(30),
  status:               z.enum(["ACTIVE","EXPIRED","SUSPENDED","CANCELLED","PENDING_RENEWAL"]).default("ACTIVE"),
  // Only a VERIFIED licence allows a fertilizer sale without a compliance override (migration 057).
  verification_status:  z.enum(["UNVERIFIED","PENDING_VERIFICATION","VERIFIED","REJECTED"]).default("UNVERIFIED"),
  // Legacy fields (kept for backward compat)
  location_id:          z.string().uuid().optional().or(z.literal("")),
  party_id:             z.string().uuid().optional().or(z.literal("")),
}).refine(
  (d) => new Date(d.valid_to) >= new Date(d.valid_from),
  { message: "Expiry must be on or after valid-from date", path: ["valid_to"] }
).refine(
  // A party licence must say which party it belongs to: the sale eligibility check looks it up by party.
  (d) => d.entity_type !== "PARTY" || !!d.entity_id,
  { message: "Choose the party this licence belongs to", path: ["entity_id"] }
);

export type LicenceFormState = {
  success?: boolean;
  error?: string;
  fieldErrors?: Record<string, string[]>;
};

// ─── Add Licence ──────────────────────────────────────────────
export async function addLicence(
  _prev: LicenceFormState,
  formData: FormData
): Promise<LicenceFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    // Parse approved_categories from comma-separated string or JSON array
    let approved_categories: string[] = [];
    const cats = formData.get("approved_categories") as string;
    if (cats) {
      try { approved_categories = JSON.parse(cats); }
      catch { approved_categories = cats.split(",").map((c) => c.trim()).filter(Boolean); }
    }

    const raw = {
      licence_number:       formData.get("licence_number") as string,
      licence_type:         formData.get("licence_type") as string,
      entity_type:          (formData.get("entity_type") as string) || "ORGANISATION",
      entity_id:            (formData.get("entity_id") as string) || "",
      valid_from:           formData.get("valid_from") as string,
      valid_to:             formData.get("valid_to") as string,
      issuing_authority:    (formData.get("issuing_authority") as string) || "",
      approved_premises:    (formData.get("approved_premises") as string) || "",
      approved_categories,
      approved_districts: parseList(formData.get("approved_districts") as string | null),
      renewal_reminder_days: Number(formData.get("renewal_reminder_days") || 30),
      status:               (formData.get("status") as string) || "ACTIVE",
      verification_status:  (formData.get("verification_status") as string) || "UNVERIFIED",
      location_id:          (formData.get("location_id") as string) || "",
      party_id:             (formData.get("party_id") as string) || "",
    };

    const parsed = LicenceSchema.safeParse(raw);
    if (!parsed.success) {
      return { fieldErrors: parsed.error.flatten().fieldErrors };
    }

    const d = parsed.data;
    if (d.verification_status === "VERIFIED" && !VERIFIER_ROLES.includes(ctx.roleName ?? "")) {
      return { error: "Only a Super Admin or Branch Admin can mark a licence as verified." };
    }
    const verified = d.verification_status === "VERIFIED";
    const data = {
      tenant_id:            ctx.tenantId,
      organisation_id:      ctx.organisationId,
      verification_status:  d.verification_status,
      verified_by:          verified ? ctx.userId : null,
      verified_at:          verified ? new Date().toISOString() : null,
      licence_number:       d.licence_number,
      licence_type:         d.licence_type,
      entity_type:          d.entity_type,
      entity_id:            d.entity_id || null,
      valid_from:           d.valid_from,
      valid_to:             d.valid_to,
      issuing_authority:    d.issuing_authority || null,
      approved_premises:    d.approved_premises || null,
      approved_categories:  d.approved_categories,
      approved_districts:   d.approved_districts,
      renewal_reminder_days: d.renewal_reminder_days,
      status:               d.status,
      location_id:          d.location_id || null,
      party_id:             d.party_id || (d.entity_type === "PARTY" ? d.entity_id || null : null),
      created_by:           ctx.userId,
    };

    const { data: inserted, error } = await supabase
      .from("licences").insert([data]).select("id").single();

    if (error) throw saveError(error);

    await writeAuditLog({ ctx, action: "INSERT", tableName: "licences", recordId: inserted?.id, newValues: data });
    revalidatePath("/master-data/licences");
    return { success: true };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to add licence." };
  }
}

// ─── Update Licence ───────────────────────────────────────────
export async function updateLicence(
  id: string,
  _prev: LicenceFormState,
  formData: FormData
): Promise<LicenceFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    let approved_categories: string[] = [];
    const cats = formData.get("approved_categories") as string;
    if (cats) {
      try { approved_categories = JSON.parse(cats); }
      catch { approved_categories = cats.split(",").map((c) => c.trim()).filter(Boolean); }
    }

    const raw = {
      licence_number:       formData.get("licence_number") as string,
      licence_type:         formData.get("licence_type") as string,
      entity_type:          (formData.get("entity_type") as string) || "ORGANISATION",
      entity_id:            (formData.get("entity_id") as string) || "",
      valid_from:           formData.get("valid_from") as string,
      valid_to:             formData.get("valid_to") as string,
      issuing_authority:    (formData.get("issuing_authority") as string) || "",
      approved_premises:    (formData.get("approved_premises") as string) || "",
      approved_categories,
      approved_districts: parseList(formData.get("approved_districts") as string | null),
      renewal_reminder_days: Number(formData.get("renewal_reminder_days") || 30),
      status:               (formData.get("status") as string) || "ACTIVE",
      verification_status:  (formData.get("verification_status") as string) || "UNVERIFIED",
      location_id:          (formData.get("location_id") as string) || "",
      party_id:             (formData.get("party_id") as string) || "",
    };

    const parsed = LicenceSchema.safeParse(raw);
    if (!parsed.success) {
      return { fieldErrors: parsed.error.flatten().fieldErrors };
    }

    const d = parsed.data;

    // Marking a licence VERIFIED is an admin decision; keep who verified it and when.
    const { data: current, error: curErr } = await supabase
      .from("licences").select("verification_status").eq("id", id).eq("tenant_id", ctx.tenantId).single();
    if (curErr) throw new Error(curErr.message);
    const newlyVerified = d.verification_status === "VERIFIED" && current?.verification_status !== "VERIFIED";
    if (newlyVerified && !VERIFIER_ROLES.includes(ctx.roleName ?? "")) {
      return { error: "Only a Super Admin or Branch Admin can mark a licence as verified." };
    }

    const data = {
      verification_status: d.verification_status,
      ...(newlyVerified ? { verified_by: ctx.userId, verified_at: new Date().toISOString() } : {}),
      licence_number: d.licence_number, licence_type: d.licence_type,
      entity_type: d.entity_type, entity_id: d.entity_id || null,
      valid_from: d.valid_from, valid_to: d.valid_to,
      issuing_authority: d.issuing_authority || null,
      approved_premises: d.approved_premises || null,
      approved_categories: d.approved_categories,
      approved_districts: d.approved_districts,
      renewal_reminder_days: d.renewal_reminder_days,
      status: d.status,
      location_id: d.location_id || null, party_id: d.party_id || (d.entity_type === "PARTY" ? d.entity_id || null : null),
      updated_by: ctx.userId, updated_at: new Date().toISOString(),
    };

    const { error } = await supabase
      .from("licences").update(data).eq("id", id).eq("tenant_id", ctx.tenantId);

    if (error) throw saveError(error);

    await writeAuditLog({ ctx, action: "UPDATE", tableName: "licences", recordId: id, newValues: data });
    revalidatePath("/master-data/licences");
    return { success: true };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to update licence." };
  }
}

// ─── Get Licences ─────────────────────────────────────────────
export async function getLicences(archived = false) {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase
    .from("licences")
    .select("id,licence_number,licence_type,entity_type,entity_id,valid_from,valid_to,issuing_authority,approved_premises,approved_categories,approved_districts,renewal_reminder_days,status,verification_status,is_loa,is_active,created_at")
    .eq("tenant_id", ctx.tenantId).eq("is_active", !archived)
    .order("valid_to", { ascending: true });
  // an empty list would read as "no licences yet"
  if (error) throw new Error(dbErrorMessage(new Error(error.message), "Could not load the licences."));
  return data ?? [];
}

// ─── Get Expiring Licences (for dashboard alert) ──────────────
export async function getExpiringLicences(days = 60) {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const futureDate = new Date();
    futureDate.setDate(futureDate.getDate() + days);

    const { data, error } = await supabase
      .from("licences")
      .select("id,licence_number,licence_type,entity_type,valid_to,status,renewal_reminder_days")
      .eq("tenant_id", ctx.tenantId)
      .eq("is_active", true)
      .neq("status", "CANCELLED")
      .lte("valid_to", futureDate.toISOString().split("T")[0])
      .gte("valid_to", new Date().toISOString().split("T")[0])
      .order("valid_to", { ascending: true });

    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) {
    console.error("[licences] getExpiringLicences error:", err);
    return [];
  }
}

// ─── Licence check on fertilizer sales (Phase A, migration 057) ───────────
// Posted fertilizer sales with the party's authorization, licence numbers and any compliance override.
export async function getLicenceCheckReport(fromDate?: string, toDate?: string) {
  const supabase = createClient();
  const ctx = await getUserContext();

  let q = supabase
    .from("vw_sales_licence_check")
    .select("invoice_id,invoice_number,invoice_date,party_name,party_gstin,gst_status,fert_authorization,licence_numbers,product_name,batch_number,qty,admin_override")
    .eq("tenant_id", ctx.tenantId)
    .order("invoice_date", { ascending: false })
    .limit(500);
  if (fromDate) q = q.gte("invoice_date", fromDate);
  if (toDate) q = q.lte("invoice_date", toDate);

  const { data, error } = await q;
  if (error) throw new Error(error.message);
  return data ?? [];
}
