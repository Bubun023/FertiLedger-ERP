"use client";

import { useState, useTransition } from "react";
import { toast } from "sonner";
import { Upload, FileSpreadsheet, AlertCircle, CheckCircle2, X } from "lucide-react";
import { cn, formatDate, formatDateTime } from "@/lib/utils";
import { parseCsv } from "@/lib/csv";
import { mapColumns, buildLines, FIELD_LABEL, REQUIRED_FIELDS, type IfmsField, type IfmsStockLine as ParsedLine } from "@/lib/ifms-stock";
import { importIfmsStatement, getIfmsStatementLines, type IfmsStatement, type IfmsStockLine } from "@/actions/agri";

const STATUS_LABEL: Record<string, string> = {
  OK: "Mapped",
  PRODUCT_NOT_MAPPED: "Product not found",
  WAREHOUSE_NOT_MAPPED: "Warehouse not found",
  UNIT_NOT_CONVERTIBLE: "Unit cannot be converted",
  DUPLICATE_IN_FILE: "Repeated in file",
  INVALID: "Invalid line",
};

const monthStart = () => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), 1).toISOString().slice(0, 10); };
const today = () => new Date().toISOString().slice(0, 10);
const q = (n: number | null) => (n === null || n === undefined ? "—" : Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 }));

type Parsed = { filename: string; lines: ParsedLine[]; errors: { row: number; message: string }[]; missing: IfmsField[]; mapped: IfmsField[]; headers: string[] };

