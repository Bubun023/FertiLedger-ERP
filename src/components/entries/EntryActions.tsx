"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Archive, ArchiveRestore, Ban, Loader2, Pencil, Trash2, X } from "lucide-react";
import { toast } from "sonner";
import { cancelEntry, deleteEntry, restoreEntry } from "@/actions/entries";
import { formatCurrency } from "@/lib/utils";
import { ENTRY_TYPES, entryChoices, isMaster, justAdded, type EntryRight, type EntryType } from "@/lib/entries";

const WHAT_CANCEL: Partial<Record<EntryType, string>> = {
  sales_invoices: "The goods come back into stock, the sale leaves the accounts and the GST registers, and money received on it stays on the party's account.",
  purchase_invoices: "The goods leave the stock, the purchase leaves the accounts and the GST registers. Not possible once any of the goods are sold or moved on.",
  payment_receipts: "The money leaves the cash / bank book and the invoices it settled are open again.",
  journal_vouchers: "The voucher leaves the accounts.",
  credit_notes: "The customer owes the amount again; goods that came back leave the stock again.",
  memo_purchases: "The goods leave the stock and no invoice is awaited any more. Not possible once any of the goods are sold or moved on.",
  stock_transfers: "The goods are back at the place they were sent from, and a transit loss is taken out of the accounts. Not possible once the receiving place has used them.",
  stock_adjustments: "The stock is as it was before, and the loss or gain leaves the accounts.",
  stock_journals: "What went out comes back and what came in leaves the stock. Not possible once the incoming goods are sold or moved on.",
  sale_challans: "The goods come back into stock where they left from. Not possible once a part is invoiced or came back: use Goods came back for what was returned.",
  delivery_challans: "A challan moves no stock, so nothing else changes.",
  gate_passes: "The goods and their document do not change; a new pass can be issued for the document.",
  cf_claims: "A claim books no money: a credit note or receipt already entered for it in Accounting stays.",
  sales_return_requests: "The quantities are free for another request. Not possible while a credit note stands on it.",
  purchase_returns: "We owe the supplier the amount again; goods sent back return to the stock.",
};

/** Edit / Archive / Restore / Delete of one master record. */
export function MasterActions({ type, id, name, active, createdAt, right, onEdit, onDone }: {
  type: EntryType; id: string; name: string; active: boolean; createdAt?: string | null; right: EntryRight | undefined; onEdit: () => void; onDone?: () => void;
}) {
  const own = active && justAdded(createdAt);
  return <EntryActions type={type} id={id} number={name} status={active ? "ACTIVE" : "ARCHIVED"} onEdit={onEdit} onDone={onDone}
    right={own && !right?.edit ? { edit: true, cancel: !!right?.cancel, delete: !!right?.delete } : right} />;
}

/** Edit / Cancel / Delete of one row. Each button shows only to users who were given the right (Admin, Users). */
export default function EntryActions({ type, id, number, status, right, onEdit, busy, onDone }: {
  type: EntryType; id: string; number: string; status: string; right: EntryRight | undefined; onEdit?: () => void; busy?: boolean;
  /** for a list that loads itself; other lists follow router.refresh() */
  onDone?: () => void;
}) {
  const may = entryChoices(type, status, right);
  const router = useRouter();
  const [restoring, start] = useTransition();
  const master = isMaster(type);
  function restore() {
    start(async () => {
      const r = await restoreEntry(type, id);
      if (!r.success) { toast.error(r.error); return; }
      toast.success(`${number} is in use again`); router.refresh(); onDone?.();
    });
  }
  const [ask, setAsk] = useState<"cancel" | "delete" | null>(null);
  const icon = "inline-flex items-center rounded p-1 text-ink-muted hover:bg-surface-subtle disabled:opacity-50";
  return (
    <>
      {may.edit && onEdit && (
        <button type="button" onClick={onEdit} disabled={busy} title="Edit" aria-label={`Edit ${number}`} className={`${icon} hover:text-ink`}><Pencil className="h-4 w-4" /></button>
      )}
      {may.cancel && (
        <button type="button" onClick={() => setAsk("cancel")} title={master ? "Archive" : "Cancel this entry"} aria-label={`${master ? "Archive" : "Cancel"} ${number}`} className={`${icon} hover:text-red-600`}>
          {master ? <Archive className="h-4 w-4" /> : <Ban className="h-4 w-4" />}</button>
      )}
      {may.restore && (
        <button type="button" onClick={restore} disabled={restoring} title="Restore" aria-label={`Restore ${number}`} className={`${icon} hover:text-ink`}><ArchiveRestore className="h-4 w-4" /></button>
      )}
      {may.delete && (
        <button type="button" onClick={() => setAsk("delete")} title={master ? "Delete (only if it was never used)" : "Delete this draft"} aria-label={`Delete ${number}`} className={`${icon} hover:text-red-600`}><Trash2 className="h-4 w-4" /></button>
      )}
      {ask && <ReasonDialog kind={ask} type={type} id={id} number={number} status={status} onClose={() => setAsk(null)} onDone={onDone} />}
    </>
  );
}

