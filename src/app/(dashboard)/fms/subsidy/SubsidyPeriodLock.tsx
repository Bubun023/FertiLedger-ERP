"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Lock, Unlock, ShieldCheck } from "lucide-react";
import { SUBSIDY_TYPES, SUBSIDY_TYPE_LABEL, type SubsidyType } from "@/lib/agri-insights";
import {
  closeSubsidyPeriod, reopenSubsidyPeriod, approveSubsidyLateAdjustment,
  type SubsidyPeriodClosure, type SubsidyLateAdjustment,
} from "@/actions/agri-insights";

type Props = { closures: SubsidyPeriodClosure[]; adjustments: SubsidyLateAdjustment[]; isAdmin: boolean };

const dt = (s: string) => new Date(s.length === 10 ? s + "T00:00:00" : s).toLocaleDateString("en-IN", { day: "2-digit", month: "short", year: "numeric" });
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const lastMonth = () => {
  const n = new Date();
  return { from: iso(new Date(n.getFullYear(), n.getMonth() - 1, 1)), to: iso(new Date(n.getFullYear(), n.getMonth(), 0)) };
};

export default function SubsidyPeriodLock({ closures, adjustments, isAdmin }: Props) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [close, setClose] = useState<{ type: "" | SubsidyType; from: string; to: string; note: string }>({ type: "", ...lastMonth(), note: "" });
  const [reopen, setReopen] = useState<{ id: string; reason: string } | null>(null);
  const [late, setLate] = useState({ saleNumber: "", action: "POST" as "POST" | "CANCEL", reason: "", approvalRef: "" });

  function run(fn: () => Promise<{ success: boolean; error?: string }>, ok: string, after?: () => void) {
    start(async () => {
      const res = await fn();
      if (!res.success) { toast.error(res.error ?? "Failed"); return; }
      toast.success(ok);
      after?.();
      router.refresh();
    });
  }

  return (
    <div className="card p-5 mt-6 space-y-5">
      <div>
        <h2 className="text-base font-semibold text-ink flex items-center gap-2"><Lock className="w-4 h-4" /> Claim-period lock</h2>
        <p className="text-sm text-ink-muted mt-1">
          Close a claim period once its claim is filed. After that a subsidised farmer sale dated in the period cannot be posted
          or cancelled unless a Super Admin or Branch Admin records a late-adjustment approval for that sale. Sales without
          subsidy are not affected.
        </p>
      </div>

      <div className="grid grid-cols-1 md:grid-cols-5 gap-3 items-end">
        <label className="text-xs text-ink-muted">Subsidy
          <select className="form-input text-sm block w-full" value={close.type} onChange={(e) => setClose({ ...close, type: e.target.value as "" | SubsidyType })}>
            <option value="">All subsidy types</option>
            {SUBSIDY_TYPES.map((t) => <option key={t} value={t}>{SUBSIDY_TYPE_LABEL[t]}</option>)}
          </select>
        </label>
        <label className="text-xs text-ink-muted">From
          <input type="date" className="form-input text-sm block w-full" value={close.from} onChange={(e) => setClose({ ...close, from: e.target.value })} /></label>
        <label className="text-xs text-ink-muted">To
          <input type="date" className="form-input text-sm block w-full" value={close.to} onChange={(e) => setClose({ ...close, to: e.target.value })} /></label>
        <label className="text-xs text-ink-muted">Note
          <input className="form-input text-sm block w-full" placeholder="e.g. claim SC-2026-00004 filed" maxLength={500}
            value={close.note} onChange={(e) => setClose({ ...close, note: e.target.value })} /></label>
        <button type="button" className="btn-primary" disabled={pending}
          onClick={() => run(() => closeSubsidyPeriod({ subsidyType: close.type || null, from: close.from, to: close.to, note: close.note }),
            "Claim period closed", () => setClose({ ...close, note: "" }))}>
          <Lock className="w-4 h-4" /> Close period
        </button>
      </div>

      <div className="overflow-x-auto">
        <table className="data-table">
          <thead><tr><th>Subsidy</th><th>Period</th><th>Status</th><th>Note</th><th>Closed on</th><th></th></tr></thead>
          <tbody>
            {closures.length === 0 && <tr><td colSpan={6} className="text-center text-ink-muted py-6">No claim period has been closed yet</td></tr>}
            {closures.map((c) => (
              <tr key={c.id}>
                <td>{c.subsidy_type ? SUBSIDY_TYPE_LABEL[c.subsidy_type as SubsidyType] ?? c.subsidy_type : "All types"}</td>
                <td>{dt(c.period_from)} – {dt(c.period_to)}</td>
                <td>{c.status === "CLOSED" ? <span className="badge badge-danger">Closed</span>
                  : <span className="badge badge-gray" title={c.reopen_reason ?? ""}>Reopened {c.reopened_at ? dt(c.reopened_at) : ""}</span>}</td>
                <td className="text-sm">{c.status === "REOPENED" ? c.reopen_reason : c.note ?? "–"}</td>
                <td>{dt(c.closed_at)}</td>
                <td className="text-right">
                  {isAdmin && c.status === "CLOSED" && (reopen?.id === c.id ? (
                    <div className="flex gap-2 justify-end">
                      <input className="form-input text-sm w-64" placeholder="Why reopen? (at least 10 characters)" value={reopen.reason}
                        onChange={(e) => setReopen({ id: c.id, reason: e.target.value })} />
                      <button type="button" className="btn-primary btn-sm" disabled={pending}
                        onClick={() => run(() => reopenSubsidyPeriod({ closureId: c.id, reason: reopen.reason }), "Claim period reopened", () => setReopen(null))}>
                        Reopen</button>
                      <button type="button" className="btn-ghost btn-sm" onClick={() => setReopen(null)}>Cancel</button>
                    </div>
                  ) : (
                    <button type="button" className="btn-ghost btn-sm" onClick={() => setReopen({ id: c.id, reason: "" })}>
                      <Unlock className="w-3.5 h-3.5" /> Reopen</button>
                  ))}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <div className="section-divider" />
      <div>
        <h3 className="text-sm font-semibold text-ink flex items-center gap-2"><ShieldCheck className="w-4 h-4" /> Late-adjustment approvals</h3>
        <p className="text-xs text-ink-muted mt-1">Each approval allows one posting or one cancellation of one sale in a closed period. A written approval reference is required.</p>
      </div>
      {isAdmin && (
        <div className="grid grid-cols-1 md:grid-cols-5 gap-3 items-end">
          <label className="text-xs text-ink-muted">Farmer sale no.
            <input className="form-input text-sm block w-full" value={late.saleNumber} onChange={(e) => setLate({ ...late, saleNumber: e.target.value })} /></label>
          <label className="text-xs text-ink-muted">Allow
            <select className="form-input text-sm block w-full" value={late.action} onChange={(e) => setLate({ ...late, action: e.target.value as "POST" | "CANCEL" })}>
              <option value="POST">Posting the sale</option>
              <option value="CANCEL">Cancelling the sale</option>
            </select></label>
          <label className="text-xs text-ink-muted">Reason
            <input className="form-input text-sm block w-full" placeholder="at least 10 characters" value={late.reason} onChange={(e) => setLate({ ...late, reason: e.target.value })} /></label>
          <label className="text-xs text-ink-muted">Approval reference
            <input className="form-input text-sm block w-full" placeholder="letter / order no." value={late.approvalRef} onChange={(e) => setLate({ ...late, approvalRef: e.target.value })} /></label>
          <button type="button" className="btn-primary" disabled={pending}
            onClick={() => run(() => approveSubsidyLateAdjustment(late), "Late adjustment approved",
              () => setLate({ saleNumber: "", action: "POST", reason: "", approvalRef: "" }))}>
            Approve
          </button>
        </div>
      )}
      <div className="overflow-x-auto">
        <table className="data-table">
          <thead><tr><th>Sale</th><th>Allows</th><th>Reason</th><th>Approval ref</th><th>Approved</th><th>Used</th></tr></thead>
          <tbody>
            {adjustments.length === 0 && <tr><td colSpan={6} className="text-center text-ink-muted py-6">No late adjustments</td></tr>}
            {adjustments.map((a) => (
              <tr key={a.id}>
                <td>{a.farmer_sales?.sale_number ?? "–"}<div className="text-xs text-ink-muted">{a.farmer_sales ? `${a.farmer_sales.farmer_name}, ${dt(a.farmer_sales.sale_date)}` : ""}</div></td>
                <td>{a.action === "POST" ? "Posting" : "Cancelling"}</td>
                <td className="text-sm">{a.reason}</td>
                <td>{a.approval_ref}</td>
                <td>{dt(a.approved_at)}</td>
                <td>{a.used_at ? <span className="badge badge-green">Used {dt(a.used_at)}</span> : <span className="badge badge-warning">Not used yet</span>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
