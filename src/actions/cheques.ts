"use server";

import { z } from "zod";
import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { getUserContext, writeAuditLog } from "./context";
import { dbErrorMessage } from "@/lib/db-error";
import type { ChequeStatus } from "@/lib/receipts";

export type ChequeRow = {
  id: string; receipt_id: string; receipt_no: string; mr_no: string | null; party_id: string; party_name: string; party_phone: string | null;
  cheque_no: string; cheque_date: string; valid_until: string; bank_name: string; bank_branch: string | null; amount: number; status: ChequeStatus;
  received_date: string; deposit_account_id: string | null; deposit_account_name: string | null; deposit_date: string | null; deposit_ref: string | null;
  cleared_date: string | null; closed_date: string | null; close_reason: string | null; times_returned: number; bank_charges: number;
  released_allocations: { invoice_number: string; amount: number }[];
};
type Result = { success: boolean; error?: string };

const COLS = "id, receipt_id, receipt_no, mr_no, party_id, party_name, party_phone, cheque_no, cheque_date, valid_until, bank_name, bank_branch, amount, status, received_date, " +
  "deposit_account_id, deposit_account_name, deposit_date, deposit_ref, cleared_date, closed_date, close_reason, times_returned, bank_charges, released_allocations";

/** Every cheque still open, plus the 300 most recently closed ones. */
export async function getChequeDiary(): Promise<ChequeRow[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const base = () => supabase.from("vw_cheque_diary").select(COLS).eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId);
  const [open, closed] = await Promise.all([
    base().in("status", ["RECEIVED", "DEPOSITED"]).order("cheque_date"),
    base().in("status", ["CLEARED", "BOUNCED", "GIVEN_BACK"]).order("updated_at", { ascending: false }).limit(300),
  ]);
  const error = open.error ?? closed.error;
  if (error) throw new Error(error.message);
  return [...(open.data ?? []), ...(closed.data ?? [])] as unknown as ChequeRow[];
}

const uuid = z.string().uuid();
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter the date");

async function call(fn: string, args: Record<string, unknown>, id: string, action: string): Promise<Result> {
  const ctx = await getUserContext();
  const { error } = await createClient().rpc(fn, args);
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), "Could not save") };
  await writeAuditLog({ ctx, action, tableName: "cheque_diary", recordId: id, newValues: args });
  for (const p of ["/accounting/cheques", "/accounting/receipts", "/accounting/ar", "/daily"]) revalidatePath(p);
  return { success: true };
}

export async function depositCheque(id: string, input: { account_id: string; date: string; ref?: string }): Promise<Result> {
  const p = z.object({ id: uuid, account_id: z.string().uuid("Choose the bank account"), date, ref: z.string().max(60).optional() }).safeParse({ id, ...input });
  if (!p.success) return { success: false, error: p.error.issues[0]?.message };
  return call("deposit_cheque", { p_id: id, p_account: p.data.account_id, p_date: p.data.date, p_ref: p.data.ref ?? null }, id, "UPDATE");
}

export async function clearCheque(id: string, clearedOn: string): Promise<Result> {
  const p = z.object({ id: uuid, d: date }).safeParse({ id, d: clearedOn });
  if (!p.success) return { success: false, error: p.error.issues[0]?.message };
  return call("clear_cheque", { p_id: id, p_date: clearedOn }, id, "POST");
}

export async function returnCheque(id: string, input: { action: "REPRESENT" | "BOUNCE" | "GIVE_BACK"; date: string; reason: string; charges?: number; charge_party?: boolean }): Promise<Result> {
  const p = z.object({ id: uuid, action: z.enum(["REPRESENT", "BOUNCE", "GIVE_BACK"]), date, reason: z.string().trim().min(5, "Give the reason").max(300),
    charges: z.number().min(0).max(100000).optional(), charge_party: z.boolean().optional() }).safeParse({ id, ...input });
  if (!p.success) return { success: false, error: p.error.issues[0]?.message };
  const d = p.data;
  return call("return_cheque", { p_id: id, p_action: d.action, p_date: d.date, p_reason: d.reason, p_charges: d.charges ?? 0, p_charge_party: d.charge_party ?? false }, id, "POST");
}
