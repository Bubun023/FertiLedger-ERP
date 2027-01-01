"use client";

import { Fragment, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Download, Printer } from "lucide-react";
import type { DistributorParty, DistributorRow, DistributorTrade } from "@/actions/distributors";
import { downloadCsv } from "@/lib/csv-export";
import { presets } from "@/lib/purchase-analytics";
import { formatCurrency, formatDate } from "@/lib/utils";

const q = (n: number | null) => (n ? Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 }) : "–");
const money = (n: number) => (n ? formatCurrency(n) : "–");
const sum = (rows: DistributorRow[], k: "sold_tonnes" | "sold_value" | "bought_tonnes" | "bought_value") => rows.reduce((s, r) => s + Number(r[k] ?? 0), 0);

export default function DistributorTradeClient({ data, from, to, today }: { data: DistributorTrade | { error: string }; from: string; to: string; today: string }) {
  const router = useRouter();
  const [loading, start] = useTransition();
  const go = (f: string, t: string) => start(() => router.replace(`/reports/distributors?from=${f}&to=${t}`, { scroll: false }));
  const bad = "error" in data;
  const parties = bad ? [] : data.parties, rows = bad ? [] : data.rows;
  const groups = parties.map((p) => ({ p, rows: rows.filter((r) => r.party_id === p.id) })).sort((a, b) => Number(b.rows.length > 0) - Number(a.rows.length > 0));

  const noWeight = Array.from(new Set(rows.filter((r) => (r.sold || r.bought) && r.sold_tonnes === null).map((r) => r.product)));

  const licence = (p: DistributorParty): [string, string] => !p.licence ? ["No wholesale fertilizer licence on file", "text-danger-600"]
    : p.valid_to && p.valid_to < today ? [`Licence ${p.licence} ended on ${formatDate(p.valid_to)}`, "text-danger-600"]
    : !p.verified ? [`Licence ${p.licence} is not checked yet`, "text-warning-600"]
    : [`Licence ${p.licence}${p.valid_to ? `, valid until ${formatDate(p.valid_to)}` : ""}`, "text-ink-muted"];

  const download = () => downloadCsv(`distributor-trade-${from}-to-${to}.csv`,
    ["Distributor", "GSTIN", "District", "Wholesale licence", "Product", "Code", "Unit", "Sold", "Sold (tonnes)", "Sold, before GST", "Bought", "Bought (tonnes)", "Bought, before GST", "On challan, not invoiced"],
    groups.flatMap(({ p, rows: list }) => list.map((r) => [p.name, p.gstin, p.district, p.licence, r.product, r.code, r.unit, r.sold, r.sold_tonnes, r.sold_value, r.bought, r.bought_tonnes, r.bought_value, r.waiting])));
  const box = "input !w-auto !py-1.5 text-sm";

  return (
    <div className="max-w-7xl mx-auto space-y-5">
      <style>{"@media print { @page { size: A4 landscape; margin: 10mm } }"}</style>
      <div className="page-header">
        <div>
          <h1 className="page-title">Distributor Trade</h1>
          <p className="page-subtitle">Goods sold to and bought from other distributors, from posted invoices. Returns are taken off.</p>
        </div>
        <div className="flex gap-2 print:hidden">
          <button className="btn btn-secondary inline-flex items-center gap-2" onClick={download} disabled={!rows.length}><Download className="w-4 h-4" />Excel (CSV)</button>
          <button className="btn btn-secondary inline-flex items-center gap-2" onClick={() => window.print()}><Printer className="w-4 h-4" />Print</button>
        </div>
      </div>

      <div className="flex flex-wrap items-center gap-2 print:hidden">
        {presets(today).map(([label, f, t]) => (
          <button key={label} onClick={() => go(f, t)} aria-pressed={f === from && t === to} className={`btn btn-sm ${f === from && t === to ? "btn-primary" : "btn-secondary"}`}>{label}</button>
        ))}
        <input type="date" aria-label="From" value={from} onChange={(e) => e.target.value && go(e.target.value, to)} className={box} />
        <span className="text-sm text-ink-muted">to</span>
        <input type="date" aria-label="To" value={to} onChange={(e) => e.target.value && go(from, e.target.value)} className={box} />
      </div>
      <p className="hidden print:block text-sm">{formatDate(from)} to {formatDate(to)}</p>

      {bad && <div role="alert" className="rounded-lg border border-danger-200 bg-danger-50 p-3 text-sm text-danger-700">{data.error}</div>}
      {!bad && (
        <>
          <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
            {([["Sold (tonnes)", q(sum(rows, "sold_tonnes"))], ["Sold, before GST", money(sum(rows, "sold_value"))],
               ["Bought (tonnes)", q(sum(rows, "bought_tonnes"))], ["Bought, before GST", money(sum(rows, "bought_value"))]]).map(([label, v]) => (
              <div key={label} className="card p-4"><p className="text-xs text-ink-muted">{label}</p><p className="text-lg font-semibold text-ink tabular-nums">{v}</p></div>
            ))}
          </div>
          {noWeight.length > 0 && <p className="text-xs text-ink-muted">Not in the tonnes, because the pack size in KG is not filled in: {noWeight.join(", ")}.</p>}
          <div className="card overflow-hidden">
            <div className={`overflow-x-auto transition-opacity ${loading ? "opacity-50" : ""}`} aria-busy={loading}>
              <table className="w-full text-sm">
                <thead className="bg-surface-subtle text-ink-muted font-medium border-b border-surface-border">
                  <tr>
                    <th className="px-4 py-3 text-left">Product</th><th className="px-3 py-3 text-left">Unit</th>
                    {["Sold", "Sold, before GST", "Bought", "Bought, before GST", "On challan, not invoiced"].map((h) => <th key={h} className="px-3 py-3 text-right">{h}</th>)}
                  </tr>
                </thead>
                <tbody className="divide-y divide-surface-border text-ink">
                  {groups.length === 0 && (
                    <tr><td colSpan={7} className="px-4 py-10 text-center text-ink-muted">No distributor yet. In Master Data &gt; Parties, choose &quot;Distributor of another area&quot; as the kind of customer.</td></tr>
                  )}
                  {groups.map(({ p, rows: list }) => {
                    const [text, tone] = licence(p);
                    return (
                      <Fragment key={p.id}>
                        <tr className="bg-surface-subtle/60">
                          <td colSpan={7} className="px-4 py-2">
                            <span className="font-semibold">{p.name}</span>
                            <span className="ml-2 text-xs text-ink-muted">{[p.gstin, p.district].filter(Boolean).join(" · ")}</span>
                            {p.is_distributor ? <span className={`ml-2 text-xs ${tone}`}>{text}</span> : <span className="ml-2 text-xs text-ink-muted">Wholesaler we buy from</span>}
                          </td>
                        </tr>
                        {list.length === 0 && <tr><td colSpan={7} className="px-4 py-2 text-ink-muted">Nothing in this period.</td></tr>}
                        {list.map((r) => (
                          <tr key={r.product_id}>
                            <td className="px-4 py-2 min-w-[12rem]">{r.product}</td><td className="px-3 py-2">{r.unit}</td>
                            <td className="px-3 py-2 text-right tabular-nums">{q(r.sold)}</td><td className="px-3 py-2 text-right tabular-nums">{money(r.sold_value)}</td>
                            <td className="px-3 py-2 text-right tabular-nums">{q(r.bought)}</td><td className="px-3 py-2 text-right tabular-nums">{money(r.bought_value)}</td>
                            <td className={`px-3 py-2 text-right tabular-nums ${r.waiting ? "text-warning-600 font-medium" : ""}`}>{q(r.waiting)}</td>
                          </tr>
                        ))}
                      </Fragment>
                    );
                  })}
                </tbody>
              </table>
            </div>
          </div>
        </>
      )}
    </div>
  );
}
