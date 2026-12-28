"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { getUserContext, writeAuditLog } from "./context";
import { dbErrorMessage } from "@/lib/db-error";
import type { CreditExcess, CreditExcessSale, CreditPosition } from "@/lib/credit";

export type CreditHold = {
  invoice_id: string; invoice_number: string; invoice_date: string; amount: number; party_id: string; party_name: string; credit_limit: number;
  cash_only: boolean; used: number; uncleared: number; overdue: number; oldest_due: string | null; dues_after: number; over_by: number;
};
const numbers = <T extends object>(row: T, keys: string[]): T =>
  Object.fromEntries(Object.entries(row).map(([k, v]) => [k, keys.includes(k) && v !== null ? Number(v) : v])) as T;
const POSITION = ["credit_limit", "balance", "uncleared", "used", "available", "overdue"];

/** Every customer's limit, dues and what is left. */
export async function getCreditPositions(): Promise<CreditPosition[]> {
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_credit_positions").order("party_name").limit(10000);
  if (error) throw new Error(error.message);
  return ((data ?? []) as CreditPosition[]).map((r) => numbers(r, POSITION));
}

/** Customers over their limit at the end of a day (no day = with everything booked), the largest first. */
export async function getCreditExcess(asOf?: string): Promise<CreditExcess[]> {
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_credit_excess", { p_as_of: asOf ?? null }).order("over_by", { ascending: false }).order("party_id").limit(1000);
  if (error) throw new Error(error.message);
  return ((data ?? []) as CreditExcess[]).map((r) => numbers(r, ["credit_limit", "used", "over_by", "days_over", "sales_over", "sales_extra"]));
}

/** The posted invoices of a period that went over a limit. */
export async function getCreditExcessSales(from: string, to: string): Promise<CreditExcessSale[]> {
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_credit_excess_sales", { p_from: from, p_to: to })
    .order("invoice_date", { ascending: false }).order("invoice_number", { ascending: false }).limit(1000);
  if (error) throw new Error(error.message);
  return ((data ?? []) as CreditExcessSale[]).map((r) => numbers(r, ["amount", "credit_limit", "dues_before", "dues_after", "extra_credit"]));
}

/** Draft invoices of cash-only customers that cannot be posted until an admin approves them. */
export async function getCreditHolds(): Promise<CreditHold[]> {
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_credit_holds").order("invoice_date");
  if (error) throw new Error(error.message);
  return ((data ?? []) as CreditHold[]).map((r) => numbers(r, ["amount", "credit_limit", "used", "uncleared", "overdue", "dues_after", "over_by"]));
}

/** One party's position, for the invoice and order forms. Null when it cannot be read (the check at posting still applies). */
export async function loadCreditPosition(partyId: string): Promise<CreditPosition | null> {
  try {
    await getUserContext();
    const { data, error } = await createClient().rpc("rpt_credit_positions", { p_party: partyId });
    if (error) throw new Error(error.message);
    const row = (data as CreditPosition[] | null)?.[0];
    return row ? numbers(row, POSITION) : null;
  } catch (e) { console.error("[credit] position:", e); return null; }
}

/** Super Admin / Branch Admin only (enforced in the database). Covers this invoice at the amount owed now. */
export async function approveCreditOverride(invoiceId: string, reason: string): Promise<{ success: boolean; error?: string }> {
  const ctx = await getUserContext();
  const { error } = await createClient().rpc("approve_credit_override", { p_invoice_id: invoiceId, p_reason: reason });
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), "Could not save") };
  await writeAuditLog({ ctx, action: "OVERRIDE", tableName: "credit_approvals", recordId: invoiceId, newValues: { reason }, reason });
  for (const p of ["/sales/credit", "/sales/invoices", "/daily"]) revalidatePath(p);
  return { success: true };
}
