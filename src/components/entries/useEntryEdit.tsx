"use client";

import { useState, useTransition } from "react";
import { AlertTriangle, Pencil } from "lucide-react";
import { toast } from "sonner";
import { getEntryForEdit } from "@/actions/entries";
import { formatCurrency } from "@/lib/utils";
import { cancelledText, type EntryForEdit, type EntryType } from "@/lib/entries";

/** A form that can also correct an existing entry: which one, why, and what to send along. */
export function useEntryEdit(type: EntryType) {
  const [entry, setEntry] = useState<EntryForEdit | null>(null);
  const [reason, setReason] = useState("");
  const [opening, start] = useTransition();
  const posted = !!entry && entry.status !== "DRAFT";
  return {
    type, entry, reason, setReason, posted, opening,
    /** Loads the entry as it is now, then lets the form fill itself. */
    open(id: string, fill: (e: EntryForEdit) => void) {
      start(async () => {
        const res = await getEntryForEdit(type, id);
        if (!res.entry) { toast.error(res.error ?? "Could not open the entry"); return; }
        setReason(""); setEntry(res.entry); fill(res.entry);
      });
    },
    close() { setEntry(null); setReason(""); },
    /** What the save action needs; null (with a message) when the reason is missing. */
    details(creditReason: string | null = null) {
      if (!entry) return undefined;
      if (posted && reason.trim().length < 5) { toast.error("Write the reason for the correction (at least 5 letters)."); return null; }
      return { id: entry.id, seen: entry.seen, reason: reason.trim() || null, creditReason };
    },
    /** The same for actions that take a FormData. */
    apply(fd: FormData): boolean {
      const d = this.details();
      if (d === null) return false;
      if (d) { fd.set("entry_id", d.id); fd.set("entry_seen", d.seen); fd.set("entry_reason", d.reason ?? ""); }
      return true;
    },
  };
}
export type EntryEdit = ReturnType<typeof useEntryEdit>;

export function correctedToast(number: string | undefined, freed?: number) {
  toast.success(`${number ?? "Entry"} corrected`, freed ? { description: `${formatCurrency(freed)} no longer fits and is free on the party's account.`, duration: 10000 } : undefined);
}

/** On top of the form while an entry is being corrected. */
export function EditBanner({ edit, effect = "stock and accounts follow the corrected figures" }: {
  edit: EntryEdit;
  /** what a correction of a posted entry does, for entries that move no stock and no money */ effect?: string;
}) {
  if (!edit.entry) return null;
  return (
    <div className="space-y-2 rounded-lg border border-amber-300 bg-amber-50 p-3 text-sm text-amber-900">
      <p className="flex items-start gap-2"><Pencil className="mt-0.5 h-4 w-4 shrink-0" />
        <span>Correcting <b className="font-mono">{edit.entry.number}</b>. {edit.posted
          ? edit.entry.status === "APPROVED" && edit.type === "stock_transfers" ? "It keeps its number and goes back to draft, because it was approved with the old figures: approve it again before the goods leave."
            : `It keeps its number; ${effect}. The Audit Log keeps the old and the new values.`
          : "It is not posted yet, so nothing in stock or accounts changes."}</span></p>
      {edit.entry.blocker && (
        <p className="flex items-start gap-2 font-medium"><AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" />
          <span>Goods, amounts and party can no longer be changed: {edit.entry.blocker}. Remarks and references still can.</span></p>
      )}
      {edit.posted && (
        <div>
          <label className="form-label" htmlFor="entry-reason">Reason for the correction *</label>
          <input id="entry-reason" value={edit.reason} onChange={(e) => edit.setReason(e.target.value)} maxLength={500} placeholder="e.g. quantity typed wrongly" className="form-input w-full bg-white" />
        </div>
      )}
    </div>
  );
}

/** Under the status of a row: who cancelled it and why, or that it was corrected. */
export function EntryNote({ row }: { row: { cancelled_by_name?: string | null; cancelled_at?: string | null; cancel_reason?: string | null; corrected_at?: string | null; status?: string } }) {
  const text = row.status === "CANCELLED" ? cancelledText(row) : null;
  if (text) return <p className="mt-1 max-w-[220px] whitespace-normal text-[11px] leading-snug text-ink-muted">{text}</p>;
  if (row.corrected_at) return <p className="mt-1 text-[11px] text-ink-muted">Corrected</p>;
  return null;
}
