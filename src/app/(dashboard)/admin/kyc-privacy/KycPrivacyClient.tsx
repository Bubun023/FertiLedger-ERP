"use client";

import { istToday } from "@/lib/ist";
import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, ShieldCheck, Trash2 } from "lucide-react";
import { formatDate, formatDateTime } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import { runKycRetention, setKycSettings, type KycLogRow, type KycRights, type RetentionCandidate } from "@/actions/farmers";

const ACTION_LABEL: Record<string, string> = {
  SET_AADHAAR: "Aadhaar stored", SET_PAN: "PAN stored", VIEW_AADHAAR: "Full Aadhaar viewed", VIEW_PAN: "Full PAN viewed",
  PURGE: "KYC data purged", EXPORT: "Farmer export", CONSENT_RECORDED: "Consent recorded", CONSENT_WITHDRAWN: "Consent withdrawn",
  SETTINGS: "Settings changed", UPLOAD_DOC: "Document uploaded", DOWNLOAD_DOC: "Document copy downloaded", DELETE_DOC: "Document deleted",
};
const ACTION_CLASS: Record<string, string> = {
  VIEW_AADHAAR: "badge-warning", VIEW_PAN: "badge-warning", EXPORT: "badge-warning", PURGE: "badge-danger", CONSENT_WITHDRAWN: "badge-danger",
  SET_AADHAAR: "badge-info", SET_PAN: "badge-info", CONSENT_RECORDED: "badge-success",
  UPLOAD_DOC: "badge-info", DOWNLOAD_DOC: "badge-warning", DELETE_DOC: "badge-danger",
};

