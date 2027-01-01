"use client";

import { useEffect, useRef, useState } from "react";
import Link from "next/link";
import { Download, Printer, X } from "lucide-react";
import { getPurchaseAnalytics } from "@/actions/purchase-analytics";
import { downloadCsv } from "@/lib/csv-export";
import { orderQuery } from "@/lib/order-list";
import { billFilters } from "@/lib/purchase-list";
import {
  addRows, KINDS, MEASURES, monthLabel, monthsBetween, pick, presets, show, sumCells,
  type Analytics, type AnalyticsRow, type GroupBy, type Measure, type SupplierKind,
} from "@/lib/purchase-analytics";

const CATEGORIES = [["FERTILIZER", "Fertilizer"], ["SEED", "Seed"], ["PESTICIDE", "Pesticide"], ["WEEDICIDE", "Weedicide"], ["FUNGICIDE", "Fungicide"],
  ["INSECTICIDE", "Insecticide"], ["RODENTICIDE", "Rodenticide"]];
type Query = { from: string; to: string; by: GroupBy; kind: SupplierKind | ""; category: string; only: { id: string; name: string } | null };

export default function PurchaseAnalyticsClient({ today }: { today: string }) {
  const ranges = presets(today);
  const [q, setQ] = useState<Query>({ from: ranges[2][1], to: today, by: "SUPPLIER", kind: "", category: "", only: null });
  const [measure, setMeasure] = useState<Measure>("bills");
  const [data, setData] = useState<{ q: Query; a: Analytics } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const last = useRef(0);

  useEffect(() => {
    const mine = ++last.current;
    setLoading(true);
    getPurchaseAnalytics({
      from: q.from, to: q.to, by: q.by, kind: q.kind || null, category: q.category || null,
      // opened from a supplier = its products; from a product = its suppliers
      supplier: q.by === "PRODUCT" ? q.only?.id : null, product: q.by === "SUPPLIER" ? q.only?.id : null,
    }).catch(() => ({ error: "Could not reach the server. Try again." })).then((r) => {
      if (mine !== last.current) return;      // an older answer
      setLoading(false);
      if ("error" in r) { setError(r.error); setData(null); } else { setError(null); setData({ q, a: r }); }
    });
  }, [q]);

  const set = (x: Partial<Query>) => setQ((p) => ({ ...p, ...x }));
  const turn = (by: GroupBy, only: Query["only"] = null) => { set({ by, only }); if (by === "SUPPLIER" && measure === "qty") setMeasure("tonnes"); };
  const a = data?.a, shown = data?.q ?? q;       // what the table stands for, also while the next one loads
  const all = a ? monthsBetween(shown.from, shown.to) : [];
  const first = all.findIndex((k) => a?.totals[k]);
  const months = all.slice(Math.max(first, 0));      // months before the first purchase are left out
  const m = measure, product = shown.by === "PRODUCT";
  const grand = a && m !== "qty" ? sumCells(a.totals, m) : null;
  const groups: [string, AnalyticsRow[]][] = !a ? [] : product ? [["", a.rows]]
    : KINDS.map(([k, label]): [string, AnalyticsRow[]] => [label, a.rows.filter((r) => r.kind === k)]).filter(([, r]) => r.length);
  const total = (k?: string) => (!a || m === "qty" ? null : k ? pick(a.totals[k], m) : grand);

  const download = () => {
    if (!a) return;
    const line = (r: AnalyticsRow) => [product ? r.category : KINDS.find(([k]) => k === r.kind)?.[1], r.code, r.name, ...(m === "qty" ? [r.unit] : []),
      ...months.map((k) => pick(r.months[k], m) ?? (m === "tonnes" && r.months[k] ? "" : 0)), sumCells(r.months, m) ?? ""];
    downloadCsv(`purchase-analytics-${m}-${shown.from}-to-${shown.to}.csv`,
      [product ? "Category" : "Type", "Code", product ? "Product" : "Supplier", ...(m === "qty" ? ["Unit"] : []), ...months.map(monthLabel), "Total"],
      [...groups.flatMap(([, rows]) => rows.map(line)), ...(m === "qty" ? [] : [["", "", "TOTAL", ...months.map((k) => total(k) ?? 0), grand ?? 0]])]);
  };
  const box = "input !w-auto !py-1.5 text-sm";

  return (
    <div className="max-w-7xl mx-auto space-y-5">
      <style>{"@media print { @page { size: A4 landscape; margin: 10mm } }"}</style>
      <div className="page-header">
        <div>
          <h1 className="page-title">Purchase Analytics</h1>
          <p className="page-subtitle">Posted purchase invoices month by month, by supplier or by product</p>
        </div>
        <div className="flex gap-2 print:hidden">
          <button className="btn btn-secondary inline-flex items-center gap-2" onClick={download} disabled={!a?.rows.length}><Download className="w-4 h-4" />Excel (CSV)</button>
          <button className="btn btn-secondary inline-flex items-center gap-2" onClick={() => window.print()}><Printer className="w-4 h-4" />Print</button>
        </div>
      </div>

      <div className="card p-4 space-y-3 print:hidden">
        <div className="flex flex-wrap items-center gap-2">
          {([["SUPPLIER", "By supplier"], ["PRODUCT", "By product"]] as const).map(([k, label]) => (
            <button key={k} onClick={() => turn(k)} aria-pressed={q.by === k}
              className={`btn btn-sm ${q.by === k ? "btn-primary" : "btn-secondary"}`}>{label}</button>
          ))}
          <label className="flex items-center gap-2 text-sm text-ink-muted ml-2">Show
            <select value={measure} onChange={(e) => setMeasure(e.target.value as Measure)} className={box}>
              {MEASURES.filter(([k]) => k !== "qty" || q.by === "PRODUCT").map(([k, label]) => <option key={k} value={k}>{label}</option>)}
            </select>
          </label>
          <select aria-label="Type of supplier" value={q.kind} onChange={(e) => set({ kind: e.target.value as Query["kind"] })} className={box}>
            <option value="">All suppliers</option>{KINDS.map(([k, label]) => <option key={k} value={k}>{label}</option>)}
          </select>
          <select aria-label="Category" value={q.category} onChange={(e) => set({ category: e.target.value })} className={box}>
            <option value="">All categories</option>{CATEGORIES.map(([k, label]) => <option key={k} value={k}>{label}</option>)}
          </select>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {ranges.map(([label, from, to]) => (
            <button key={label} onClick={() => set({ from, to })} className={`btn btn-sm ${q.from === from && q.to === to ? "btn-primary" : "btn-secondary"}`}>{label}</button>
          ))}
          <input type="date" aria-label="From" value={q.from} onChange={(e) => e.target.value && set({ from: e.target.value })} className={box} />
          <span className="text-sm text-ink-muted">to</span>
          <input type="date" aria-label="To" value={q.to} onChange={(e) => e.target.value && set({ to: e.target.value })} className={box} />
        </div>
      </div>

      {q.only && (
        <div className="flex items-center gap-2 text-sm text-ink">
          <span>{q.by === "PRODUCT" ? "Products bought from" : "Suppliers of"} <strong>{q.only.name}</strong></span>
          <button onClick={() => turn(q.by === "PRODUCT" ? "SUPPLIER" : "PRODUCT")} className="btn btn-secondary btn-sm inline-flex items-center gap-1 print:hidden"><X className="w-3.5 h-3.5" />Back to all</button>
        </div>
      )}
      <p className="hidden print:block text-sm">{MEASURES.find(([k]) => k === m)?.[1]}, {shown.from.split("-").reverse().join("-")} to {shown.to.split("-").reverse().join("-")}</p>
      {error && <div role="alert" className="rounded-lg border border-danger-200 bg-danger-50 p-3 text-sm text-danger-700">{error}</div>}

      {a && (
        <>
          <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
            {([["Bills", "bills"], ["Quantity (tonnes)", "tonnes"], ["Amount before GST", "value"], ["Amount with GST", "gross"]] as [string, Measure][]).map(([label, k]) => (
              <div key={k} className="card p-4"><p className="text-xs text-ink-muted">{label}</p><p className="text-lg font-semibold text-ink tabular-nums">{show(sumCells(a.totals, k), k)}</p></div>
            ))}
          </div>

          <div className="card overflow-hidden">
            <div className={`overflow-x-auto transition-opacity ${loading ? "opacity-50" : ""}`} aria-busy={loading}>
              <table className="w-full text-sm">
                <thead className="bg-surface-subtle text-ink-muted font-medium border-b border-surface-border">
                  <tr>
                    <th className="px-4 py-3 text-left">{product ? "Product" : "Supplier"}</th>
                    {m === "qty" && <th className="px-3 py-3 text-left">Unit</th>}
                    <th className="px-4 py-3 text-right">Total</th>
                    {m !== "qty" && <th className="px-4 py-3 text-right">Share</th>}
                    {months.map((k) => <th key={k} className="px-3 py-3 text-right whitespace-nowrap">{monthLabel(k)}</th>)}
                  </tr>
                </thead>
                {a.rows.length === 0 && <tbody><tr><td colSpan={months.length + 3} className="px-4 py-10 text-center text-ink-muted">No posted purchase invoice in this period.</td></tr></tbody>}
                {groups.map(([label, rows]) => (
                  <tbody key={label || "all"} className="divide-y divide-surface-border text-ink">
                    {label && (
                      <tr className="bg-surface-subtle/60 font-semibold">
                        <td className="px-4 py-2">{label} ({rows.length})</td>
                        <td className="px-4 py-2 text-right tabular-nums">{show(sumOf(rows, months, m), m)}</td>
                        <td className="px-4 py-2 text-right tabular-nums">{share(sumOf(rows, months, m), grand)}</td>
                        {months.map((k) => <td key={k} className="px-3 py-2 text-right tabular-nums">{show(addRows(rows, k, m), m)}</td>)}
                      </tr>
                    )}
                    {rows.map((r) => {
                      const sum = sumCells(r.months, m);
                      return (
                        <tr key={r.id} className="hover:bg-surface-subtle/50">
                          <td className="px-4 py-2.5 min-w-[12rem]">
                            {shown.only ? <span className="font-medium">{r.name}</span> : (
                              <button onClick={() => turn(product ? "SUPPLIER" : "PRODUCT", { id: r.id, name: r.name })} className="font-medium text-left text-leaf-700 hover:underline"
                                title={product ? "See who supplied it" : "See what was bought"}>{r.name}</button>
                            )}
                            {!product && <Link href={`/purchases/invoices${orderQuery(billFilters({ status: "POSTED", q: r.name, from: shown.from, to: shown.to }))}`} className="ml-2 text-xs text-ink-muted underline print:hidden">bills</Link>}
                          </td>
                          {m === "qty" && <td className="px-3 py-2.5 text-ink-muted">{r.unit}</td>}
                          <td className="px-4 py-2.5 text-right tabular-nums font-semibold whitespace-nowrap">{show(sum, m)}</td>
                          {m !== "qty" && <td className="px-4 py-2.5 text-right tabular-nums text-ink-muted">{share(sum, grand)}</td>}
                          {months.map((k) => <td key={k} className="px-3 py-2.5 text-right tabular-nums whitespace-nowrap">{show(pick(r.months[k], m), m)}</td>)}
                        </tr>
                      );
                    })}
                  </tbody>
                ))}
                {m !== "qty" && a.rows.length > 0 && (
                  <tfoot className="border-t-2 border-surface-border bg-surface-subtle font-semibold text-ink">
                    <tr>
                      <td className="px-4 py-3">Total</td>
                      <td className="px-4 py-3 text-right tabular-nums whitespace-nowrap">{show(grand, m)}</td><td />
                      {months.map((k) => <td key={k} className="px-3 py-3 text-right tabular-nums whitespace-nowrap">{show(total(k), m)}</td>)}
                    </tr>
                  </tfoot>
                )}
              </table>
            </div>
          </div>

          <ul className="text-xs text-ink-muted space-y-1 list-disc pl-4">
            <li>Freight, round-offs and debit notes are not in these figures. Debit notes of this period, all suppliers: ₹{show(a.debit_notes, "value")} before GST.</li>
            {product && m === "bills" && <li>A bill with two products counts once for each product, but only once in the total.</li>}
            {a.drafts > 0 && <li><Link href="/purchases/invoices?status=DRAFT" className="text-leaf-700 hover:underline">{a.drafts} draft invoice{a.drafts > 1 ? "s" : ""}</Link> of this period will count after posting.</li>}
            {a.unmarked > 0 && <li>{a.unmarked} supplier{a.unmarked > 1 ? "s are" : " is"} not marked as company or wholesaler: open <Link href="/master-data/parties" className="text-leaf-700 hover:underline">Parties</Link>, press Edit and choose it.</li>}
            {m === "tonnes" && a.not_weighed.length > 0 && <li>Not in tonnes, because the product has no pack size in KG: {a.not_weighed.slice(0, 5).join(", ")}{a.not_weighed.length > 5 ? ` and ${a.not_weighed.length - 5} more` : ""}.</li>}
          </ul>
        </>
      )}
      {!a && loading && <p className="text-sm text-ink-muted">Loading…</p>}
    </div>
  );
}

const sumOf = (rows: AnalyticsRow[], months: string[], m: Measure) => {
  const v = months.map((k) => addRows(rows, k, m)).filter((x): x is number => x !== null);
  return v.length ? v.reduce((x, y) => x + y, 0) : null;
};
const share = (n: number | null, of: number | null) => (n === null || !of ? "–" : `${((n / of) * 100).toFixed(1)}%`);
