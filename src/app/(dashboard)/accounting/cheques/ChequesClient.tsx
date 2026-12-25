"use client";

import { useMemo, useState, useTransition } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { X } from "lucide-react";
import { clearCheque, depositCheque, returnCheque, type ChequeRow } from "@/actions/cheques";
import LookupSelect, { accountOptions } from "@/components/forms/LookupSelect";
import { CHEQUE_LABEL, CHEQUE_TABS, chequeNote, type ChequeTab } from "@/lib/receipts";
import { cn, formatCurrency, formatDate } from "@/lib/utils";

const IN_TAB: Record<ChequeTab, string[]> = { hand: ["RECEIVED"], deposited: ["DEPOSITED"], cleared: ["CLEARED"], returned: ["BOUNCED", "GIVEN_BACK"] };
const TITLE: Record<ChequeTab, string> = { hand: "In hand", deposited: "Deposited", cleared: "Cleared", returned: "Bounced / given back" };
const EMPTY: Record<ChequeTab, string> = {
  hand: "No cheques in hand. A cheque appears here when its receipt is posted.", deposited: "No cheques are waiting for the bank.",
  cleared: "No cleared cheques yet.", returned: "No cheques have bounced or been given back.",
};
type Act = "deposit" | "clear" | "return" | "giveback";
type Bank = { id: string; code: string; name: string };

