"use client";

import { istToday } from "@/lib/ist";
import { useMemo, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { PackageCheck } from "lucide-react";
import { cn, formatDate } from "@/lib/utils";
import { acknowledgeCfReceipt, type PendingCfReceipt, type CfReceiptAck } from "@/actions/cf-dispatch";

const today = istToday;
const q = (n: number | null | undefined) => Number(n ?? 0).toLocaleString("en-IN", { maximumFractionDigits: 3 });

type LineInput = { selected: boolean; received: string; damaged: string };

export default function CfReceiptsClient({ pending, acks }: { pending: PendingCfReceipt[]; acks: CfReceiptAck[] }) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const [location, setLocation] = useState("ALL");
  const [inputs, setInputs] = useState<Record<string, LineInput>>({});
  const [ackRef, setAckRef] = useState("");
  const [ackDate, setAckDate] = useState(today());
  const [remarks, setRemarks] = useState("");

  const locations = useMemo(() => Array.from(new Map(pending.map((p) => [p.location_id, p.location_name])).entries()), [pending]);
  const shown = pending.filter((p) => location === "ALL" || p.location_id === location);
  const line = (p: PendingCfReceipt): LineInput => inputs[p.ledger_id] ?? { selected: false, received: String(p.qty), damaged: "0" };
  const setLine = (id: string, patch: Partial<LineInput>, base: LineInput) =>
    setInputs((s) => ({ ...s, [id]: { ...base, ...patch } }));

  const chosen = shown.filter((p) => line(p).selected);
  const hasDifference = chosen.some((p) => Number(line(p).received) !== Number(p.qty));

  function save() {
    if (chosen.length === 0) { toast.error("Tick the receipt lines the agent has acknowledged"); return; }
    const lines = chosen.map((p) => ({ ledgerId: p.ledger_id, received: Number(line(p).received), damaged: Number(line(p).damaged || 0) }));
    if (lines.some((l) => Number.isNaN(l.received) || Number.isNaN(l.damaged))) { toast.error("Enter valid quantities"); return; }
    start(async () => {
      const res = await acknowledgeCfReceipt({ ackRef, ackDate, remarks: remarks.trim() || undefined, lines });
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`${res.count} receipt line(s) acknowledged` + (res.claims ? `; ${res.claims} claim(s) opened for the shortage / damage.` : "."));
      setInputs({}); setAckRef(""); setRemarks("");
      router.refresh();
    });
  }

  return (
    <div className="space-y-6">
      <div className="card p-5 space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h2 className="text-sm font-semibold flex items-center gap-2"><PackageCheck className="w-4 h-4" />
            Waiting for acknowledgement ({pending.length})</h2>
          <select className="form-input" value={location} onChange={(e) => setLocation(e.target.value)}>
            <option value="ALL">All C&amp;F locations</option>
            {locations.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
          </select>
        </div>

        {shown.length === 0 ? (
          <p className="p-6 text-center text-sm text-ink-muted">Every C&amp;F receipt has been acknowledged.</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="data-table">
              <thead><tr>
                <th></th><th>Date</th><th>Document</th><th>C&amp;F location</th><th>Supplier</th><th>Product</th><th>Batch</th>
                <th className="text-right">Booked</th><th className="text-right">Received intact</th><th className="text-right">Damaged</th>
                <th className="text-right">Short</th><th className="text-right">Days</th>
              </tr></thead>
              <tbody>
                {shown.map((p) => {
                  const l = line(p);
                  const short = Number(p.qty) - Number(l.received || 0) - Number(l.damaged || 0);
                  return (
                    <tr key={p.ledger_id} className={cn(l.selected && "bg-leaf-50")}>
                      <td><input type="checkbox" checked={l.selected} onChange={(e) => setLine(p.ledger_id, { selected: e.target.checked }, l)} /></td>
                      <td>{formatDate(p.movement_date)}</td>
                      <td className="font-mono text-xs">{p.source_document_no}</td>
                      <td>{p.location_name}<div className="text-xs text-ink-faint">{p.cf_agent_name ?? "no agent set"}</div></td>
                      <td className="text-xs">{p.supplier_name ?? "—"}</td>
                      <td>{p.product_name}</td>
                      <td className="font-mono text-xs">{p.batch_number ?? "—"}</td>
                      <td className="text-right">{q(p.qty)} <span className="text-xs text-ink-faint">{p.unit_of_measure}</span></td>
                      <td className="text-right">
                        <input type="number" min={0} step="0.001" disabled={!l.selected} className="form-input w-24 text-right"
                          value={l.received} onChange={(e) => setLine(p.ledger_id, { received: e.target.value }, l)} />
                      </td>
                      <td className="text-right">
                        <input type="number" min={0} step="0.001" disabled={!l.selected} className="form-input w-20 text-right"
                          value={l.damaged} onChange={(e) => setLine(p.ledger_id, { damaged: e.target.value }, l)} />
                      </td>
                      <td className={cn("text-right", l.selected && short !== 0 && "text-danger-600 font-medium")}>{l.selected ? q(short) : "—"}</td>
                      <td className={cn("text-right", p.days_pending > 7 && "text-warning-600 font-medium")}>{p.days_pending}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}

        {chosen.length > 0 && (
          <div className="border-t border-surface-border pt-4 grid grid-cols-1 sm:grid-cols-4 gap-3">
            <label className="text-xs text-ink-muted">C&amp;F acknowledgement ref *
              <input className="form-input w-full" maxLength={100} value={ackRef} onChange={(e) => setAckRef(e.target.value)} placeholder="Agent's GRN / receipt no." />
            </label>
            <label className="text-xs text-ink-muted">Acknowledged on *
              <input type="date" max={today()} className="form-input w-full" value={ackDate} onChange={(e) => setAckDate(e.target.value)} />
            </label>
            <label className="text-xs text-ink-muted sm:col-span-2">Remarks {hasDifference && <span className="text-danger-600">(required: quantities differ)</span>}
              <input className="form-input w-full" maxLength={500} value={remarks} onChange={(e) => setRemarks(e.target.value)} placeholder="e.g. 2 bags torn in transit, LR noted" />
            </label>
            <div className="sm:col-span-4">
              <button onClick={save} disabled={busy || !ackRef.trim()} className="btn-primary disabled:opacity-50">
                {busy ? "Saving…" : `Acknowledge ${chosen.length} line(s)`}
              </button>
            </div>
          </div>
        )}
      </div>

      <div className="card overflow-x-auto">
        <h2 className="text-sm font-semibold px-5 pt-4">Acknowledged receipts</h2>
        {acks.length === 0 ? <p className="p-8 text-center text-sm text-ink-muted">None yet.</p> : (
          <table className="data-table">
            <thead><tr>
              <th>Ack date</th><th>Ref</th><th>Document</th><th>Location</th><th>Product</th><th>Batch</th>
              <th className="text-right">Booked</th><th className="text-right">Received</th><th className="text-right">Damaged</th>
              <th className="text-right">Short</th><th>Claim</th><th>Remarks</th>
            </tr></thead>
            <tbody>
              {acks.map((a) => (
                <tr key={a.id}>
                  <td>{formatDate(a.ack_date)}</td>
                  <td className="font-mono text-xs">{a.ack_ref}</td>
                  <td className="font-mono text-xs">{a.source_document_no}</td>
                  <td>{a.locations?.name}</td>
                  <td>{a.products?.name}</td>
                  <td className="font-mono text-xs">{a.batch_register?.batch_number ?? "—"}</td>
                  <td className="text-right">{q(a.book_qty)}</td>
                  <td className="text-right">{q(a.received_qty)}</td>
                  <td className="text-right">{q(a.damaged_qty)}</td>
                  <td className={cn("text-right", Number(a.shortage_qty) > 0 && "text-danger-600")}>{q(a.shortage_qty)}</td>
                  <td className="text-xs">{a.cf_claims ? `${a.cf_claims.claim_no} (${a.cf_claims.status})` : "—"}</td>
                  <td className="text-xs text-ink-muted max-w-[220px] truncate" title={a.remarks ?? ""}>{a.remarks ?? ""}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
