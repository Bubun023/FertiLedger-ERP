"use client";

import { istToday } from "@/lib/ist";
import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, Truck, X } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import { confirmDelivery, type DispatchRow } from "@/actions/cf-dispatch";

const today = istToday;
const STATUS_CLASS: Record<string, string> = {
  PENDING: "badge-warning", DELIVERED: "badge-success", PARTLY_DELIVERED: "badge-info", REFUSED: "badge-danger",
};
const label = (s: string) => s.replace(/_/g, " ").toLowerCase();

export default function DispatchClient({ rows }: { rows: DispatchRow[] }) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const [mode, setMode] = useState<"ALL" | "CF_DIRECT" | "OWN_WAREHOUSE">("ALL");
  const [status, setStatus] = useState<"ALL" | "PENDING">("PENDING");
  const [target, setTarget] = useState<DispatchRow | null>(null);
  const [f, setF] = useState({ status: "DELIVERED" as "DELIVERED" | "PARTLY_DELIVERED" | "REFUSED", deliveredOn: today(),
                               receivedBy: "", proofRef: "", receiverPhone: "", vehicle: "", remarks: "" });

  const shown = rows.filter((r) => (mode === "ALL" || r.dispatch_mode === mode) && (status === "ALL" || r.delivery_status === "PENDING"));
  const pendingCount = rows.filter((r) => r.delivery_status === "PENDING").length;
  const cfCount = rows.filter((r) => r.dispatch_mode === "CF_DIRECT").length;

  function open(r: DispatchRow) {
    setTarget(r);
    setF({ status: "DELIVERED", deliveredOn: today(), receivedBy: "", proofRef: "", receiverPhone: "", vehicle: r.vehicle_no ?? "", remarks: "" });
  }

  function save() {
    if (!target) return;
    start(async () => {
      const res = await confirmDelivery({ invoiceId: target.invoice_id, ...f,
        receiverPhone: f.receiverPhone || undefined, vehicle: f.vehicle || undefined, remarks: f.remarks || undefined });
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`Delivery of ${target.invoice_number} recorded.`);
      setTarget(null);
      router.refresh();
    });
  }

  function exportCsv() {
    downloadCsv(`dispatch-register-${today()}.csv`,
      ["Invoice", "Date", "Dispatch", "From", "C&F agent", "Bill to", "Ship to", "Ship-to address", "Delivery order", "Withdrawal req",
       "E-way bill", "Gate pass", "Vehicle", "Amount", "Delivery", "Delivered on", "Received by", "Proof", "Remarks"],
      shown.map((r) => [r.invoice_number, r.invoice_date, r.dispatch_mode, r.location_name, r.cf_agent_name, r.bill_to_name, r.ship_to_name,
                        r.ship_to_address, r.cf_delivery_order_ref, r.cf_withdrawal_req_no, r.eway_bill_number, r.gate_pass_no, r.vehicle_no,
                        r.net_receivable, r.delivery_status, r.delivered_on, r.received_by_name, r.proof_ref, r.delivery_remarks]));
  }

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Posted invoices</p><p className="text-2xl font-bold mt-1">{rows.length}</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">C&amp;F direct dispatches</p><p className="text-2xl font-bold mt-1">{cfCount}</p></div>
        <div className={cn("card p-4", pendingCount > 0 && "border-warning-500")}><p className="text-xs text-ink-muted uppercase">Delivery not yet confirmed</p>
          <p className="text-2xl font-bold mt-1">{pendingCount}</p></div>
      </div>

      <div className="flex flex-wrap gap-2 items-center">
        {(["ALL", "CF_DIRECT", "OWN_WAREHOUSE"] as const).map((m) => (
          <button key={m} onClick={() => setMode(m)} className={cn("px-3 py-1.5 text-xs font-medium rounded-lg border",
            mode === m ? "bg-navy-950 text-white border-navy-950" : "border-surface-border text-ink-muted")}>
            {m === "ALL" ? "All dispatches" : m === "CF_DIRECT" ? "C&F direct" : "Own godown"}
          </button>
        ))}
        <span className="mx-2 text-ink-faint">|</span>
        {(["PENDING", "ALL"] as const).map((s) => (
          <button key={s} onClick={() => setStatus(s)} className={cn("px-3 py-1.5 text-xs font-medium rounded-lg border",
            status === s ? "bg-navy-950 text-white border-navy-950" : "border-surface-border text-ink-muted")}>
            {s === "PENDING" ? "Delivery pending" : "Any delivery status"}
          </button>
        ))}
        <button onClick={exportCsv} className="btn border border-surface-border flex items-center gap-1 text-sm ml-auto"><Download className="w-4 h-4" />CSV</button>
      </div>

      <div className="card overflow-x-auto">
        {shown.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">Nothing to show.</p> : (
          <table className="data-table">
            <thead><tr>
              <th>Invoice</th><th>Dispatched from</th><th>Bill to</th><th>Ship to</th><th>References</th>
              <th className="text-right">Amount</th><th>Delivery</th><th></th>
            </tr></thead>
            <tbody>
              {shown.map((r) => (
                <tr key={r.invoice_id}>
                  <td className="font-mono text-xs">{r.invoice_number}<div className="text-ink-faint">{formatDate(r.invoice_date)}</div></td>
                  <td>{r.location_name}
                    <div><span className={cn("badge text-[10px]", r.from_cf ? "badge-info" : "badge")}>{r.from_cf ? "C&F direct" : "own godown"}</span>
                      {r.cf_agent_name && <span className="text-xs text-ink-faint"> {r.cf_agent_name}</span>}</div></td>
                  <td>{r.bill_to_name ?? "—"}</td>
                  <td>{r.ship_to_name ?? "—"}{r.ship_to_address && <div className="text-xs text-ink-faint max-w-[200px] truncate" title={r.ship_to_address}>{r.ship_to_address}</div>}</td>
                  <td className="text-xs">
                    {r.cf_delivery_order_ref && <div>DO: {r.cf_delivery_order_ref}</div>}
                    {r.cf_withdrawal_req_no && <div>Req: {r.cf_withdrawal_req_no}</div>}
                    {r.eway_bill_number && <div>EWB: {r.eway_bill_number}</div>}
                    {r.gate_pass_no ? <div>GP: {r.gate_pass_no} {r.vehicle_no}</div> : <div className="text-ink-faint">no gate pass</div>}
                  </td>
                  <td className="text-right">{formatCurrency(r.net_receivable)}</td>
                  <td><span className={cn("badge text-xs", STATUS_CLASS[r.delivery_status])}>{label(r.delivery_status)}</span>
                    {r.delivered_on
                      ? <div className="text-xs text-ink-faint">{formatDate(r.delivered_on)} · {r.received_by_name} · {r.proof_ref}</div>
                      : <div className={cn("text-xs", r.days_to_deliver > 7 ? "text-danger-600" : "text-ink-faint")}>{r.days_to_deliver} day(s)</div>}</td>
                  <td>{r.delivery_status === "PENDING" && (
                    <button disabled={busy} onClick={() => open(r)} className="text-xs px-2 py-1 bg-leaf-700 text-white rounded whitespace-nowrap">Record delivery</button>
                  )}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {target && (
        <>
          <div className="fixed inset-0 bg-black/40 z-40" onClick={() => setTarget(null)} />
          <div className="fixed inset-y-0 right-0 z-50 w-full max-w-md bg-white shadow-xl flex flex-col">
            <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border">
              <div>
                <h2 className="text-base font-semibold flex items-center gap-2"><Truck className="w-4 h-4" />Proof of delivery</h2>
                <p className="text-xs text-ink-muted">{target.invoice_number} · ship to {target.ship_to_name}</p>
              </div>
              <button onClick={() => setTarget(null)} className="text-ink-muted hover:text-ink"><X className="w-5 h-5" /></button>
            </div>
            <div className="flex-1 overflow-y-auto px-6 py-4 space-y-3">
              <label className="text-xs text-ink-muted block">Status *
                <select className="form-input w-full" value={f.status} onChange={(e) => setF({ ...f, status: e.target.value as typeof f.status })}>
                  <option value="DELIVERED">Delivered in full</option>
                  <option value="PARTLY_DELIVERED">Partly delivered</option>
                  <option value="REFUSED">Refused by the receiver</option>
                </select>
              </label>
              <label className="text-xs text-ink-muted block">Delivered on *
                <input type="date" min={target.invoice_date} max={today()} className="form-input w-full" value={f.deliveredOn}
                  onChange={(e) => setF({ ...f, deliveredOn: e.target.value })} />
              </label>
              <label className="text-xs text-ink-muted block">Received by (name) *
                <input className="form-input w-full" maxLength={200} value={f.receivedBy} onChange={(e) => setF({ ...f, receivedBy: e.target.value })} />
              </label>
              <label className="text-xs text-ink-muted block">Proof reference * (signed POD / LR / acknowledgement no.)
                <input className="form-input w-full" maxLength={100} value={f.proofRef} onChange={(e) => setF({ ...f, proofRef: e.target.value })} />
              </label>
              <label className="text-xs text-ink-muted block">Receiver mobile
                <input className="form-input w-full" maxLength={20} value={f.receiverPhone} onChange={(e) => setF({ ...f, receiverPhone: e.target.value })} />
              </label>
              <label className="text-xs text-ink-muted block">Vehicle number
                <input className="form-input w-full" maxLength={20} value={f.vehicle} onChange={(e) => setF({ ...f, vehicle: e.target.value })} />
              </label>
              <label className="text-xs text-ink-muted block">Remarks {f.status !== "DELIVERED" && <span className="text-danger-600">(required)</span>}
                <textarea rows={3} className="form-input w-full" maxLength={1000} value={f.remarks} onChange={(e) => setF({ ...f, remarks: e.target.value })} />
              </label>
              {f.status !== "DELIVERED" && (
                <p className="text-xs text-warning-600">Goods that came back are returned with a credit note against this invoice.</p>
              )}
            </div>
            <div className="px-6 py-4 border-t border-surface-border flex justify-end gap-2">
              <button onClick={() => setTarget(null)} className="btn border border-surface-border">Cancel</button>
              <button onClick={save} disabled={busy} className="btn-primary disabled:opacity-50">{busy ? "Saving…" : "Save"}</button>
            </div>
          </div>
        </>
      )}
    </div>
  );
}
