import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import type { EntryType } from "@/lib/entries";

/** What a form sends along when it corrects an entry instead of making a new one. */
export type EditOf = { id: string; seen: string | null; reason: string | null; creditReason: string | null };

export function editOf(form: FormData): EditOf | null {
  const id = form.get("entry_id");
  if (typeof id !== "string" || !id) return null;
  const s = (k: string) => { const v = form.get(k); return typeof v === "string" && v.trim() ? v.trim() : null; };
  return { id, seen: s("entry_seen"), reason: s("entry_reason"), creditReason: s("entry_credit_reason") };
}

export type AmendResult = { number: string; reposted: boolean; freed: number };

/** Corrects an entry in one database transaction: rights, reversal and new posting are all in amend_entry (migration 084). */
export async function amendEntry(type: EntryType, edit: EditOf, header: Record<string, unknown>, lines: Record<string, unknown>[] | null): Promise<AmendResult> {
  const { data, error } = await createClient().rpc("amend_entry", {
    p_type: type, p_id: edit.id, p_header: header, p_lines: lines, p_reason: edit.reason, p_seen: edit.seen, p_credit_reason: edit.creditReason,
  });
  if (error) throw new Error(dbErrorMessage(new Error(error.message), "Could not save the correction"));
  const r = data as { number: string; reposted: boolean; freed: number | string | null };
  return { number: r.number, reposted: r.reposted, freed: Number(r.freed ?? 0) };
}
