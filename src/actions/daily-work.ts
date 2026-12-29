"use server";

// Daily work (migration 075): morning checklist, MFMS numbers, order carry-over, recurring tasks, sales export.
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { STANDARD_TASKS, istToday, type Recurrence, type TaskPriority, type TaskTag } from "@/lib/daily-work";
import { getUserContext, writeAuditLog } from "./context";

export type ChecklistRow = { item: string; pending: number; oldest: string | null };
export type OpenDraft = {
  entry_type: string; id: string; doc_no: string; doc_date: string; party: string | null; amount: number | null;
  maker: string | null; maker_role: string | null; junior: boolean; created_at: string;
};
export type MfmsPending = {
  id: string; invoice_number: string; invoice_date: string; order_number: string | null; customer_name: string | null; mfms_id: string | null;
  net_receivable: number; fertilizer_qty: number; products: string | null; mfms_dd_number: string | null; stage: "DD" | "RECEIPT"; days_pending: number;
};
export type OrderDue = {
  id: string; order_number: string; order_date: string; status: string; customer_name: string | null; total_amount: number;
  due_date: string; days_overdue: number; carried_times: number; last_remark: string | null;
};
export type WorkTaskRow = {
  task_id: string; name: string; description: string | null; recurrence: Recurrence; priority: TaskPriority; tag: TaskTag;
  assigned_to: string | null; assigned_name: string | null; period_start: string; period_end: string;
  status: "OPEN" | "OVERDUE" | "DONE"; done_by_name: string | null; done_at: string | null; note: string | null;
};
export type WorkTask = {
  id: string; name: string; description: string | null; recurrence: Recurrence; start_date: string; assigned_to: string | null;
  priority: TaskPriority; tag: TaskTag; is_active: boolean;
};
export type SalesExportRow = {
  doc_date: string; doc_type: string; doc_number: string; original_number: string | null; order_number: string | null; party: string | null;
  gstin: string | null; mfms_id: string | null; product: string | null; category: string | null; hsn_code: string | null; qty: number | null;
  unit: string | null; rate: number | null; taxable: number; gst_rate: number | null; cgst: number; sgst: number; igst: number; cess: number;
  line_total: number; doc_total: number | null; mfms_dd_number: string | null; mfms_receipt_ref: string | null; eway_bill: string | null;
};
type Result = { success: true } | { success: false; error: string };

const DATE = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Give a date");
const fail = (err: unknown, fallback: string): Result => ({ success: false, error: dbErrorMessage(err, fallback) });

// ─── reads ────────────────────────────────────────────────────
export async function getDailyChecklist(): Promise<ChecklistRow[]> {
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_daily_checklist");
  if (error) throw new Error(`Checklist: ${error.message}`);
  return ((data ?? []) as ChecklistRow[]).map((r) => ({ ...r, pending: Number(r.pending) }));
}

/** Every draft of the company, the juniors' first. */
export async function getOpenDrafts(): Promise<OpenDraft[]> {
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_open_drafts").limit(500);
  if (error) throw new Error(`Drafts: ${error.message}`);
  return ((data ?? []) as OpenDraft[]).map((d) => ({ ...d, amount: d.amount === null ? null : Number(d.amount) }));
}

export async function getMfmsPending(): Promise<MfmsPending[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("vw_mfms_pending")
    .select("id, invoice_number, invoice_date, order_number, customer_name, mfms_id, net_receivable, fertilizer_qty, products, mfms_dd_number, stage, days_pending")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).order("invoice_date").order("invoice_number").limit(500);
  if (error) throw new Error(`MFMS pending: ${error.message}`);
  return (data ?? []) as MfmsPending[];
}

export async function getOrdersDue(): Promise<OrderDue[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("vw_orders_due")
    .select("id, order_number, order_date, status, customer_name, total_amount, due_date, days_overdue, carried_times, last_remark")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).order("due_date").order("order_number").limit(500);
  if (error) throw new Error(`Orders due: ${error.message}`);
  return (data ?? []) as OrderDue[];
}

/** This period of every task, and the recent periods that were missed. */
export async function getWorkTaskStatus(): Promise<WorkTaskRow[]> {
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_work_tasks");
  if (error) throw new Error(`Tasks: ${error.message}`);
  return (data ?? []) as WorkTaskRow[];
}

export async function getWorkTasks(): Promise<WorkTask[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("work_tasks")
    .select("id, name, description, recurrence, start_date, assigned_to, priority, tag, is_active")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).order("name");
  if (error) throw new Error(`Task list: ${error.message}`);
  return (data ?? []) as WorkTask[];
}

const PAGE = 1000;       // the API returns at most 1000 rows a call
const MAX_ROWS = 50000;
/** Posted sales, credit notes and farmer sales of a period, line by line. Adds up to the GST sales register. */
export async function getSalesExport(from: string = istToday(), to: string = from): Promise<SalesExportRow[]> {
  const ok = z.object({ from: DATE, to: DATE }).safeParse({ from, to });
  if (!ok.success || to < from) throw new Error("Choose a valid period for the export");
  const supabase = createClient();
  await getUserContext();
  const rows: SalesExportRow[] = [];
  for (let at = 0; ; at += PAGE) {
    if (at >= MAX_ROWS) throw new Error("Too many lines for one export: choose a shorter period");
    const { data, error } = await supabase.rpc("rpt_sales_export", { p_from: from, p_to: to }).range(at, at + PAGE - 1);
    if (error) throw new Error(`Sales export: ${error.message}`);
    rows.push(...((data ?? []) as SalesExportRow[]));
    if ((data ?? []).length < PAGE) return rows;
  }
}

