"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext } from "./context";
import { ENTRY_TYPES, NO_RIGHT, defaultRight, type EntryForEdit, type EntryRight, type EntryRights, type EntryType } from "@/lib/entries";

/** Entries with a form of their own that opens them by getEntryForEdit; master data is edited on its own screens. */
const TABLES: Partial<Record<EntryType, { num: string; lines?: string; fk?: string }>> = {
  sales_invoices:    { num: "invoice_number",     lines: "sales_invoice_lines",    fk: "invoice_id" },
  purchase_invoices: { num: "invoice_number",     lines: "purchase_invoice_lines", fk: "invoice_id" },
  sales_orders:      { num: "order_number",       lines: "sales_order_lines",      fk: "so_id" },
  purchase_orders:   { num: "po_number",          lines: "purchase_order_lines",   fk: "po_id" },
  sales_quotations:  { num: "quotation_number",   lines: "sales_quotation_lines",  fk: "quotation_id" },
  journal_vouchers:  { num: "voucher_no",         lines: "journal_voucher_lines",  fk: "voucher_id" },
  payment_receipts:  { num: "receipt_no" },
  credit_notes:      { num: "credit_note_number" },
  purchase_returns:  { num: "return_number" },
  memo_purchases:    { num: "memo_no",            lines: "memo_purchase_lines",    fk: "memo_id" },
  stock_transfers:   { num: "transfer_no",        lines: "stock_transfer_items",   fk: "transfer_id" },
  stock_adjustments: { num: "adjustment_no" },
  stock_journals:    { num: "journal_no",         lines: "stock_journal_lines",    fk: "journal_id" },
  gate_passes:       { num: "gate_pass_no" },
  cf_claims:         { num: "claim_no" },
  sales_return_requests: { num: "request_no",     lines: "sales_return_request_lines", fk: "request_id" },
  sale_challans:     { num: "challan_no",         lines: "sale_challan_lines",     fk: "challan_id" },
  delivery_challans: { num: "challan_number",     lines: "delivery_challan_items", fk: "challan_id" },
};
const isType = (t: string): t is EntryType => ENTRY_TYPES.some((x) => x.type === t);

/** What the signed-in user may do with each kind of entry. */
export async function getMyEntryRights(): Promise<EntryRights> {
  const { data, error } = await createClient().rpc("my_entry_rights");
  if (error) {
    console.error("[entries] rights:", error.message);      // no buttons rather than no page
    return Object.fromEntries(ENTRY_TYPES.map((t) => [t.type, NO_RIGHT])) as EntryRights;
  }
  return data as EntryRights;
}

/** An entry with its items as stored, for the form that corrects it. */
export async function getEntryForEdit(type: EntryType, id: string): Promise<{ entry?: EntryForEdit; error?: string }> {
  try {
    const t = isType(type) ? TABLES[type] : undefined;
    if (!t) return { error: "Unknown entry type" };
    const supabase = createClient(), ctx = await getUserContext();
    const [head, lines, block] = await Promise.all([
      supabase.from(type).select("*").eq("id", id).eq("tenant_id", ctx.tenantId).maybeSingle(),
      t.lines ? supabase.from(t.lines).select("*").eq(t.fk!, id).order("line_no") : Promise.resolve({ data: [], error: null }),
      supabase.rpc("entry_blocker", { p_type: type, p_id: id }),
    ]);
    const err = head.error ?? lines.error ?? block.error;
    if (err) return { error: dbErrorMessage(new Error(err.message), "Could not open the entry") };
    if (!head.data) return { error: "Entry not found" };
    return { entry: { id, number: String(head.data[t.num]), status: String(head.data.status), seen: String(head.data.updated_at),
      blocker: head.data.status === "DRAFT" ? null : ((block.data as string | null) ?? null), header: head.data, lines: lines.data ?? [] } };
  } catch (e) {
    return { error: e instanceof Error ? e.message : "Could not open the entry" };
  }
}

export type EntryState = { success: true; number: string; freed: number } | { success: false; error: string };

/** Stock and accounts are reversed; the entry stays in the list as cancelled, with who and why. A master record is archived. */
export async function cancelEntry(type: EntryType, id: string, reason: string): Promise<EntryState> {
  const { data, error } = await createClient().rpc("cancel_entry", { p_type: type, p_id: id, p_reason: reason });
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), "Could not cancel the entry") };
  revalidatePath("/", "layout");                              // stock, dues and reports change with it
  const r = data as { number: string; freed: number | string };
  return { success: true, number: r.number, freed: Number(r.freed) };
}

/** Drafts, and master data that was never used. */
export async function deleteEntry(type: EntryType, id: string, reason?: string): Promise<EntryState> {
  const { data, error } = await createClient().rpc("delete_entry", { p_type: type, p_id: id, p_reason: reason?.trim() || null });
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), "Could not delete the entry") };
  revalidatePath("/", "layout");
  return { success: true, number: data as string, freed: 0 };
}

/** An archived master record is in use again. */
export async function restoreEntry(type: EntryType, id: string): Promise<EntryState> {
  const { data, error } = await createClient().rpc("restore_entry", { p_type: type, p_id: id });
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), "Could not restore the record") };
  revalidatePath("/", "layout");
  return { success: true, number: data as string, freed: 0 };
}

// ─── Admin: the rights of each user ───────────────────────────
/** Rights set by hand, user id -> type -> right. A type that is missing follows the user's role. */
export async function getEntryRights(): Promise<Record<string, Partial<EntryRights>>> {
  const ctx = await getUserContext();
  const { data, error } = await createClient().from("entry_rights").select("user_id, entry_type, can_edit, can_cancel, can_delete").eq("tenant_id", ctx.tenantId);
  if (error) throw new Error(dbErrorMessage(new Error(error.message), "Could not load the rights"));
  const out: Record<string, Partial<EntryRights>> = {};
  for (const r of data ?? []) (out[r.user_id] ??= {})[r.entry_type as EntryType] = { edit: r.can_edit, cancel: r.can_cancel, delete: r.can_delete };
  return out;
}

/** Only what differs from what the user has now is stored, so a role change later still counts for the rest. */
export async function saveEntryRights(userId: string, role: string, rights: Partial<EntryRights>): Promise<{ success: boolean; error?: string }> {
  try {
    const now = (await getEntryRights())[userId] ?? {};
    const same = (a: EntryRight, b: EntryRight) => a.edit === b.edit && a.cancel === b.cancel && a.delete === b.delete;
    const changed = Object.fromEntries(Object.entries(rights).filter(([t, r]) => isType(t) && r && !same(r, now[t] ?? defaultRight(role, t))));
    if (!Object.keys(changed).length) return { success: true };
    const { error } = await createClient().rpc("save_entry_rights", { p_user: userId, p_rights: changed });
    if (error) return { success: false, error: dbErrorMessage(new Error(error.message), "Could not save the rights") };
    revalidatePath("/", "layout");
    return { success: true };
  } catch (e) {
    return { success: false, error: e instanceof Error ? e.message : "Could not save the rights" };
  }
}
