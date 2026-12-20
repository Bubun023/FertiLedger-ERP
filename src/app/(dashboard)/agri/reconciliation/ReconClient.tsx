"use client";

import { useEffect, useMemo, useState, useTransition } from "react";
import { toast } from "sonner";
import { RefreshCcw, Download, CheckCircle2, AlertTriangle } from "lucide-react";
import { cn, formatCurrency, formatDate, formatDateTime } from "@/lib/utils";
import {
  runReconciliation, getReconDetail, resolveReconException,
  type ReconRun, type ReconLine, type ReconException, type IfmsStatement,
} from "@/actions/agri";
import type { FmsImportBatch } from "@/actions/fms";

const TYPE_LABEL: Record<string, string> = {
  PHYSICAL_VS_BOOK: "Physical count differs from books",
  INVENTORY_VALUE_MISMATCH: "Stock account differs from stock value",
  GST_PURCHASE_VS_ERP_RECEIPT: "GST purchases differ from goods received",
  GST_SALES_VS_ERP_SALES: "GST sales differ from stock issued",
  GST_VS_IFMS_QTY: "GST sales differ from iFMS sales",
  IFMS_STATEMENT_MISSING: "No iFMS statement for the period",
  IFMS_PERIOD_DIFFERS: "iFMS statement covers another period",
  DEALER_ID_MISMATCH: "Dealer ID mismatch",
  PRODUCT_NOT_MAPPED: "iFMS product not found in ERP",
  WAREHOUSE_NOT_MAPPED: "iFMS warehouse not found in ERP",
  UNIT_NOT_CONVERTIBLE: "iFMS quantity unit cannot be converted",
  DUPLICATE_IN_FILE: "Repeated line in iFMS file",
  INVALID: "Invalid iFMS line",
  OPENING_MISMATCH: "Opening stock differs from iFMS",
  ERP_RECEIPT_MISSING_IN_IFMS: "ERP receipt missing from iFMS",
  IFMS_RECEIPT_MISSING_IN_ERP: "iFMS receipt missing from ERP",
  ERP_SALE_MISSING_IN_IFMS: "ERP sale missing from iFMS",
  IFMS_SALE_MISSING_IN_ERP: "iFMS sale missing from ERP",
  CLOSING_MISMATCH: "Closing stock differs from iFMS",
  WAREHOUSE_CLOSING_MISMATCH: "Warehouse closing differs from iFMS",
  PRODUCT_MISSING_IN_IFMS: "Product missing from iFMS",
  PARTY_IFMS_ID_MISSING: "Buyer has no iFMS dealer/retailer ID",
  POS_FILE_MISSING: "No PoS file for the period",
  POS_SALE_MISSING_IN_ERP: "PoS sale missing from ERP",
  ERP_SALE_MISSING_IN_POS: "ERP farmer sale missing from PoS",
  POS_QTY_MISMATCH: "PoS quantity differs",
  POS_SUBSIDY_MISMATCH: "PoS subsidy differs",
  POS_LIVE_BUT_CANCELLED: "Live on PoS, cancelled in ERP",
  POS_SALE_NOT_POSTED: "PoS sale not posted in ERP",
  POS_DUPLICATE_IN_FILE: "Repeated PoS line",
  POS_INVALID: "PoS line without transaction ID",
  SUBSIDY_QTY_MISMATCH: "Subsidised quantity differs from PoS",
};
const SOURCE_LABEL: Record<string, string> = { STOCK: "Stock", PHYSICAL: "Physical", ACCOUNTS: "Accounts", GST: "GST", IFMS: "iFMS", POS: "PoS" };

const monthStart = () => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), 1).toISOString().slice(0, 10); };
const today = () => new Date().toISOString().slice(0, 10);
const q = (n: number | null | undefined) => (n === null || n === undefined ? "—" : Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 }));
const differs = (a: number | null | undefined, b: number | null | undefined) =>
  a !== null && a !== undefined && b !== null && b !== undefined && Math.abs(Number(a) - Number(b)) > 0.001;

