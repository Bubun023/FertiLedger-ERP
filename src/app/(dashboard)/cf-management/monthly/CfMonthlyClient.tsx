"use client";

import { Fragment, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { CalendarCheck, ChevronDown, ChevronRight, Download } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import {
  getCfBookStock, getCfMonthlyLines, recordCfMonthlyStatement, closeCfMonthlyStatement,
  type CfLocation, type CfMonthlyLine, type CfMonthlyStatement,
} from "@/actions/cf-dispatch";

const q = (n: number | null | undefined) => (n === null || n === undefined ? "—" : Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 }));
const iso = (d: Date) => d.toISOString().slice(0, 10);
function lastMonth() {
  const now = new Date();
  const from = new Date(Date.UTC(now.getFullYear(), now.getMonth() - 1, 1));
  const to = new Date(Date.UTC(now.getFullYear(), now.getMonth(), 0));
  return { from: iso(from), to: iso(to) };
}
type Draft = { productId: string; productName: string; uom: string; batchId: string | null; batchNumber: string | null; book: number; cf: string };

export default function CfMonthlyClient({ statements, locations }: { statements: CfMonthlyStatement[]; locations: CfLocation[] }) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const lm = lastMonth();
  const [locationId, setLocationId] = useState("");
  const [periodFrom, setPeriodFrom] = useState(lm.from);
  const [periodTo, setPeriodTo] = useState(lm.to);
  const [ref, setRef] = useState("");
  const [charges, setCharges] = useState({ handling: "", storage: "", other: "" });
  const [remarks, setRemarks] = useState("");
  const [draft, setDraft] = useState<Draft[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  const [lines, setLines] = useState<Record<string, CfMonthlyLine[]>>({});

  function pickLocation(id: string) {
    setLocationId(id);
    setDraft([]);
    if (!id) return;
    start(async () => {
      try {
        const rows = await getCfBookStock(id);
        setDraft(rows.map((r) => ({ productId: r.product_id, productName: r.product_name, uom: r.unit_of_measure,
          batchId: r.batch_id, batchNumber: r.batch_number, book: Number(r.qty), cf: "" })));
      } catch (e) { toast.error(e instanceof Error ? e.message : "Could not load book stock"); }
    });
  }

  function save() {
    const reported = draft.filter((d) => d.cf.trim() !== "");
    const bad = reported.find((d) => Number.isNaN(Number(d.cf)) || Number(d.cf) < 0);
    if (bad) { toast.error(`Check the quantity for ${bad.productName}`); return; }
    start(async () => {
      const res = await recordCfMonthlyStatement({
        locationId, periodFrom, periodTo, statementRef: ref,
        handling: Number(charges.handling || 0), storage: Number(charges.storage || 0), other: Number(charges.other || 0),
        remarks: remarks.trim() || undefined,
        lines: reported.map((d) => ({ productId: d.productId, batchId: d.batchId, cfQty: Number(d.cf) })),
      });
      if (!res.success) { toast.error(res.error); return; }
      if (res.differences === 0) toast.success("Statement saved: agrees with the books and iFMS.");
      else toast.warning(`Statement saved with ${res.differences} difference(s). Review it below.`);
      setRef(""); setRemarks(""); setCharges({ handling: "", storage: "", other: "" });
      setLines((s) => { const n = { ...s }; delete n[res.id]; return n; });
      setOpen(res.id);
      void loadLines(res.id);
      router.refresh();
    });
  }

  async function loadLines(id: string) {
    try {
      const l = await getCfMonthlyLines(id);
      setLines((s) => ({ ...s, [id]: l }));
    } catch (e) { toast.error(e instanceof Error ? e.message : "Could not load lines"); }
  }

  function toggle(id: string) {
    if (open === id) { setOpen(null); return; }
    setOpen(id);
    if (!lines[id]) void loadLines(id);
  }

  function close(s: CfMonthlyStatement) {
    const note = window.prompt(
      s.lines_with_difference > 0 || s.pending_ack_count > 0
        ? `Closing ${s.statement_ref}: ${s.lines_with_difference} difference(s), ${s.pending_ack_count} unacknowledged receipt(s). How were they dealt with? (at least 10 characters)`
        : `Close ${s.statement_ref}? Optional note:`) ?? null;
    if (note === null) return;
    start(async () => {
      const res = await closeCfMonthlyStatement(s.id, note);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Statement closed.");
      router.refresh();
    });
  }

  function exportLines(s: CfMonthlyStatement) {
    const l = lines[s.id] ?? [];
    downloadCsv(`cf-statement-${s.locations?.name ?? ""}-${s.period_from}-${s.period_to}.csv`,
      ["Level", "Product", "Batch", "ERP qty", "C&F qty", "C&F difference", "iFMS qty", "iFMS difference"],
      l.map((x) => [x.line_level, x.products?.name, x.batch_register?.batch_number, x.erp_qty, x.cf_qty, x.cf_diff, x.ifms_qty, x.ifms_diff]));
  }

  return (
    <div className="space-y-6">
      <div className="card p-5 space-y-4">
        <h2 className="text-sm font-semibold flex items-center gap-2"><CalendarCheck className="w-4 h-4" />Enter a statement</h2>
        <div className="grid grid-cols-1 sm:grid-cols-4 gap-3">
          <label className="text-xs text-ink-muted">C&amp;F location *
            <select className="form-input w-full" value={locationId} onChange={(e) => pickLocation(e.target.value)}>
              <option value="">Choose…</option>
              {locations.map((l) => <option key={l.id} value={l.id}>{l.name}{l.code ? ` (${l.code})` : ""}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted">Period from *
            <input type="date" className="form-input w-full" value={periodFrom} onChange={(e) => setPeriodFrom(e.target.value)} />
          </label>
          <label className="text-xs text-ink-muted">Period to *
            <input type="date" className="form-input w-full" value={periodTo} max={iso(new Date())} onChange={(e) => setPeriodTo(e.target.value)} />
          </label>
          <label className="text-xs text-ink-muted">Agent&apos;s statement ref *
            <input className="form-input w-full" maxLength={100} value={ref} onChange={(e) => setRef(e.target.value)} />
          </label>
          <label className="text-xs text-ink-muted">Handling charges (₹)
            <input type="number" min={0} step="0.01" className="form-input w-full" value={charges.handling} onChange={(e) => setCharges({ ...charges, handling: e.target.value })} />
          </label>
          <label className="text-xs text-ink-muted">Storage charges (₹)
            <input type="number" min={0} step="0.01" className="form-input w-full" value={charges.storage} onChange={(e) => setCharges({ ...charges, storage: e.target.value })} />
          </label>
          <label className="text-xs text-ink-muted">Other charges (₹)
            <input type="number" min={0} step="0.01" className="form-input w-full" value={charges.other} onChange={(e) => setCharges({ ...charges, other: e.target.value })} />
          </label>
          <label className="text-xs text-ink-muted">Remarks
            <input className="form-input w-full" maxLength={1000} value={remarks} onChange={(e) => setRemarks(e.target.value)} />
          </label>
        </div>

        {locationId && (
          draft.length === 0 ? <p className="text-sm text-ink-muted">{busy ? "Loading book stock…" : "No stock on the books at this location today."}</p> : (
            <div className="overflow-x-auto">
              <p className="text-xs text-ink-muted mb-2">
                Book stock shown is as of today; the statement is compared with the books at the end of the period. Leave a batch blank
                if the agent did not report it.
              </p>
              <table className="data-table">
                <thead><tr><th>Product</th><th>Batch</th><th className="text-right">Books today</th><th className="text-right">Agent&apos;s quantity</th></tr></thead>
                <tbody>
                  {draft.map((d, i) => (
                    <tr key={`${d.productId}-${d.batchId}`}>
                      <td>{d.productName}</td>
                      <td className="font-mono text-xs">{d.batchNumber ?? "—"}</td>
                      <td className="text-right">{q(d.book)} <span className="text-xs text-ink-faint">{d.uom}</span></td>
                      <td className="text-right">
                        <div className="flex justify-end gap-1">
                          <input type="number" min={0} step="0.001" className="form-input w-28 text-right" value={d.cf}
                            onChange={(e) => setDraft((s) => s.map((x, j) => (j === i ? { ...x, cf: e.target.value } : x)))} />
                          <button type="button" className="text-xs px-2 border rounded" title="Same as books"
                            onClick={() => setDraft((s) => s.map((x, j) => (j === i ? { ...x, cf: String(x.book) } : x)))}>=</button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )
        )}
        <button onClick={save} disabled={busy || !locationId || !ref.trim()} className="btn-primary disabled:opacity-50">
          {busy ? "Saving…" : "Save statement"}
        </button>
      </div>

      <div className="card overflow-x-auto">
        {statements.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">No statements yet.</p> : (
          <table className="data-table">
            <thead><tr>
              <th></th><th>Period</th><th>Location</th><th>Ref</th><th className="text-right">Differences</th>
              <th>Pending</th><th className="text-right">Open claims</th><th className="text-right">Charges</th><th>Status</th><th></th>
            </tr></thead>
            <tbody>
              {statements.map((s) => (
                <Fragment key={s.id}>
                  <tr className="cursor-pointer" onClick={() => toggle(s.id)}>
                    <td>{open === s.id ? <ChevronDown className="w-4 h-4" /> : <ChevronRight className="w-4 h-4" />}</td>
                    <td className="text-xs">{formatDate(s.period_from)} – {formatDate(s.period_to)}</td>
                    <td>{s.locations?.name}<div className="text-xs text-ink-faint">{s.parties?.name ?? ""}</div></td>
                    <td className="font-mono text-xs">{s.statement_ref}
                      {!s.ifms_statement_id && <div className="text-warning-600">no iFMS statement</div>}</td>
                    <td className={cn("text-right font-medium", s.lines_with_difference > 0 ? "text-danger-600" : "text-leaf-700")}>
                      {s.lines_with_difference} / {s.lines_total}</td>
                    <td className="text-xs">
                      {s.pending_ack_count > 0 && <div className="text-danger-600">{s.pending_ack_count} receipt(s) not acknowledged</div>}
                      {s.pending_withdrawal_count > 0 && <div>{s.pending_withdrawal_count} withdrawal(s) pending ({q(s.pending_withdrawal_qty)})</div>}
                      {Number(s.in_transit_out_qty) > 0 && <div>{q(s.in_transit_out_qty)} in transit out</div>}
                      {s.undelivered_count > 0 && <div>{s.undelivered_count} dispatch(es) not delivered</div>}
                      {s.pending_ack_count + s.pending_withdrawal_count + s.undelivered_count === 0 && Number(s.in_transit_out_qty) === 0 && <span className="text-ink-faint">none</span>}
                    </td>
                    <td className="text-right">{s.open_claims_count ? `${s.open_claims_count} · ${formatCurrency(s.open_claims_value)}` : "—"}</td>
                    <td className="text-right">{formatCurrency(Number(s.handling_charges) + Number(s.storage_charges) + Number(s.other_charges))}</td>
                    <td><span className={cn("badge text-xs", s.status === "OPEN" ? "badge-warning" : "badge-success")}>{s.status.toLowerCase()}</span></td>
                    <td onClick={(e) => e.stopPropagation()}>
                      {s.status === "OPEN" && <button disabled={busy} onClick={() => close(s)} className="text-xs px-2 py-1 border rounded">Close</button>}
                    </td>
                  </tr>
                  {open === s.id && (
                    <tr><td colSpan={10} className="bg-surface-subtle">
                      {!lines[s.id] ? <p className="p-3 text-sm text-ink-muted">Loading…</p> : (
                        <div className="p-2 space-y-2">
                          <div className="flex justify-between items-center">
                            <p className="text-xs text-ink-muted">{s.closing_note ? `Closing note: ${s.closing_note}` : s.remarks ?? ""}</p>
                            <button onClick={() => exportLines(s)} className="text-xs flex items-center gap-1 border rounded px-2 py-1"><Download className="w-3 h-3" />CSV</button>
                          </div>
                          <table className="data-table bg-white">
                            <thead><tr><th>Product</th><th>Batch</th><th className="text-right">Books</th><th className="text-right">C&amp;F</th>
                              <th className="text-right">C&amp;F diff</th><th className="text-right">iFMS</th><th className="text-right">iFMS diff</th></tr></thead>
                            <tbody>
                              {[...lines[s.id]].sort((a, b) => (a.products?.name ?? "").localeCompare(b.products?.name ?? "")
                                  || Number(a.line_level === "BATCH") - Number(b.line_level === "BATCH")
                                  || (a.batch_register?.batch_number ?? "").localeCompare(b.batch_register?.batch_number ?? ""))
                                .map((x) => (
                                <tr key={x.id} className={cn(x.line_level === "PRODUCT" && "font-medium")}>
                                  <td className={cn(x.line_level === "BATCH" && "pl-6 text-ink-muted")}>{x.line_level === "PRODUCT" ? x.products?.name : "batch"}</td>
                                  <td className="font-mono text-xs">{x.batch_register?.batch_number ?? (x.line_level === "PRODUCT" ? "all batches" : "—")}</td>
                                  <td className="text-right">{q(x.erp_qty)}</td>
                                  <td className="text-right">{q(x.cf_qty)}</td>
                                  <td className={cn("text-right", Number(x.cf_diff ?? 0) !== 0 && "text-danger-600")}>{q(x.cf_diff)}</td>
                                  <td className="text-right">{x.line_level === "PRODUCT" ? q(x.ifms_qty) : ""}</td>
                                  <td className={cn("text-right", Number(x.ifms_diff ?? 0) !== 0 && "text-danger-600")}>{x.line_level === "PRODUCT" ? q(x.ifms_diff) : ""}</td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
                        </div>
                      )}
                    </td></tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