/** The same, for a button on the screen (an error is returned, not thrown). */
export async function loadSalesExport(from: string, to: string): Promise<{ rows: SalesExportRow[] } | { error: string }> {
  try { return { rows: await getSalesExport(from, to) }; }
  catch (err) { return { error: dbErrorMessage(err, "Could not prepare the export.") }; }
}

// ─── MFMS receipt ─────────────────────────────────────────────
export async function setInvoiceMfmsReceipt(invoiceId: string, ref: string, date: string, reason?: string): Promise<Result> {
  try {
    const p = z.object({
      id: z.string().uuid("Choose the invoice"),
      ref: z.string().trim().regex(/^[A-Za-z0-9][A-Za-z0-9/-]{3,29}$/, "MFMS receipt id: 4-30 letters / digits (/ and - allowed)"),
      date: DATE,
    }).safeParse({ id: invoiceId, ref, date });
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the receipt" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("set_invoice_mfms_receipt",
      { p_invoice: p.data.id, p_ref: p.data.ref, p_date: p.data.date, p_reason: reason?.trim() || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "MFMS_RECEIPT", tableName: "sales_invoices", recordId: p.data.id,
      newValues: { mfms_receipt_ref: p.data.ref.toUpperCase(), mfms_receipt_date: p.data.date }, reason: reason?.trim() || undefined });
    revalidatePath("/daily");
    return { success: true };
  } catch (err) { return fail(err, "Could not record the MFMS receipt."); }
}

// ─── order carry-over ─────────────────────────────────────────
export async function carryOverSalesOrder(orderId: string, to: string, remark: string): Promise<Result> {
  try {
    const p = z.object({ id: z.string().uuid("Choose the order"), to: DATE,
      remark: z.string().trim().min(5, "Write why the order is carried over (at least 5 letters)").max(500) }).safeParse({ id: orderId, to, remark });
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the order" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("carry_over_sales_order", { p_so: p.data.id, p_to: p.data.to, p_remark: p.data.remark });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "CARRY_OVER", tableName: "sales_orders", recordId: p.data.id, newValues: { carried_to: p.data.to }, reason: p.data.remark });
    revalidatePath("/daily");
    return { success: true };
  } catch (err) { return fail(err, "Could not carry the order over."); }
}

// ─── tasks ────────────────────────────────────────────────────
const TaskSchema = z.object({
  id:          z.string().uuid().optional().or(z.literal("")),
  name:        z.string().trim().min(3, "Give the task a name").max(100),
  description: z.string().trim().max(500).default(""),
  recurrence:  z.enum(["DAILY", "WEEKLY", "MONTHLY", "QUARTERLY", "ONCE"]),
  start_date:  DATE,
  assigned_to: z.string().uuid().optional().or(z.literal("")),
  priority:    z.enum(["CRITICAL", "HIGH", "MEDIUM", "LOW"]),
  tag:         z.enum(["INVENTORY", "COMPLIANCE", "FINANCIAL", "SALES", "OTHER"]),
  is_active:   z.boolean().default(true),
});
export async function saveWorkTask(input: z.input<typeof TaskSchema>): Promise<Result> {
  try {
    const p = TaskSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the task" };
    const t = p.data;
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc("save_work_task", {
      p_id: t.id || null, p_name: t.name, p_description: t.description || null, p_recurrence: t.recurrence, p_start: t.start_date,
      p_assigned_to: t.assigned_to || null, p_priority: t.priority, p_tag: t.tag, p_active: t.is_active,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: t.id ? "UPDATE" : "INSERT", tableName: "work_tasks", recordId: (data as { id?: string })?.id, newValues: t });
    revalidatePath("/daily");
    return { success: true };
  } catch (err) { return fail(err, "Could not save the task."); }
}

/** Adds the company's usual tasks that are not in the list yet, starting today. */
export async function addStandardTasks(): Promise<{ success: true; added: number } | { success: false; error: string }> {
  try {
    const have = new Set((await getWorkTasks()).map((t) => t.name.trim().toUpperCase()));
    let added = 0;
    for (const t of STANDARD_TASKS.filter((s) => !have.has(s.name.toUpperCase()))) {
      const r = await saveWorkTask({ ...t, start_date: istToday() });
      if (!r.success) return r;
      added++;
    }
    return { success: true, added };
  } catch (err) { return { success: false, error: dbErrorMessage(err, "Could not add the tasks.") }; }
}

export async function setWorkTaskDone(taskId: string, period: string, done: boolean, note?: string): Promise<Result> {
  try {
    const p = z.object({ id: z.string().uuid(), period: DATE }).safeParse({ id: taskId, period });
    if (!p.success) return { success: false, error: "Choose a task" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("set_work_task_done", { p_task: p.data.id, p_period: p.data.period, p_done: done, p_note: note?.trim() || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: done ? "TASK_DONE" : "TASK_UNDONE", tableName: "work_tasks", recordId: p.data.id, newValues: { period: p.data.period } });
    revalidatePath("/daily");
    return { success: true };
  } catch (err) { return fail(err, "Could not update the task."); }
}