function ReasonDialog({ kind, type, id, number, status, onClose, onDone }: { kind: "cancel" | "delete"; type: EntryType; id: string; number: string; status: string; onClose: () => void; onDone?: () => void }) {
  const router = useRouter();
  const [reason, setReason] = useState("");
  const [error, setError] = useState("");
  const [busy, start] = useTransition();
  const one = ENTRY_TYPES.find((t) => t.type === type)!.one, cancel = kind === "cancel", master = isMaster(type);
  const verb = master && cancel ? "Archive" : cancel ? "Cancel" : "Delete";
  function go() {
    if (cancel && reason.trim().length < 5) { setError("Write the reason (at least 5 letters)."); return; }
    setError("");
    start(async () => {
      const res = cancel ? await cancelEntry(type, id, reason.trim()) : await deleteEntry(type, id, reason);
      if (!res.success) { setError(res.error); return; }
      toast.success(`${number} ${!cancel ? "deleted" : master ? "archived" : "cancelled"}`, res.freed > 0 && type !== "payment_receipts"
        ? { description: `${formatCurrency(res.freed)} that was set against it is free on the party's account.`, duration: 10000 } : undefined);
      onClose();
      router.refresh();
      onDone?.();
    });
  }
  return (
    <div className="fixed inset-0 z-[60] flex items-center justify-center whitespace-normal bg-black/40 p-4 text-left" onClick={busy ? undefined : onClose}>
      <div role="dialog" aria-modal="true" aria-label={`${verb} ${number}`} className="w-full max-w-md rounded-xl bg-white p-5 shadow-xl" onClick={(e) => e.stopPropagation()}>
        <div className="flex items-start justify-between gap-3">
          <h2 className="text-base font-semibold text-ink">{verb} {one} <span className={master ? undefined : "font-mono text-sm"}>{number}</span>?</h2>
          <button type="button" onClick={onClose} disabled={busy} aria-label="Close" className="text-ink-muted hover:text-ink"><X className="h-5 w-5" /></button>
        </div>
        <p className="mt-2 text-sm text-ink-muted">
          {master ? (cancel
            ? "It can no longer be chosen on new entries. Old entries keep it, and it can be restored at any time."
            : "Only a record that was never used can be deleted. The Audit Log keeps what was in it and who deleted it.")
            : cancel ? <>{status !== "DRAFT" && WHAT_CANCEL[type] ? `${WHAT_CANCEL[type]} ` : ""}It stays in the list as cancelled, with its number, your name and the reason.</>
            : "The draft is removed from the list. The Audit Log keeps what was in it and who deleted it."}
        </p>
        <label className="form-label mt-4" htmlFor="entry-why">Reason{cancel ? " *" : " (optional)"}</label>
        <textarea id="entry-why" rows={2} autoFocus value={reason} onChange={(e) => setReason(e.target.value)} maxLength={500} className="form-input w-full" />
        {error && <p role="alert" className="mt-2 rounded-lg border border-red-200 bg-red-50 p-2 text-sm text-red-700">{error}</p>}
        <div className="mt-4 flex justify-end gap-2">
          <button type="button" onClick={onClose} disabled={busy} className="btn border border-surface-border text-ink-muted hover:bg-surface-subtle">Keep it</button>
          <button type="button" onClick={go} disabled={busy} className="btn flex items-center gap-2 bg-red-600 text-white hover:bg-red-700 disabled:opacity-50">
            {busy && <Loader2 className="h-4 w-4 animate-spin" />}{master ? `${verb} ${one}` : cancel ? `Cancel ${one}` : "Delete draft"}
          </button>
        </div>
      </div>
    </div>
  );
}
