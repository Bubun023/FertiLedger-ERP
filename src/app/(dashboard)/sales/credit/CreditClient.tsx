"use client";

import { useMemo, useState, useTransition } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, X } from "lucide-react";
import { approveCreditOverride, type CreditHold } from "@/actions/credit";
import { CREDIT_LABEL, extraPercent, type CreditExcess, type CreditExcessSale, type CreditPosition } from "@/lib/credit";
import { downloadCsv } from "@/lib/csv-export";
import { cn, formatCurrency, formatDate, formatDateTime } from "@/lib/utils";

type Filter = "ALL" | "OVER" | "NEAR" | "OVERDUE" | "NO_LIMIT";
const FILTERS: [Filter, string][] = [["ALL", "All"], ["OVER", "Over the limit"], ["NEAR", "Near the limit"], ["OVERDUE", "Past due date"], ["NO_LIMIT", "No limit set"]];
const fits = (p: CreditPosition, f: Filter) => f === "ALL" || (f === "OVERDUE" ? p.overdue > 0 : p.status === f);

const sum = <T,>(rows: T[], f: (r: T) => number) => rows.reduce((a, r) => a + f(r), 0);

export default function CreditClient({ holds, positions, excess, sales, from, to, isAdmin }: {
  holds: CreditHold[]; positions: CreditPosition[]; excess: CreditExcess[]; sales: CreditExcessSale[]; from: string; to: string; isAdmin: boolean;
}) {
  const router = useRouter();
  const [filter, setFilter] = useState<Filter>("ALL");
  const [q, setQ] = useState("");
  const [approving, setApproving] = useState<CreditHold | null>(null);
  const shown = useMemo(() => {
    const t = q.trim().toLowerCase();
    return positions.filter((p) => fits(p, filter) && (!t || p.party_name.toLowerCase().includes(t) || p.phone?.includes(t))).sort((a, b) => b.used - a.used);
  }, [positions, filter, q]);

  return (
    <div className="space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Credit Control</h1>
          <p className="page-subtitle">A sale over the credit limit is posted with a warning and recorded here. Only cash-only customers need an admin&apos;s approval. Limits are set in Master Data, Parties.</p>
        </div>
      </div>

      <section className="card overflow-x-auto" aria-label="Extra credit in use">
        <div className="flex flex-wrap items-center justify-between gap-2 border-b border-surface-border px-4 py-3">
          <h2 className="font-semibold">Extra credit in use ({excess.length}){excess.length > 0 && <span className="font-normal text-ink-muted"> · {formatCurrency(sum(excess, (e) => e.over_by))} over the limits</span>}</h2>
          {excess.length > 0 && <button type="button" className="btn-secondary btn-sm flex items-center gap-1" onClick={() => downloadCsv(`extra-credit-${to}.csv`,
            ["Customer", "Phone", "Limit", "Owes", "Extra credit", "% of limit", "Over since", "Days", "Invoices over the limit", "Extra credit given by them"],
            excess.map((e) => [e.party_name, e.phone, e.cash_only ? "Cash only" : e.credit_limit, e.used, e.over_by, extraPercent(e), e.over_since, e.days_over, e.sales_over, e.sales_extra]))}><Download className="h-4 w-4" />CSV</button>}
        </div>
        {excess.length === 0 ? <p className="px-4 py-8 text-center text-sm text-ink-muted">No customer is over the credit limit.</p> : (
          <table className="data-table stack-phone">
            <thead><tr><th>Customer</th><th className="text-right">Limit</th><th className="text-right">Owes</th><th className="text-right">Extra credit</th><th>Over since</th><th className="text-right">Invoices over the limit</th></tr></thead>
            <tbody>
              {excess.map((e) => { const pct = extraPercent(e); return (
                <tr key={e.party_id}>
                  <td className="text-sm font-medium">{e.party_name}{e.phone && <div className="text-xs font-normal text-ink-muted">{e.phone}</div>}</td>
                  <td data-label="Limit" className="text-right font-mono">{e.cash_only ? "Cash only" : formatCurrency(e.credit_limit)}</td>
                  <td data-label="Owes" className="text-right font-mono">{formatCurrency(e.used)}</td>
                  <td data-label="Extra credit" className="text-right font-mono font-semibold text-red-700"><div>{formatCurrency(e.over_by)}{pct !== null && <div className="text-xs font-normal">{pct}% of the limit</div>}</div></td>
                  <td data-label="Over since" className="text-sm"><div>{formatDate(e.over_since)}<div className="text-xs text-ink-muted">{e.days_over === 0 ? "today" : e.days_over === 1 ? "1 day" : `${e.days_over} days`}</div></div></td>
                  <td data-label="Invoices over the limit" className="text-right">{e.sales_over || "—"}</td>
                </tr>); })}
            </tbody>
          </table>
        )}
      </section>

      <section className="card overflow-x-auto" aria-label="Sales over the limit">
        <div className="flex flex-wrap items-center justify-between gap-2 border-b border-surface-border px-4 py-3">
          <h2 className="font-semibold">Sales over the limit ({sales.length})</h2>
          <form action="/sales/credit" className="flex flex-wrap items-center gap-2" key={`${from}|${to}`}>
            <input type="date" name="from" defaultValue={from} required aria-label="From" className="form-input text-sm" />
            <input type="date" name="to" defaultValue={to} required aria-label="To" className="form-input text-sm" />
            <button type="submit" className="btn-secondary btn-sm">Show</button>
            {sales.length > 0 && <button type="button" className="btn-secondary btn-sm flex items-center gap-1" onClick={() => downloadCsv(`sales-over-limit-${from}-${to}.csv`,
              ["Invoice", "Date", "Customer", "Limit", "Owed before", "Invoice amount", "Owed after", "Extra credit", "Posted by", "Posted at", "Approved by", "Reason"],
              sales.map((s) => [s.invoice_number, s.invoice_date, s.party_name, s.cash_only ? "Cash only" : s.credit_limit, s.dues_before, s.amount, s.dues_after, s.extra_credit, s.posted_by_name, formatDateTime(s.posted_at), s.approved_by_name, s.approval_reason]))}><Download className="h-4 w-4" />CSV</button>}
          </form>
        </div>
        {sales.length === 0 ? <p className="px-4 py-8 text-center text-sm text-ink-muted">No invoice of these days went over a limit.</p> : (
          <table className="data-table stack-phone">
            <thead><tr><th>Invoice</th><th>Customer</th><th className="text-right">Limit</th><th className="text-right">Owed before</th><th className="text-right">Invoice amount</th><th className="text-right">Extra credit</th><th>Posted by</th></tr></thead>
            <tbody>
              {sales.map((s) => (
                <tr key={s.invoice_id}>
                  <td><div className="font-mono text-xs">{s.invoice_number}</div><div className="text-xs text-ink-muted">{formatDate(s.invoice_date)}</div></td>
                  <td className="text-sm font-medium">{s.party_name}</td>
                  <td data-label="Limit" className="text-right font-mono">{s.cash_only ? "Cash only" : formatCurrency(s.credit_limit)}</td>
                  <td data-label="Owed before" className="text-right font-mono">{formatCurrency(s.dues_before)}</td>
                  <td data-label="Invoice amount" className="text-right font-mono">{formatCurrency(s.amount)}</td>
                  <td data-label="Extra credit" className="text-right font-mono font-semibold text-red-700">{formatCurrency(s.extra_credit)}</td>
                  <td data-label="Posted by" className="text-sm"><div>{s.posted_by_name ?? "—"}<div className="text-xs text-ink-muted">{formatDateTime(s.posted_at)}</div>
                    {s.approval_reason && <div className="text-xs text-ink-muted">Approved by {s.approved_by_name ?? "an admin"}: {s.approval_reason}</div>}</div></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      {holds.length > 0 && <section className="card overflow-x-auto" aria-label="Waiting for approval">
        <h2 className="border-b border-surface-border px-4 py-3 font-semibold">Cash-only customers: waiting for approval ({holds.length})</h2>
        {(
          <table className="data-table stack-phone">
            <thead><tr><th>Invoice</th><th>Customer</th><th className="text-right">Invoice amount</th><th className="text-right">Owes now</th><th className="text-right">Limit</th><th className="text-right">Over by</th><th></th></tr></thead>
            <tbody>
              {holds.map((h) => (
                <tr key={h.invoice_id}>
                  <td><div className="font-mono text-xs">{h.invoice_number}</div><div className="text-xs text-ink-muted">{formatDate(h.invoice_date)}</div></td>
                  <td className="text-sm font-medium">{h.party_name}{h.overdue > 0 && h.oldest_due && <div className="text-xs font-normal text-red-700">{formatCurrency(h.overdue)} past due since {formatDate(h.oldest_due)}</div>}</td>
                  <td data-label="Invoice amount" className="text-right font-mono">{formatCurrency(h.amount)}</td>
                  <td data-label="Owes now" className="text-right font-mono"><div>{formatCurrency(h.used)}{h.uncleared > 0 && <div className="text-xs text-ink-muted">{formatCurrency(h.uncleared)} in cheques</div>}</div></td>
                  <td data-label="Limit" className="text-right font-mono">{h.cash_only ? "Cash only" : formatCurrency(h.credit_limit)}</td>
                  <td data-label="Over by" className="text-right font-mono font-semibold text-red-700">{formatCurrency(h.over_by)}</td>
                  <td className="text-right">{isAdmin ? <button className="btn-primary btn-sm w-full justify-center sm:w-auto" onClick={() => setApproving(h)}>Approve</button> : <span className="text-xs text-ink-muted">Ask an admin</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>}

      <section className="space-y-3" aria-label="Customers">
        <div className="card flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between">
          <div className="flex flex-wrap gap-2">
            {FILTERS.map(([v, label]) => (
              <button key={v} aria-pressed={filter === v} onClick={() => setFilter(v)}
                className={cn("rounded-full border px-3 py-1.5 text-xs font-medium", filter === v ? "border-navy-950 bg-navy-950 text-white" : "border-surface-border bg-surface-subtle text-ink-muted hover:border-navy-700")}>
                {label} ({positions.filter((p) => fits(p, v)).length})
              </button>
            ))}
          </div>
          <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Customer or phone" aria-label="Search customers" className="form-input w-full text-sm sm:w-64" />
        </div>
        <div className="card overflow-x-auto">
          {shown.length === 0 ? <p className="py-12 text-center text-sm text-ink-muted">No customer matches.</p> : (
            <table className="data-table">
              <thead><tr><th>Customer</th><th className="text-right">Limit</th><th className="text-right">Owes</th><th className="text-right">Left</th><th className="text-right">Past due date</th><th>Status</th></tr></thead>
              <tbody>
                {shown.slice(0, 300).map((p) => (
                  <tr key={p.party_id}>
                    <td className="text-sm font-medium">{p.party_name}{p.phone && <div className="text-xs font-normal text-ink-muted">{p.phone}</div>}</td>
                    <td className="text-right font-mono">{p.cash_only ? "Cash only" : p.credit_limit > 0 ? formatCurrency(p.credit_limit) : "—"}</td>
                    <td className="text-right font-mono">{formatCurrency(p.used)}{p.uncleared > 0 && <div className="text-xs text-ink-muted">{formatCurrency(p.uncleared)} in cheques</div>}</td>
                    <td className={cn("text-right font-mono", (p.available ?? 0) < 0 && "text-red-700")}>{p.available === null ? "—" : formatCurrency(p.available)}</td>
                    <td className="text-right font-mono">{p.overdue > 0 ? <span className="text-red-700">{formatCurrency(p.overdue)}<span className="block text-xs">since {formatDate(p.oldest_due!)}</span></span> : "—"}</td>
                    <td><span className={cn("badge", p.status === "OVER" ? "badge-danger" : p.status === "NEAR" ? "badge-warning" : p.status === "WITHIN" ? "badge-success" : "badge-info")}>{CREDIT_LABEL[p.status]}</span></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          {shown.length > 300 && <p className="border-t border-surface-border p-3 text-center text-xs text-ink-muted">Showing the 300 who owe most of {shown.length}. Search to find others.</p>}
        </div>
      </section>

      {approving && <ApproveDialog hold={approving} onClose={() => setApproving(null)} onDone={() => { setApproving(null); router.refresh(); }} />}
    </div>
  );
}

function ApproveDialog({ hold, onClose, onDone }: { hold: CreditHold; onClose: () => void; onDone: () => void }) {
  const [reason, setReason] = useState("");
  const [error, setError] = useState("");
  const [busy, start] = useTransition();
  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-label="Approve over the credit limit">
      <form className="w-full max-w-lg rounded-lg bg-white shadow-xl" onSubmit={(e) => { e.preventDefault(); setError(""); start(async () => {
        const r = await approveCreditOverride(hold.invoice_id, reason);
        if (!r.success) { setError(r.error ?? "Could not save"); return; }
        toast.success(`${hold.invoice_number} approved. It can now be posted.`); onDone();
      }); }}>
        <div className="flex items-center justify-between border-b border-surface-border px-5 py-3">
          <div><div className="font-semibold">Approve over the credit limit</div><div className="text-xs text-ink-muted">{hold.invoice_number} · {hold.party_name}</div></div>
          <button type="button" onClick={onClose} aria-label="Close"><X size={18} /></button>
        </div>
        <div className="space-y-4 p-5">
          {error && <div role="alert" className="rounded border border-red-200 bg-red-50 p-3 text-sm text-red-800">{error}</div>}
          <p className="text-sm">With this invoice the customer will owe <b>{formatCurrency(hold.dues_after)}</b>, {formatCurrency(hold.over_by)} over {hold.cash_only ? "cash-only terms" : `the limit of ${formatCurrency(hold.credit_limit)}`}.</p>
          <div><label className="form-label" htmlFor="credit-reason">Reason *</label>
            <textarea id="credit-reason" className="form-input w-full" rows={2} minLength={10} maxLength={500} required value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. Payment promised on Friday, spoken to the proprietor" /></div>
          <p className="text-xs text-ink-muted">This covers only this invoice at this amount. Your name and reason are kept. The invoice still has to be posted from <Link href="/sales/invoices" className="text-leaf-700 underline">Tax Invoices</Link>.</p>
        </div>
        <div className="flex justify-end gap-2 border-t border-surface-border px-5 py-3">
          <button type="button" className="btn-ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="btn-primary" disabled={busy}>{busy ? "Saving…" : "Approve"}</button>
        </div>
      </form>
    </div>
  );
}