export default function KycPrivacyClient({ rights, log }: { rights: KycRights; log: KycLogRow[] }) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const [years, setYears] = useState(String(rights.retention_years));
  const [bulk, setBulk] = useState(rights.bulk_export);
  const [candidates, setCandidates] = useState<RetentionCandidate[] | null>(null);
  const [filter, setFilter] = useState<"ALL" | "VIEWS">("ALL");

  const shown = log.filter((r) => filter === "ALL" || ["VIEW_AADHAAR", "VIEW_PAN", "EXPORT", "DOWNLOAD_DOC"].includes(r.action));
  const views30 = log.filter((r) => (r.action.startsWith("VIEW_") || r.action === "DOWNLOAD_DOC") && Date.now() - new Date(r.created_at).getTime() < 30 * 86400000).length;

  function save() {
    start(async () => {
      const res = await setKycSettings(Number(years), bulk);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("KYC privacy settings saved."); router.refresh();
    });
  }
  function check(apply: boolean) {
    if (apply && !confirm(`Delete the stored Aadhaar / PAN of ${candidates?.length ?? 0} farmer(s)? This cannot be undone. Masked digits stay.`)) return;
    start(async () => {
      const res = await runKycRetention(apply);
      if (!res.success) { toast.error(res.error); return; }
      setCandidates(apply ? null : res.rows);
      if (apply) { toast.success(`Stored numbers deleted for ${res.rows.filter((r) => r.purged).length} farmer(s).`); router.refresh(); }
      else if (res.rows.length === 0) toast.success("No farmer is past the retention period.");
    });
  }
  function exportLog() {
    downloadCsv(`kyc-access-log-${istToday()}.csv`, ["When", "User", "Action", "Farmer", "Purpose", "Rows"],
      shown.map((r) => [r.created_at, r.user_name ?? r.user_id, ACTION_LABEL[r.action] ?? r.action,
        r.farmers ? `${r.farmers.farmer_code ?? ""} ${r.farmers.first_name} ${r.farmers.last_name ?? ""}`.trim() : r.parties?.display_name ?? "", r.purpose, r.row_count]));
  }

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Full numbers viewed (30 days)</p>
          <p className="text-2xl font-bold mt-1">{views30}</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Retention period</p>
          <p className="text-2xl font-bold mt-1">{rights.retention_years} years</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Bulk farmer export</p>
          <p className="text-2xl font-bold mt-1">{rights.bulk_export ? "Allowed" : "Off"}</p></div>
      </div>

      {rights.is_admin && (
        <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
          <div className="card p-5 space-y-3">
            <h2 className="text-sm font-semibold flex items-center gap-2"><ShieldCheck className="w-4 h-4" />Settings</h2>
            <label className="text-xs text-ink-muted block">Keep stored Aadhaar / PAN for (years after the farmer&apos;s last purchase)
              <input type="number" min={1} max={30} className="form-input w-32" value={years} onChange={(e) => setYears(e.target.value)} />
            </label>
            <label className="flex items-center gap-2 text-sm">
              <input type="checkbox" checked={bulk} onChange={(e) => setBulk(e.target.checked)} />
              Allow CSV export of the farmer list (numbers stay masked; every export is logged)
            </label>
            <p className="text-xs text-ink-muted">Confirm the retention period with your compliance advisor (GST records are kept for at least 6 years).</p>
            <button disabled={busy} onClick={save} className="btn-primary disabled:opacity-50">Save settings</button>
          </div>
          <div className="card p-5 space-y-3">
            <h2 className="text-sm font-semibold flex items-center gap-2"><Trash2 className="w-4 h-4" />Retention</h2>
            <p className="text-xs text-ink-muted">
              Lists farmers with a stored full number, no purchase for {rights.retention_years} years and nothing pending on PoS or subsidy.
              Run it periodically (e.g. every quarter).
            </p>
            <div className="flex gap-2">
              <button disabled={busy} onClick={() => check(false)} className="btn border border-surface-border text-sm">Check who is due</button>
              {candidates && candidates.length > 0 &&
                <button disabled={busy} onClick={() => check(true)} className="btn bg-danger-600 text-white text-sm">Delete stored numbers ({candidates.length})</button>}
            </div>
            {candidates && candidates.length > 0 && (
              <table className="data-table">
                <thead><tr><th>Farmer</th><th>Last activity</th></tr></thead>
                <tbody>{candidates.map((c) => <tr key={c.farmer_id}><td>{c.farmer_code} {c.farmer_name}</td><td>{formatDate(c.last_activity)}</td></tr>)}</tbody>
              </table>
            )}
          </div>
        </div>
      )}

      <div className="flex items-center justify-between">
        <div className="flex gap-1">
          {(["ALL", "VIEWS"] as const).map((s) => (
            <button key={s} onClick={() => setFilter(s)} className={`px-3 py-1.5 text-xs font-medium rounded-lg border ${filter === s ? "bg-navy-950 text-white border-navy-950" : "border-surface-border text-ink-muted"}`}>
              {s === "ALL" ? "All activity" : "Views & exports"}
            </button>
          ))}
        </div>
        <button onClick={exportLog} className="btn border border-surface-border flex items-center gap-1 text-sm"><Download className="w-4 h-4" />CSV</button>
      </div>
      <div className="card overflow-x-auto">
        {shown.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">No KYC activity recorded (or you are not allowed to see it).</p> : (
          <table className="data-table">
            <thead><tr><th>When</th><th>User</th><th>Action</th><th>Farmer</th><th>Purpose</th><th className="text-right">Rows</th></tr></thead>
            <tbody>
              {shown.map((r) => (
                <tr key={r.id}>
                  <td className="text-xs whitespace-nowrap">{formatDateTime(r.created_at)}</td>
                  <td>{r.user_name ?? "—"}</td>
                  <td><span className={`badge text-xs ${ACTION_CLASS[r.action] ?? ""}`}>{ACTION_LABEL[r.action] ?? r.action}</span></td>
                  <td className="text-xs">{r.farmers ? <><span className="font-mono">{r.farmers.farmer_code}</span> {r.farmers.first_name} {r.farmers.last_name ?? ""}</> : r.parties?.display_name ?? "—"}</td>
                  <td className="text-xs text-ink-muted max-w-[360px]">{r.purpose ?? "—"}</td>
                  <td className="text-right">{r.row_count ?? ""}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
