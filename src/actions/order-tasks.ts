"use server";

// Tasks linked to a sales order (migration 079).
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext, writeAuditLog } from "./context";

export type OrderTask = {
  id: string; so_id: string; order_number: string; order_status: string; customer_name: string | null; title: string; due_date: string;
  days_overdue: number; assigned_to: string | null; assigned_name: string | null; status: "OPEN" | "DONE" | "CANCELLED"; note: string | null;
  created_by: string | null; created_by_name: string | null; closed_by_name: string | null; closed_at: string | null;
};
type Result = { success: true } | { success: false; error: string };
const fail = (err: unknown, fallback: string): Result => ({ success: false, error: dbErrorMessage(err, fallback) });
const refresh = () => { revalidatePath("/daily"); revalidatePath("/sales/orders"); };

/** All tasks of one order, or (without an order) every open task and those closed today. */
export async function getOrderTasks(soId?: string): Promise<OrderTask[]> {
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_order_tasks", { p_so: soId ?? null });
  if (error) throw new Error(`Order tasks: ${error.message}`);
  return (data ?? []) as OrderTask[];
}

/** The same for a panel on the screen (an error is returned, not thrown). */
export async function loadOrderTasks(soId: string): Promise<{ tasks: OrderTask[] } | { error: string }> {
  try {
    if (!z.string().uuid().safeParse(soId).success) return { error: "Choose the order" };
    return { tasks: await getOrderTasks(soId) };
  } catch (err) { return { error: dbErrorMessage(err, "Could not load the tasks.") }; }
}

/** Active users of the company, for "assigned to". */
export async function getCompanyPeople(): Promise<{ id: string; name: string }[]> {
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("list_company_people");
  if (error) throw new Error(`People: ${error.message}`);
  return (data ?? []) as { id: string; name: string }[];
}

const TaskSchema = z.object({
  id:          z.string().uuid().optional(),
  so_id:       z.string().uuid("Choose the order"),
  title:       z.string().trim().min(3, "Write what has to be done").max(150),
  due_date:    z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Give the task a due date"),
  assigned_to: z.string().uuid().optional().or(z.literal("")),
});
export async function saveOrderTask(input: z.input<typeof TaskSchema>): Promise<Result> {
  try {
    const p = TaskSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the task" };
    const t = p.data;
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc("save_order_task",
      { p_id: t.id ?? null, p_so: t.so_id, p_title: t.title, p_due: t.due_date, p_assigned_to: t.assigned_to || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: t.id ? "UPDATE" : "INSERT", tableName: "sales_order_tasks", recordId: (data as { id?: string })?.id, newValues: t });
    refresh();
    return { success: true };
  } catch (err) { return fail(err, "Could not save the task."); }
}

export async function setOrderTaskStatus(id: string, status: OrderTask["status"], note?: string): Promise<Result> {
  try {
    const p = z.object({ id: z.string().uuid(), status: z.enum(["OPEN", "DONE", "CANCELLED"]), note: z.string().trim().max(500).optional() }).safeParse({ id, status, note });
    if (!p.success) return { success: false, error: "Check the task" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("set_order_task_status", { p_id: p.data.id, p_status: p.data.status, p_note: p.data.note || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: `TASK_${status}`, tableName: "sales_order_tasks", recordId: p.data.id, newValues: { status }, reason: p.data.note || undefined });
    refresh();
    return { success: true };
  } catch (err) { return fail(err, "Could not update the task."); }
}
