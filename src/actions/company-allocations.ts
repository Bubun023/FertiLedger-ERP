"use server";

// Company allocation, lifting and the company's papers (migration 081). Every change goes through a database function.
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import type { CompanyAllocation, ShortOrder } from "@/lib/company-allocations";
import { getUserContext, writeAuditLog } from "./context";

type Result<T = unknown> = ({ success: true } & T) | { success: false; error: string };
const fail = (err: unknown, fallback: string) => ({ success: false as const, error: dbErrorMessage(err, fallback) });
const refresh = () => ["/purchases/allocations", "/purchases/memo", "/sales/orders", "/inventory/batches", "/daily"].forEach((p) => revalidatePath(p));

/** One allocation, or the latest 300 with the open ones first. */
export async function getCompanyAllocations(id?: string): Promise<CompanyAllocation[]> {
  const supabase = createClient();
  await getUserContext();
  if (id !== undefined && !z.string().uuid().safeParse(id).success) return [];
  const { data, error } = await supabase.rpc("rpt_company_allocations", { p_id: id ?? null });
  if (error) throw new Error(`Company allocations: ${error.message}`);
  return (data ?? []) as CompanyAllocation[];
}

export async function getShortOrders(): Promise<ShortOrder[]> {
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_orders_short");
  if (error) throw new Error(`Orders short of stock: ${error.message}`);
  return (data ?? []) as ShortOrder[];
}

/** Calls the function, writes the audit log, refreshes the screens. */
async function call(fn: string, args: Record<string, unknown>, audit: { action: string; table: string; id: string; values?: unknown; reason?: string }, fallback: string): Promise<Result<{ data: unknown }>> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc(fn, args);
    if (error) throw new Error(error.message);
    const recordId = audit.id || (data as { id?: string; lifting_id?: string })?.id || (data as { lifting_id?: string })?.lifting_id || "";
    await writeAuditLog({ ctx, action: audit.action, tableName: audit.table, recordId, newValues: (audit.values ?? args) as Record<string, unknown>, reason: audit.reason });
    refresh();
    return { success: true, data };
  } catch (err) { return fail(err, fallback); }
}

const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter the date");
const optDate = date.optional().or(z.literal(""));
const AllocationSchema = z.object({
  id:              z.string().uuid().optional(),
  supplier_id:     z.string().uuid("Choose the company"),
  company_ref:     z.string().trim().min(1, "Enter the company's allocation or release order number").max(60),
  allocation_date: date,
  valid_until:     optDate,
  source_type:     z.enum(["RAIL_RACK", "COMPANY_GODOWN"]),
  source_name:     z.string().trim().min(1, "Enter the name of the rail-rack point or godown").max(120),
  note:            z.string().trim().max(500).optional(),
  lines: z.array(z.object({
    product_id: z.string().uuid("Choose a product on every line"),
    qty:        z.number({ invalid_type_error: "Enter the quantity on every line" }).positive("Enter the quantity on every line"),
    rate:       z.number().min(0, "The rate cannot be negative").nullable(),
  })).min(1, "Add at least one product").max(50),
});
export async function saveCompanyAllocation(input: z.input<typeof AllocationSchema>): Promise<Result<{ id: string; number: string; status: string }>> {
  const p = AllocationSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the allocation" };
  const a = p.data;
  const r = await call("save_company_allocation", {
    p_id: a.id ?? null, p_supplier: a.supplier_id, p_company_ref: a.company_ref, p_date: a.allocation_date, p_valid_until: a.valid_until || null,
    p_source_type: a.source_type, p_source_name: a.source_name, p_note: a.note || null, p_lines: a.lines,
  }, { action: a.id ? "UPDATE" : "INSERT", table: "company_allocations", id: a.id ?? "" }, "Could not save the allocation.");
  if (!r.success) return r;
  const saved = r.data as { id: string; allocation_number: string; status: string };
  return { success: true, id: saved.id, number: saved.allocation_number, status: saved.status };
}