function csvCell(v: unknown): string {
  let s = v === null || v === undefined ? "" : String(v);
  if (/^[=+\-@\t\r]/.test(s) && !/^-?\d+(\.\d+)?$/.test(s)) s = "'" + s;
  return `"${s.replace(/"/g, '""')}"`;
}

export default function ReconClient({ initialRuns, statements, batches }: {
  initialRuns: ReconRun[]; statements: IfmsStatement[]; batches: FmsImportBatch[];
}) {
  const [runs, setRuns] = useState(initialRuns);
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(today());
  const [statementId, setStatementId] = useState("");
  const [batchId, setBatchId] = useState("");
  const [pending, start] = useTransition();

  const [run, setRun] = useState<ReconRun | null>(initialRuns[0] ?? null);
  const [detail, setDetail] = useState<{ lines: ReconLine[]; exceptions: ReconException[] } | null>(null);
  const [source, setSource] = useState("");
  const [status, setStatus] = useState("OPEN");

  useEffect(() => {
    if (!run) { setDetail(null); return; }
    let live = true;
    setDetail(null);
    getReconDetail(run.id).then((d) => { if (live) setDetail(d); })
      .catch((e) => toast.error(e instanceof Error ? e.message : "Could not load the reconciliation"));
    return () => { live = false; };
  }, [run]);

  function doRun() {
    start(async () => {
      const res = await runReconciliation({ from, to, ifmsStatementId: statementId, fmsBatchId: batchId });
      if (!res.success) { toast.error(res.error); return; }
      setRuns((p) => [res.run, ...p]);
      setRun(res.run);
      toast.success(`Reconciled ${res.run.products_checked} product(s): ${res.run.exceptions} exception(s).`);
    });
  }

  async function resolve(x: ReconException, newStatus: "RESOLVED" | "ACCEPTED") {
    const note = window.prompt(
      newStatus === "RESOLVED"
        ? "How was this corrected? (e.g. adjustment / credit note / portal correction reference; at least 10 characters)"
        : "Why is this difference accepted? (at least 10 characters)");
    if (note === null) return;
    const res = await resolveReconException(x.id, newStatus, note);
    if (!res.success) { toast.error(res.error); return; }
    setDetail((d) => d && { ...d, exceptions: d.exceptions.map((e) => (e.id === x.id ? { ...e, status: newStatus, resolution_note: note.trim(), resolved_at: new Date().toISOString() } : e)) });
    toast.success(newStatus === "RESOLVED" ? "Marked resolved" : "Marked accepted");
  }

  const shownExceptions = useMemo(() => (detail?.exceptions ?? []).filter((x) =>
    (!source || x.source === source) && (!status || x.status === status)), [detail, source, status]);
  const openCount = (detail?.exceptions ?? []).filter((x) => x.status === "OPEN").length;

  function exportExceptions() {
    if (!detail || !run) return;
    const header = ["Source", "Exception", "Product", "Location", "Reference", "ERP", "Other source", "Difference", "Detail", "Status", "Resolution note"];
    const lines = detail.exceptions.map((x) => [SOURCE_LABEL[x.source] ?? x.source, TYPE_LABEL[x.exception_type] ?? x.exception_type,
      x.products?.name, x.locations?.name, x.reference, x.erp_value, x.other_value, x.difference, x.detail, x.status, x.resolution_note]
      .map(csvCell).join(","));
    const blob = new Blob(["﻿" + [header.map(csvCell).join(","), ...lines].join("\r\n")], { type: "text/csv;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url; a.download = `agri-exception-register-${run.period_from}-to-${run.period_to}.csv`; a.click();
    URL.revokeObjectURL(url);
  }

  return (
    <div className="space-y-6">
      <div className="card p-5 space-y-4">
        <h2 className="text-sm font-semibold flex items-center gap-2"><RefreshCcw className="w-4 h-4" />Run a reconciliation</h2>
        <div className="grid grid-cols-1 sm:grid-cols-5 gap-3">
          <label className="text-xs text-ink-muted">From *<input type="date" className="form-input w-full" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label className="text-xs text-ink-muted">To *<input type="date" max={today()} className="form-input w-full" value={to} onChange={(e) => setTo(e.target.value)} /></label>
          <label className="text-xs text-ink-muted sm:col-span-2">iFMS stock statement
            <select className="form-input w-full" value={statementId} onChange={(e) => setStatementId(e.target.value)}>
              <option value="">Latest one for exactly this period</option>
              {statements.map((s) => <option key={s.id} value={s.id}>{formatDate(s.period_from)} – {formatDate(s.period_to)} · {s.fms_dealer_id} · {s.filename ?? "statement"}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted">PoS transaction file
            <select className="form-input w-full" value={batchId} onChange={(e) => setBatchId(e.target.value)}>
              <option value="">Latest overlapping the period</option>
              {batches.map((b) => <option key={b.id} value={b.id}>{formatDate(b.period_from)} – {formatDate(b.period_to)} · {b.filename ?? "PoS file"}</option>)}
            </select>
          </label>
        </div>
        <button onClick={doRun} disabled={pending || !from || !to || to < from} className="btn-primary disabled:opacity-50">
          {pending ? "Reconciling…" : "Run reconciliation"}
        </button>
      </div>

      {runs.length > 0 && (
        <div className="card overflow-x-auto">
          <table className="data-table">
            <thead><tr><th>Run</th><th>Period</th><th className="text-right">Products</th><th className="text-right">Exceptions</th><th className="text-right">Stock account</th><th className="text-right">Stock value</th><th></th></tr></thead>
            <tbody>
              {runs.slice(0, 10).map((r) => (
                <tr key={r.id} className={cn(run?.id === r.id && "bg-leaf-50")}>
                  <td className="text-sm">{formatDateTime(r.created_at)}</td>
                  <td className="text-sm">{formatDate(r.period_from)} – {formatDate(r.period_to)}</td>
                  <td className="text-right font-mono text-sm">{r.products_checked}</td>
                  <td className={cn("text-right font-mono text-sm", r.exceptions > 0 && "text-danger-600 font-semibold")}>{r.exceptions}</td>
                  <td className="text-right font-mono text-sm">{r.gl_stock_value === null ? "—" : formatCurrency(Number(r.gl_stock_value))}</td>
                  <td className="text-right font-mono text-sm">{r.subledger_stock_value === null ? "—" : formatCurrency(Number(r.subledger_stock_value))}</td>
                  <td className="text-right"><button onClick={() => setRun(r)} className="btn-ghost text-xs">View</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {run && (
        <>
          <div className="card overflow-x-auto">
            <div className="p-4 border-b border-surface-border flex flex-wrap items-center gap-3">
              <h2 className="text-sm font-semibold">Four-way comparison · {formatDate(run.period_from)} – {formatDate(run.period_to)}</h2>
              {!run.ifms_statement_id && <span className="badge badge-warning text-2xs">No iFMS statement</span>}
              {!run.fms_import_batch_id && <span className="badge badge-gray text-2xs">No PoS file</span>}
            </div>
            {!detail ? <p className="p-6 text-sm text-ink-muted">Loading…</p> : detail.lines.length === 0 ? (
              <p className="p-6 text-sm text-ink-muted">No fertilizer products had stock or movements in this period.</p>
            ) : (
              <table className="data-table text-xs">
                <thead>
                  <tr>
                    <th rowSpan={2}>Product</th>
                    <th colSpan={5} className="text-center border-l">ERP stock</th>
                    <th colSpan={2} className="text-center border-l">Physical</th>
                    <th className="text-center border-l">Books</th>
                    <th colSpan={2} className="text-center border-l">GST registers</th>
                    <th colSpan={4} className="text-center border-l">iFMS</th>
                    <th colSpan={2} className="text-center border-l">PoS (subsidised)</th>
                    <th rowSpan={2} className="text-right border-l">Exceptions</th>
                  </tr>
                  <tr>
                    <th className="text-right border-l">Opening</th><th className="text-right">Receipts</th><th className="text-right">Sales</th><th className="text-right">Losses</th><th className="text-right">Closing</th>
                    <th className="text-right border-l">Counted</th><th className="text-right">Books there</th>
                    <th className="text-right border-l">Value</th>
                    <th className="text-right border-l">Purchases</th><th className="text-right">Sales</th>
                    <th className="text-right border-l">Opening</th><th className="text-right">Receipts</th><th className="text-right">Sales</th><th className="text-right">Closing</th>
                    <th className="text-right border-l">ERP</th><th className="text-right">PoS</th>
                  </tr>
                </thead>
                <tbody>
                  {detail.lines.map((l) => (
                    <tr key={l.id}>
                      <td className="min-w-[160px]"><div className="font-medium text-sm">{l.products?.name ?? "—"}</div><div className="text-ink-faint">{l.products?.unit_of_measure}</div></td>
                      <td className="text-right font-mono border-l">{q(l.erp_opening)}</td>
                      <td className="text-right font-mono">{q(l.erp_receipts)}</td>
                      <td className="text-right font-mono">{q(l.erp_sales)}</td>
                      <td className="text-right font-mono">{q(l.erp_losses)}</td>
                      <td className="text-right font-mono font-bold">{q(l.erp_closing)}{Number(l.erp_in_transit) !== 0 && <div className="text-ink-faint font-normal">+{q(l.erp_in_transit)} in transit</div>}</td>
                      <td className={cn("text-right font-mono border-l", differs(l.physical_qty, l.physical_book_qty) && "text-danger-600 font-semibold")}>{q(l.physical_qty)}</td>
                      <td className="text-right font-mono">{q(l.physical_book_qty)}</td>
                      <td className="text-right font-mono border-l">{formatCurrency(Number(l.stock_value))}</td>
                      <td className="text-right font-mono border-l">{q(l.gst_purchase_qty)}</td>
                      <td className={cn("text-right font-mono", differs(l.gst_sales_qty, l.erp_sales) && "text-danger-600 font-semibold")}>{q(l.gst_sales_qty)}</td>
                      <td className={cn("text-right font-mono border-l", differs(l.ifms_opening, l.erp_opening) && "text-danger-600 font-semibold")}>{q(l.ifms_opening)}</td>
                      <td className={cn("text-right font-mono", differs(l.ifms_receipts, l.erp_receipts) && "text-danger-600 font-semibold")}>{q(l.ifms_receipts)}</td>
                      <td className={cn("text-right font-mono", differs(l.ifms_sales, l.erp_sales) && "text-danger-600 font-semibold")}>{q(l.ifms_sales)}</td>
                      <td className={cn("text-right font-mono font-bold", differs(l.ifms_closing, l.erp_closing) && "text-danger-600")}>{q(l.ifms_closing)}</td>
                      <td className="text-right font-mono border-l">{q(l.erp_subsidised_qty)}</td>
                      <td className={cn("text-right font-mono", l.pos_qty !== null && differs(l.pos_qty, l.erp_subsidised_qty) && "text-danger-600 font-semibold")}>{q(l.pos_qty)}</td>
                      <td className="text-right border-l">
                        {l.exception_count === 0
                          ? <CheckCircle2 className="w-4 h-4 text-leaf-600 inline" aria-label="No exceptions" />
                          : <span className="text-danger-600 font-semibold">{l.exception_count}</span>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
            {run.gl_stock_value !== null && run.subledger_stock_value !== null && (
              <p className={cn("px-4 py-3 text-xs border-t border-surface-border",
                Math.abs(Number(run.gl_stock_value) - Number(run.subledger_stock_value)) > 1 ? "text-danger-600" : "text-ink-muted")}>
                Whole company on {formatDate(run.period_to)}: stock account 1020 {formatCurrency(Number(run.gl_stock_value))} ·
                stock at batch cost incl. goods in transit {formatCurrency(Number(run.subledger_stock_value))}
              </p>
            )}
          </div>

          <div className="card">
            <div className="p-4 border-b border-surface-border flex flex-wrap items-center gap-3">
              <h2 className="text-sm font-semibold flex items-center gap-2">
                <AlertTriangle className="w-4 h-4" />Agriculture Reconciliation Exception Register
                {detail && <span className={cn("badge text-2xs", openCount > 0 ? "badge-danger" : "badge-success")}>{openCount} open</span>}
              </h2>
              <select className="form-input text-sm ml-auto" value={source} onChange={(e) => setSource(e.target.value)} aria-label="Source filter">
                <option value="">All sources</option>
                {Object.entries(SOURCE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
              <select className="form-input text-sm" value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Status filter">
                <option value="OPEN">Open</option>
                <option value="RESOLVED">Resolved</option>
                <option value="ACCEPTED">Accepted</option>
                <option value="">All</option>
              </select>
              <button onClick={exportExceptions} disabled={!detail || detail.exceptions.length === 0} className="btn-ghost text-sm flex items-center gap-1 disabled:opacity-50">
                <Download className="w-4 h-4" />CSV
              </button>
            </div>
            <div className="overflow-x-auto">
              {!detail ? <p className="p-6 text-sm text-ink-muted">Loading…</p> : shownExceptions.length === 0 ? (
                <p className="p-10 text-center text-sm text-ink-muted">
                  {detail.exceptions.length === 0 ? "No differences found. All sources agree for this period." : "Nothing in this view."}
                </p>
              ) : (
                <table className="data-table">
                  <thead><tr><th>Source</th><th>Exception</th><th>Product / location</th><th>Reference</th><th className="text-right">ERP</th><th className="text-right">Other</th><th className="text-right">Diff.</th><th>Detail</th><th>Status</th></tr></thead>
                  <tbody>
                    {shownExceptions.map((x) => (
                      <tr key={x.id}>
                        <td><span className="badge badge-gray text-2xs">{SOURCE_LABEL[x.source] ?? x.source}</span></td>
                        <td className="text-sm font-medium">{TYPE_LABEL[x.exception_type] ?? x.exception_type}</td>
                        <td className="text-sm">{x.products?.name ?? "—"}{x.locations?.name && <div className="text-xs text-ink-faint">{x.locations.name}</div>}</td>
                        <td className="font-mono text-xs">{x.reference ?? "—"}</td>
                        <td className="text-right font-mono text-sm">{q(x.erp_value)}</td>
                        <td className="text-right font-mono text-sm">{q(x.other_value)}</td>
                        <td className={cn("text-right font-mono text-sm", x.difference !== null && Number(x.difference) !== 0 && "text-danger-600")}>{q(x.difference)}</td>
                        <td className="text-xs text-ink-muted max-w-[320px]">{x.detail}</td>
                        <td className="whitespace-nowrap">
                          {x.status === "OPEN" ? (
                            <div className="flex gap-1">
                              <button onClick={() => resolve(x, "RESOLVED")} className="btn-ghost text-xs">Resolved</button>
                              <button onClick={() => resolve(x, "ACCEPTED")} className="btn-ghost text-xs">Accept</button>
                            </div>
                          ) : (
                            <div>
                              <span className={cn("badge text-2xs", x.status === "RESOLVED" ? "badge-success" : "badge-info")}>{x.status === "RESOLVED" ? "Resolved" : "Accepted"}</span>
                              {x.resolution_note && <div className="text-xs text-ink-faint mt-1 max-w-[220px]">{x.resolution_note}</div>}
                            </div>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </div>
          </div>
        </>
      )}
    </div>
  );
}
