"use server";

// Purchase requests and the owner's approval (migration 080). Every change goes through a database function.
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import type { PurchaseRequest } from "@/lib/purchase-requests";
import { getUserContext, writeAuditLog } from "./context";

type Result = { success: true; number?: string; id?: string } | { success: false; error: string };
const fail = (err: unknown, fallback: string): Result => ({ success: false, error: dbErrorMessage(err, fallback) });
const refresh = () => { revalidatePath("/purchases/requests"); revalidatePath("/purchases/orders"); revalidatePath("/daily"); };

/** One request, or the latest 300 with those waiting for a decision first. */
export async function getPurchaseRequests(id?: string): Promise<PurchaseRequest[]> {
  const supabase = createClient();
  await getUserContext();
  if (id !== undefined && !z.string().uuid().safeParse(id).success) return [];
  const { data, error } = await supabase.rpc("rpt_purchase_requests", { p_id: id ?? null });
  if (error) throw new Error(`Purchase requests: ${error.message}`);
  return (data ?? []) as PurchaseRequest[];
}

const optUuid = z.string().uuid().optional().or(z.literal(""));
const RequestSchema = z.object({
  id:          z.string().uuid().optional(),
  reason:      z.string().trim().min(5, "Write what the purchase is for").max(500),
  needed_by:   z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional().or(z.literal("")),
  supplier_id: optUuid,
  location_id: optUuid,
  lines: z.array(z.object({
    product_id: z.string().uuid("Choose a product on every line"),
    qty:        z.number({ invalid_type_error: "Enter the quantity on every line" }).positive("Enter the quantity on every line"),
    est_rate:   z.number().min(0, "The rate cannot be negative").nullable(),
    note:       z.string().trim().max(200).optional(),
  })).min(1, "Add at least one product").max(100),
});
export async function savePurchaseRequest(input: z.input<typeof RequestSchema>): Promise<Result> {
  try {
    const p = RequestSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the request" };
    const r = p.data;
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc("save_purchase_request", {
      p_id: r.id ?? null, p_reason: r.reason, p_needed_by: r.needed_by || null, p_supplier: r.supplier_id || null, p_location: r.location_id || null, p_lines: r.lines,
    });
    if (error) throw new Error(error.message);
    const saved = data as { id: string; request_number: string };
    await writeAuditLog({ ctx, action: r.id ? "UPDATE" : "INSERT", tableName: "purchase_requests", recordId: saved.id, newValues: r });
    refresh();
    return { success: true, number: saved.request_number, id: saved.id };
  } catch (err) { return fail(err, "Could not save the request."); }
}

/** qty: approved quantity by line id, for every line (0 = this product is not approved). */
export async function decidePurchaseRequest(id: string, approve: boolean, qty: Record<string, number>, note?: string): Promise<Result> {
  try {
    const p = z.object({ id: z.string().uuid(), approve: z.boolean(), note: z.string().trim().max(500).optional(),
      qty: z.record(z.string().uuid(), z.number({ invalid_type_error: "Enter the approved quantity of every product (0 = not approved)" }).min(0, "A quantity cannot be negative")) })
      .safeParse({ id, approve, qty, note });
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the quantities" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("decide_purchase_request",
      { p_id: id, p_approve: approve, p_qty: approve ? p.data.qty : null, p_note: p.data.note || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: approve ? "APPROVE" : "REJECT", tableName: "purchase_requests", recordId: id, newValues: { qty: approve ? p.data.qty : undefined }, reason: p.data.note || undefined });
    refresh();
    return { success: true };
  } catch (err) { return fail(err, "Could not save the decision."); }
}

export async function closePurchaseRequest(id: string, reason: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(id).success) return { success: false, error: "Purchase request not found" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("close_purchase_request", { p_id: id, p_reason: reason });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "CLOSE", tableName: "purchase_requests", recordId: id, reason });
    refresh();
    return { success: true };
  } catch (err) { return fail(err, "Could not close the request."); }
}

/** Admin only: send an order that no approved request covers, with a written reason. */
export async function sendPOWithoutRequest(poId: string, reason: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(poId).success) return { success: false, error: "Purchase order not found" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("send_po_without_request", { p_po: poId, p_reason: reason });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "SEND_WITHOUT_REQUEST", tableName: "purchase_orders", recordId: poId, newValues: { status: "SENT" }, reason });
    refresh();
    return { success: true };
  } catch (err) { return fail(err, "Could not send the order."); }
}