/** version: the one on the screen, so that an allocation corrected meanwhile is not approved unseen. */
export async function decideCompanyAllocation(id: string, approve: boolean, version: number, note?: string): Promise<Result> {
  if (!z.string().uuid().safeParse(id).success) return { success: false, error: "Allocation not found" };
  return call("decide_company_allocation", { p_id: id, p_approve: approve, p_version: version, p_note: note || null },
    { action: approve ? "APPROVE" : "REJECT", table: "company_allocations", id, reason: note }, "Could not save the decision.");
}

export async function closeCompanyAllocation(id: string, reason: string): Promise<Result> {
  if (!z.string().uuid().safeParse(id).success) return { success: false, error: "Allocation not found" };
  return call("close_company_allocation", { p_id: id, p_reason: reason }, { action: "CLOSE", table: "company_allocations", id, reason }, "Could not close the allocation.");
}

/** qty = everything of this allocation line meant for the order line, what is already lifted included. */
export async function setAllocationOrder(lineId: string, soLineId: string, qty: number): Promise<Result> {
  const p = z.object({ lineId: z.string().uuid(), soLineId: z.string().uuid("Choose an order"), qty: z.number({ invalid_type_error: "Enter the quantity" }).min(0, "The quantity cannot be negative") }).safeParse({ lineId, soLineId, qty });
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the quantity" };
  return call("set_allocation_order", { p_line: lineId, p_so_line: soLineId, p_qty: qty }, { action: "SET_ASIDE", table: "company_allocation_orders", id: lineId }, "Could not set the goods aside.");
}

const LiftingSchema = z.object({
  allocation_id:  z.string().uuid(),
  lift_date:      date,
  location_id:    z.string().uuid("Choose where the goods were unloaded"),
  dispatch_ref:   z.string().trim().min(1, "Enter the company's challan, delivery order or railway receipt number").max(100),
  vehicle_number: z.string().trim().min(1, "Enter the lorry number").max(20),
  transporter_id: z.string().uuid().optional().or(z.literal("")),
  mfms_ref:       z.string().trim().max(60).optional(),
  lines: z.array(z.object({
    line_id:          z.string().uuid(),
    qty:              z.number({ invalid_type_error: "Enter the quantity lifted" }).positive("Enter the quantity lifted"),
    rate:             z.number({ invalid_type_error: "Enter the rate" }).positive("Enter the rate (the expected cost without GST)"),
    batch_number:     z.string().trim().max(60).optional(),
    manufacture_date: optDate,
    expiry_date:      optDate,
  })).min(1, "Enter the quantity lifted"),
});
export type LiftedOrder = { order_number: string; product: string; qty: number; reserved: number; location: string };
/** Books the goods in as a memo receipt (invoice pending) and reserves them for the orders they were set aside for. */
export async function recordCompanyLifting(input: z.input<typeof LiftingSchema>): Promise<Result<{ id: string; memoNo: string; orders: LiftedOrder[] }>> {
  const p = LiftingSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the lifting" };
  const l = p.data;
  const r = await call("record_company_lifting", {
    p_id: l.allocation_id, p_date: l.lift_date, p_location: l.location_id, p_dispatch_ref: l.dispatch_ref, p_vehicle: l.vehicle_number,
    p_transporter: l.transporter_id || null, p_mfms_ref: l.mfms_ref || null, p_lines: l.lines,
  }, { action: "INSERT", table: "company_liftings", id: "" }, "Could not record the lifting.");
  if (!r.success) return r;
  const d = r.data as { lifting_id: string; memo_no: string; orders: LiftedOrder[] };
  return { success: true, id: d.lifting_id, memoNo: d.memo_no, orders: d.orders };
}

export async function setLiftingMfmsRef(liftingId: string, ref: string, reason?: string): Promise<Result> {
  if (!z.string().uuid().safeParse(liftingId).success) return { success: false, error: "Lifting not found" };
  return call("set_lifting_mfms_ref", { p_lifting: liftingId, p_ref: ref, p_reason: reason || null }, { action: "MFMS_REF", table: "company_liftings", id: liftingId, reason }, "Could not save the MFMS reference.");
}
