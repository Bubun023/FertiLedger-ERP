"use server";

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";

export type BatchFormState = {
  success?: boolean;
  error?: string;
  fieldErrors?: Record<string, string[]>;
  batchId?: string;
};

// Batches are created and their quantity / cost changed ONLY by the posting functions (purchase invoice, memo
// purchase, opening balances, stock journal, transfers...). Migration 066 removed direct writes to batch_register;
// the two edits users may make go through update_batch_details / set_batch_status (batch_management.update).

// ─── Add Batch: not allowed directly ───────────────────────────
// eslint-disable-next-line @typescript-eslint/no-unused-vars -- keeps the old form-action signature
export async function addBatch(_prev: BatchFormState, _formData: FormData): Promise<BatchFormState> {
  return {
    error: "Batches are created by posting a purchase invoice or memo receipt, or as opening stock in Admin > Data import.",
  };
}

// ─── Correct batch paperwork (dates, iFMS / PoS codes) ─────────
const iso = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter a valid date");
const DetailsSchema = z.object({
  batchId: z.string().uuid(),
  manufactureDate: iso.optional().or(z.literal("")),
  expiryDate: iso.optional().or(z.literal("")),
  fmsBatchCode: z.string().trim().max(100).optional(),
  posBatchRef: z.string().trim().max(100).optional(),
  reason: z.string().trim().max(500).optional().or(z.literal("")),
});

export async function updateBatchDetails(input: z.infer<typeof DetailsSchema>): Promise<BatchFormState> {
  const p = DetailsSchema.safeParse(input);
  if (!p.success) return { error: p.error.issues[0]?.message ?? "Invalid input" };
  const d = p.data;
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("update_batch_details", {
    p_batch_id: d.batchId, p_manufacture_date: d.manufactureDate || null, p_expiry_date: d.expiryDate || null,
    p_fms_batch_code: d.fmsBatchCode ?? null, p_pos_batch_ref: d.posBatchRef ?? null, p_reason: d.reason || null,
  });
  if (error) return { error: error.message };
  await writeAuditLog({ ctx, action: "UPDATE", tableName: "batch_register", recordId: d.batchId,
    newValues: { manufacture_date: d.manufactureDate, expiry_date: d.expiryDate, fms_batch_code: d.fmsBatchCode, pos_batch_ref: d.posBatchRef },
    reason: d.reason || undefined });
  revalidatePath("/inventory/batches");
  return { success: true };
}

/** Older form-based entry point; same rules as updateBatchDetails. */
export async function updateBatch(id: string, _prev: BatchFormState, formData: FormData): Promise<BatchFormState> {
  return updateBatchDetails({
    batchId: id,
    manufactureDate: (formData.get("manufacture_date") as string) || "",
    expiryDate: (formData.get("expiry_date") as string) || "",
    fmsBatchCode: (formData.get("fms_batch_code") as string) ?? undefined,
    posBatchRef: (formData.get("pos_batch_ref") as string) ?? undefined,
    reason: (formData.get("reason") as string) || "",
  });
}

// ─── Hold / recall / mark expired / release ────────────────────
const StatusSchema = z.object({
  batchId: z.string().uuid(),
  status: z.enum(["QUARANTINE", "RECALLED", "EXPIRED", "OPEN"]),
  reason: z.string().trim().min(5, "Give the reason (at least 5 characters)").max(500),
});

export async function setBatchStatus(input: z.infer<typeof StatusSchema>): Promise<BatchFormState> {
  const p = StatusSchema.safeParse(input);
  if (!p.success) return { error: p.error.issues[0]?.message ?? "Invalid input" };
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("set_batch_status", { p_batch_id: p.data.batchId, p_status: p.data.status, p_reason: p.data.reason });
  if (error) return { error: error.message };
  await writeAuditLog({ ctx, action: p.data.status === "OPEN" ? "BATCH_RELEASE" : `BATCH_${p.data.status}`, tableName: "batch_register",
    recordId: p.data.batchId, newValues: { status: p.data.status }, reason: p.data.reason });
  revalidatePath("/inventory/batches");
  return { success: true };
}

export async function quarantineBatch(id: string, reason: string): Promise<BatchFormState> {
  return setBatchStatus({ batchId: id, status: "QUARANTINE", reason });
}

/** Whether the signed-in user may correct batch details and change batch status (the database enforces it anyway). */
export async function getBatchRights(): Promise<{ canManage: boolean }> {
  const supabase = createClient();
  await getUserContext();
  const { data } = await supabase.rpc("has_permission", { p_module: "batch_management", p_action: "update" });
  return { canManage: data === true };
}

// ─── Get Batches ──────────────────────────────────────────────
export async function getBatches(filters?: {
  productId?: string;
  locationId?: string;
  status?: string;
  includeEmpty?: boolean;
}) {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    let query = supabase
      .from("batch_register")
      .select(`
        id, batch_number, internal_batch_ref,
        product_id, products(name, product_code, unit_of_measure),
        supplier_id, parties(name),
        location_id, locations(name, code),
        opening_qty, current_qty, unit_of_measure,
        purchase_rate, landing_cost_per_unit,
        manufacture_date, expiry_date,
        status, pos_batch_ref, fms_batch_code,
        received_at, created_at
      `)
      .eq("tenant_id", ctx.tenantId)
      .eq("organisation_id", ctx.organisationId)
      .order("received_at", { ascending: false });

    if (filters?.productId)  query = query.eq("product_id", filters.productId);
    if (filters?.locationId) query = query.eq("location_id", filters.locationId);
    if (filters?.status)     query = query.eq("status", filters.status);
    if (!filters?.includeEmpty) query = query.gt("current_qty", 0);

    const { data, error } = await query;
    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) {
    console.error("[batches] getBatches error:", err);
    return [];
  }
}

// ─── Get Expiring Batches ─────────────────────────────────────
export async function getExpiringBatches(days = 30) {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const { data, error } = await supabase
      .rpc("get_expiring_batches", {
        p_tenant_id:       ctx.tenantId,
        p_organisation_id: ctx.organisationId,
        p_days:            days,
      });

    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) {
    console.error("[batches] getExpiringBatches error:", err);
    return [];
  }
}