export default function IfmsStockClient({ initialStatements }: { initialStatements: IfmsStatement[] }) {
  const [statements, setStatements] = useState(initialStatements);
  const [dealer, setDealer] = useState("");
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(today());
  const [unit, setUnit] = useState<"MT" | "ERP">("MT");
  const [parsed, setParsed] = useState<Parsed | null>(null);
  const [fileError, setFileError] = useState("");
  const [pending, start] = useTransition();
  const [open, setOpen] = useState<IfmsStatement | null>(null);
  const [lines, setLines] = useState<IfmsStockLine[] | null>(null);

  async function onFile(e: React.ChangeEvent<HTMLInputElement>) {
    setFileError(""); setParsed(null);
    const file = e.target.files?.[0];
    if (!file) return;
    if (file.size > 10 * 1024 * 1024) { setFileError("File is larger than 10 MB."); return; }
    if (!/\.(csv|txt|tsv)$/i.test(file.name)) { setFileError("Please upload a .csv file (export the portal report as CSV)."); return; }
    const rows = parseCsv(await file.text());
    if (rows.length < 2) { setFileError("The file has no data rows."); return; }
    const cm = mapColumns(rows[0]);
    const { lines: ls, errors } = cm.missing.length ? { lines: [], errors: [] } : buildLines(rows, cm);
    setParsed({ filename: file.name, lines: ls, errors, missing: cm.missing, mapped: Object.keys(cm.map) as IfmsField[], headers: rows[0] });
  }

  function runImport() {
    if (!parsed) return;
    start(async () => {
      const res = await importIfmsStatement({ filename: parsed.filename, dealerId: dealer, periodFrom: from, periodTo: to, qtyUnit: unit, lines: parsed.lines });
      if (!res.success) { toast.error(res.error); return; }
      setStatements((p) => [res.statement, ...p]);
      setParsed(null);
      toast.success(`Imported ${res.statement.total_lines} lines: ${res.statement.mapped_lines} mapped, ${res.statement.unmapped_lines} need attention.`);
      void view(res.statement);
    });
  }

  async function view(s: IfmsStatement) {
    setOpen(s); setLines(null);
    try { setLines(await getIfmsStatementLines(s.id)); }
    catch (err) { toast.error(err instanceof Error ? err.message : "Could not load the statement"); setOpen(null); }
  }

  const canImport = !!parsed && parsed.missing.length === 0 && parsed.errors.length === 0 && parsed.lines.length > 0 && dealer.trim() && from && to && to >= from;

  return (
    <div className="space-y-6">
      <div className="card p-5 space-y-4">
        <h2 className="text-sm font-semibold flex items-center gap-2"><Upload className="w-4 h-4" />Import a stock statement</h2>
        <div className="grid grid-cols-1 sm:grid-cols-5 gap-3">
          <label className="text-xs text-ink-muted">iFMS dealer ID *<input className="form-input w-full" value={dealer} onChange={(e) => setDealer(e.target.value)} /></label>
          <label className="text-xs text-ink-muted">Period from *<input type="date" className="form-input w-full" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label className="text-xs text-ink-muted">Period to *<input type="date" className="form-input w-full" value={to} onChange={(e) => setTo(e.target.value)} /></label>
          <label className="text-xs text-ink-muted">Quantities in *
            <select className="form-input w-full" value={unit} onChange={(e) => setUnit(e.target.value as "MT" | "ERP")}>
              <option value="MT">Metric tonnes (converted per product)</option>
              <option value="ERP">Same unit as the product (bags, kg…)</option>
            </select>
          </label>
          <label className="text-xs text-ink-muted">CSV file *<input type="file" accept=".csv,.tsv,.txt,text/csv" className="form-input w-full text-sm" onChange={onFile} /></label>
        </div>
        <p className="text-xs text-ink-faint">
          Products are matched by their <strong>FMS Product Code</strong> (Products screen). A warehouse column, if present, is matched to the
          location <strong>code</strong>. Tonnes are converted using the product&apos;s unit (MT, KG, QTL) or its pack size in KG (bags).
        </p>

        {fileError && <p className="text-sm text-danger-600 flex items-center gap-2"><AlertCircle className="w-4 h-4" />{fileError}</p>}

        {parsed && (
          <div className="border border-surface-border rounded-lg p-4 space-y-3 bg-surface-subtle">
            <p className="text-sm font-medium flex items-center gap-2"><FileSpreadsheet className="w-4 h-4" />{parsed.filename}</p>
            <div className="flex flex-wrap gap-2 text-xs">
              {(Object.keys(FIELD_LABEL) as IfmsField[]).map((f) => (
                <span key={f} className={cn("badge", parsed.mapped.includes(f) ? "badge-success" : REQUIRED_FIELDS.includes(f) ? "badge-danger" : "badge-gray")}>
                  {FIELD_LABEL[f]}: {parsed.mapped.includes(f) ? "found" : REQUIRED_FIELDS.includes(f) ? "MISSING" : "not in file"}
                </span>
              ))}
            </div>
            {parsed.missing.length > 0 && (
              <p className="text-sm text-danger-600">
                Could not find a column for: {parsed.missing.map((m) => FIELD_LABEL[m]).join(", ")}. Columns in your file: {parsed.headers.join(" | ")}.
                Rename the header(s) (e.g. &quot;Product Code&quot;, &quot;Closing Stock&quot;) and upload again.
              </p>
            )}
            {parsed.errors.length > 0 && (
              <div className="text-sm text-danger-600">
                <p className="font-medium">{parsed.errors.length} row(s) have problems. Fix the file and upload again (nothing is imported until the file is clean):</p>
                <ul className="list-disc ml-5 mt-1">{parsed.errors.slice(0, 8).map((er) => <li key={er.row}>Row {er.row}: {er.message}</li>)}</ul>
                {parsed.errors.length > 8 && <p className="mt-1">…and {parsed.errors.length - 8} more.</p>}
              </div>
            )}
            {parsed.missing.length === 0 && parsed.errors.length === 0 && (
              <p className="text-sm text-leaf-700 flex items-center gap-2"><CheckCircle2 className="w-4 h-4" />{parsed.lines.length} stock lines read and ready to import.</p>
            )}
            <button onClick={runImport} disabled={!canImport || pending} className="btn-primary disabled:opacity-50">
              {pending ? "Importing…" : "Import statement"}
            </button>
          </div>
        )}
      </div>

      <div className="card">
        <div className="p-4 border-b border-surface-border"><h2 className="text-sm font-semibold">Imported statements</h2></div>
        <div className="overflow-x-auto">
          {statements.length === 0 ? (
            <p className="p-10 text-center text-sm text-ink-muted">No statements yet. Download the dealer stock report from the iFMS portal as CSV and upload it above.</p>
          ) : (
            <table className="data-table">
              <thead><tr><th>Imported</th><th>File</th><th>Dealer</th><th>Period</th><th>Unit</th><th className="text-right">Lines</th><th className="text-right">Mapped</th><th className="text-right">Need attention</th><th></th></tr></thead>
              <tbody>
                {statements.map((s) => (
                  <tr key={s.id}>
                    <td className="text-sm">{formatDateTime(s.created_at)}</td>
                    <td className="text-sm">{s.filename ?? "—"}</td>
                    <td className="font-mono text-xs">{s.fms_dealer_id}</td>
                    <td className="text-sm">{formatDate(s.period_from)} – {formatDate(s.period_to)}</td>
                    <td className="text-sm">{s.qty_unit === "MT" ? "Tonnes" : "Product unit"}</td>
                    <td className="text-right font-mono text-sm">{s.total_lines}</td>
                    <td className="text-right font-mono text-sm text-leaf-700">{s.mapped_lines}</td>
                    <td className={cn("text-right font-mono text-sm", s.unmapped_lines > 0 && "text-danger-600 font-semibold")}>{s.unmapped_lines}</td>
                    <td className="text-right"><button onClick={() => view(s)} className="btn-ghost text-xs">View</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      </div>

      {open && (
        <>
          <div className="fixed inset-0 bg-black/50 z-40" onClick={() => setOpen(null)} aria-hidden />
          <div className="fixed right-0 top-0 h-full w-full max-w-5xl bg-white z-50 shadow-xl p-6 overflow-y-auto space-y-4">
            <div className="flex items-start justify-between">
              <div>
                <h2 className="text-lg font-semibold">{open.filename ?? "Statement"}</h2>
                <p className="text-sm text-ink-muted">Dealer {open.fms_dealer_id} · {formatDate(open.period_from)} – {formatDate(open.period_to)} · quantities shown in your product units</p>
              </div>
              <button onClick={() => setOpen(null)} className="p-1.5 hover:bg-surface-border rounded-lg" aria-label="Close"><X className="w-5 h-5" /></button>
            </div>
            {!lines ? <p className="text-sm text-ink-muted">Loading…</p> : (
              <table className="data-table">
                <thead><tr><th>#</th><th>Portal code</th><th>Product</th><th>Warehouse</th><th className="text-right">Opening</th><th className="text-right">Receipts</th><th className="text-right">Sales</th><th className="text-right">Closing</th><th>Result</th></tr></thead>
                <tbody>
                  {lines.map((l) => (
                    <tr key={l.id}>
                      <td className="text-xs text-ink-faint">{l.line_no}</td>
                      <td className="font-mono text-xs">{l.fms_product_code ?? "—"}</td>
                      <td className="text-sm">{l.products?.name ?? l.product_name ?? "—"}</td>
                      <td className="text-sm">{l.locations?.name ?? l.warehouse_code ?? "All"}</td>
                      <td className="text-right font-mono text-sm">{q(l.map_status === "OK" ? l.opening_qty : l.raw_opening)}</td>
                      <td className="text-right font-mono text-sm">{q(l.map_status === "OK" ? l.receipt_qty : l.raw_receipts)}</td>
                      <td className="text-right font-mono text-sm">{q(l.map_status === "OK" ? l.sale_qty : l.raw_sales)}</td>
                      <td className="text-right font-mono text-sm">{q(l.map_status === "OK" ? l.closing_qty : l.raw_closing)}</td>
                      <td>
                        <span className={cn("badge text-2xs", l.map_status === "OK" ? "badge-success" : "badge-danger")}>{STATUS_LABEL[l.map_status] ?? l.map_status}</span>
                        {l.note && <div className="text-xs text-ink-faint mt-1 max-w-[260px]">{l.note}</div>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}
    </div>
  );
}