export default function ChequesClient({ initialTab, rows, banks, today, canWrite }: { initialTab: ChequeTab; rows: ChequeRow[]; banks: Bank[]; today: string; canWrite: boolean }) {
  const router = useRouter();
  const [tab, setTab] = useState<ChequeTab>(initialTab);
  const [q, setQ] = useState("");
  const [act, setAct] = useState<{ row: ChequeRow; kind: Act } | null>(null);

  const total = (t: ChequeTab) => rows.filter((r) => IN_TAB[t].includes(r.status)).reduce((s, r) => s + Number(r.amount), 0);
  const count = (t: ChequeTab) => rows.filter((r) => IN_TAB[t].includes(r.status)).length;
  const shown = useMemo(() => {
    const t = q.trim().toLowerCase();
    return rows.filter((r) => IN_TAB[tab].includes(r.status) && (!t || [r.party_name, r.cheque_no, r.receipt_no, r.mr_no, r.bank_name, r.deposit_ref].some((x) => x?.toLowerCase().includes(t))));
  }, [rows, tab, q]);

  return (
    <div className="space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Cheque Diary</h1>
          <p className="page-subtitle">Cheques and demand drafts received. The money counts as in the bank only once a cheque is marked cleared.</p>
        </div>
        <Link href="/accounting/receipts" className="btn-secondary">Receipts</Link>
      </div>

      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
        {(["hand", "deposited"] as const).map((t) => (
          <div key={t} className="card p-4">
            <div className="text-xs text-ink-muted">{t === "hand" ? "In hand, not deposited" : "Deposited, waiting for the bank"}</div>
            <div className="text-xl font-bold text-navy-950">{formatCurrency(total(t))}</div>
          </div>
        ))}
      </div>

      <div className="card p-4 flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div className="flex flex-wrap gap-2" role="tablist">
          {CHEQUE_TABS.map((t) => (
            <button key={t} role="tab" aria-selected={tab === t} onClick={() => setTab(t)}
              className={cn("rounded-full border px-3 py-1.5 text-xs font-medium", tab === t ? "border-navy-950 bg-navy-950 text-white" : "border-surface-border bg-surface-subtle text-ink-muted hover:border-navy-700")}>
              {TITLE[t]} ({count(t)})
            </button>
          ))}
        </div>
        <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Party, cheque no., receipt or MR no." className="form-input w-full text-sm sm:w-72" aria-label="Search cheques" />
      </div>

      <div className="card overflow-x-auto">
        {shown.length === 0 ? <p className="py-16 text-center text-sm text-ink-muted">{q ? "Nothing matches the search." : EMPTY[tab]}</p> : (
          <table className="data-table">
            <thead><tr><th>Cheque</th><th>Party</th><th>Receipt</th><th className="text-right">Amount</th><th>{tab === "hand" ? "Received" : tab === "deposited" ? "Deposited" : tab === "cleared" ? "Cleared" : "Returned"}</th><th>Note</th>{canWrite && (tab === "hand" || tab === "deposited") && <th></th>}</tr></thead>
            <tbody>
              {shown.map((r) => {
                const note = chequeNote(r, today);
                const on = tab === "hand" ? r.received_date : tab === "deposited" ? r.deposit_date : tab === "cleared" ? r.cleared_date : r.closed_date;
                return (
                  <tr key={r.id}>
                    <td><div className="font-mono text-sm">{r.cheque_no}</div><div className="text-xs text-ink-muted">{[r.bank_name, r.bank_branch].filter(Boolean).join(", ")} · dated {formatDate(r.cheque_date)}</div></td>
                    <td><div className="text-sm font-medium">{r.party_name}</div>{r.party_phone && <div className="text-xs text-ink-muted">{r.party_phone}</div>}</td>
                    <td><div className="font-mono text-xs">{r.receipt_no}</div>{r.mr_no && <div className="text-xs text-ink-muted">MR {r.mr_no}</div>}</td>
                    <td className="text-right font-mono font-semibold">{formatCurrency(Number(r.amount))}</td>
                    <td className="text-sm">{on ? formatDate(on) : "—"}{r.deposit_account_name && tab !== "returned" && <div className="text-xs text-ink-muted">{[r.deposit_account_name, r.deposit_ref && `slip ${r.deposit_ref}`].filter(Boolean).join(" · ")}</div>}</td>
                    <td className="max-w-[260px] text-xs">
                      {note.text && <div className={note.tone === "bad" ? "font-medium text-red-700" : note.tone === "warn" ? "font-medium text-amber-700" : "text-ink-muted"}>{note.text}</div>}
                      {tab === "returned" && <div>{CHEQUE_LABEL[r.status]}: {r.close_reason}</div>}
                      {tab === "returned" && r.released_allocations.length > 0 && <div className="text-ink-muted">Open again: {r.released_allocations.map((a) => `${a.invoice_number} (${formatCurrency(Number(a.amount))})`).join(", ")}</div>}
                      {r.times_returned > 0 && tab !== "returned" && <div className="text-red-700">Returned {r.times_returned === 1 ? "once" : `${r.times_returned} times`}: {r.close_reason}</div>}
                      {Number(r.bank_charges) > 0 && <div className="text-ink-muted">Bank charges {formatCurrency(Number(r.bank_charges))}</div>}
                    </td>
                    {canWrite && tab === "hand" && <td className="whitespace-nowrap text-right">
                      <button className="btn-ghost btn-sm" onClick={() => setAct({ row: r, kind: "giveback" })}>Give back</button>
                      <button className="btn-primary btn-sm ml-2" disabled={r.cheque_date > today || r.valid_until < today} onClick={() => setAct({ row: r, kind: "deposit" })}>Deposit</button>
                    </td>}
                    {canWrite && tab === "deposited" && <td className="whitespace-nowrap text-right">
                      <button className="btn-ghost btn-sm" onClick={() => setAct({ row: r, kind: "deposit" })}>Correct</button>
                      <button className="btn-secondary btn-sm ml-2" onClick={() => setAct({ row: r, kind: "return" })}>Returned</button>
                      <button className="btn-primary btn-sm ml-2" onClick={() => setAct({ row: r, kind: "clear" })}>Cleared</button>
                    </td>}
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>

      {act && <ChequeDialog {...act} banks={banks} today={today} onClose={() => setAct(null)} onDone={() => { setAct(null); router.refresh(); }} />}
    </div>
  );
}

function ChequeDialog({ row, kind, banks, today, onClose, onDone }: { row: ChequeRow; kind: Act; banks: Bank[]; today: string; onClose: () => void; onDone: () => void }) {
  const [date, setDate] = useState(kind === "deposit" && row.deposit_date ? row.deposit_date : today);
  const [account, setAccount] = useState(row.deposit_account_id ?? (banks.length === 1 ? banks[0].id : ""));
  const [ref, setRef] = useState(row.deposit_ref ?? "");
  const [again, setAgain] = useState(true);
  const [reason, setReason] = useState("");
  const [charges, setCharges] = useState("");
  const [toParty, setToParty] = useState(false);
  const [error, setError] = useState("");
  const [busy, start] = useTransition();
  const title = { deposit: row.status === "DEPOSITED" ? "Correct the deposit" : "Deposit the cheque", clear: "Cheque cleared", return: "Returned by the bank", giveback: "Give the cheque back" }[kind];

  function save(e: React.FormEvent) {
    e.preventDefault(); setError("");
    start(async () => {
      const r = kind === "deposit" ? await depositCheque(row.id, { account_id: account, date, ref })
        : kind === "clear" ? await clearCheque(row.id, date)
        : await returnCheque(row.id, { action: kind === "giveback" ? "GIVE_BACK" : again ? "REPRESENT" : "BOUNCE", date, reason, charges: kind === "return" ? Number(charges) || 0 : 0, charge_party: toParty });
      if (!r.success) { setError(r.error ?? "Could not save"); return; }
      toast.success(`Cheque ${row.cheque_no}: ${kind === "deposit" ? "deposit recorded" : kind === "clear" ? "cleared, money is in the bank" : kind === "giveback" ? "given back" : again ? "back in hand, to deposit again" : "bounced"}.`);
      onDone();
    });
  }

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-label={title}>
      <form onSubmit={save} className="max-h-[90vh] w-full max-w-lg overflow-auto rounded-lg bg-white shadow-xl">
        <div className="flex items-center justify-between border-b border-surface-border px-5 py-3">
          <div><div className="font-semibold">{title}</div><div className="text-xs text-ink-muted">{row.cheque_no} · {row.party_name} · {formatCurrency(Number(row.amount))}</div></div>
          <button type="button" onClick={onClose} aria-label="Close"><X size={18} /></button>
        </div>
        <div className="space-y-4 p-5">
          {error && <div role="alert" className="rounded border border-red-200 bg-red-50 p-3 text-sm text-red-800">{error}</div>}
          {kind === "deposit" && <div><label className="form-label">Bank account *</label><LookupSelect value={account} onChange={setAccount} options={accountOptions(banks)} required aria-label="Bank account" emptyText="Add a bank account first" /></div>}
          <div>
            <label className="form-label" htmlFor="cheque-date">{{ deposit: "Deposit date", clear: "Date the money was credited", return: "Date the bank returned it", giveback: "Date given back" }[kind]} *</label>
            <input id="cheque-date" type="date" className="form-input w-full" value={date} max={today} onChange={(e) => setDate(e.target.value)} required />
          </div>
          {kind === "deposit" && <div><label className="form-label" htmlFor="cheque-slip">Deposit slip no.</label><input id="cheque-slip" className="form-input w-full" value={ref} maxLength={60} onChange={(e) => setRef(e.target.value)} /></div>}
          {(kind === "return" || kind === "giveback") && <div><label className="form-label" htmlFor="cheque-reason">Reason *</label>
            <input id="cheque-reason" className="form-input w-full" value={reason} onChange={(e) => setReason(e.target.value)} required minLength={5} placeholder={kind === "return" ? "As on the return memo, e.g. Funds insufficient" : "e.g. Party paid in cash instead"} /></div>}
          {kind === "return" && <>
            <fieldset className="space-y-2 text-sm">
              <legend className="form-label">What happens now?</legend>
              <label className="flex items-start gap-2"><input type="radio" name="next" checked={again} onChange={() => setAgain(true)} className="mt-1" /><span>Deposit it again later<span className="block text-xs text-ink-muted">The cheque goes back to &quot;In hand&quot;. The party&apos;s dues do not change.</span></span></label>
              <label className="flex items-start gap-2"><input type="radio" name="next" checked={!again} onChange={() => setAgain(false)} className="mt-1" /><span>Bounced for good<span className="block text-xs text-ink-muted">The party owes {formatCurrency(Number(row.amount))} again and the invoices it had settled open again.</span></span></label>
            </fieldset>
            <div><label className="form-label" htmlFor="cheque-charges">Bank charges (₹)</label><input id="cheque-charges" type="number" min={0} step="0.01" className="form-input w-full" value={charges} onChange={(e) => setCharges(e.target.value)} /></div>
            {Number(charges) > 0 && <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={toParty} onChange={(e) => setToParty(e.target.checked)} />Charge this to the party (otherwise it is our expense)</label>}
          </>}
          {kind === "giveback" && <p className="text-xs text-ink-muted">The party owes {formatCurrency(Number(row.amount))} again and the invoices it had settled open again.</p>}
        </div>
        <div className="flex justify-end gap-2 border-t border-surface-border px-5 py-3">
          <button type="button" className="btn-ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="btn-primary" disabled={busy || (kind === "deposit" && !account)}>{busy ? "Saving…" : "Save"}</button>
        </div>
      </form>
    </div>
  );
}
