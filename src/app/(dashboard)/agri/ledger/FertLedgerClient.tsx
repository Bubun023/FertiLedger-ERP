"use client";

import { useMemo, useState } from "react";
import { Download, Sprout } from "lucide-react";
import { cn } from "@/lib/utils";
import type { FertLedgerRow } from "@/actions/agri";

type Level = "product" | "location" | "batch";

const QTY_COLS = [
  ["opening", "Opening"],
  ["receipt_own", "Receipt (own)"],
  ["receipt_cf", "Receipt (C&F)"],
  ["opening_entry", "Opening entry"],
  ["transfer_in", "Transfer in"],
  ["sale_wholesale", "Sale: dealer"],
  ["sale_retail", "Sale: retailer"],
  ["sale_farmer", "Sale: farmer"],
  ["sale_other", "Sale: other"],
  ["sales_return", "Sales return"],
  ["purchase_return", "Purchase return"],
  ["transfer_out", "Transfer out"],
  ["damaged", "Damaged"],
  ["expired", "Expired"],
  ["shortage", "Shortage"],
  ["excess", "Excess"],
  ["other_in", "Swap in"],
  ["other_out", "Swap out"],
  ["closing", "Closing"],
] as const;
type QtyKey = (typeof QTY_COLS)[number][0];

const fmt = (n: number) => (n === 0 ? "–" : n.toLocaleString("en-IN", { maximumFractionDigits: 3 }));

/** CSV cell: quote everything, and neutralise spreadsheet formulas. */
function csvCell(v: unknown): string {
  let s = v === null || v === undefined ? "" : String(v);
  if (/^[=+\-@\t\r]/.test(s) && !/^-?\d+(\.\d+)?$/.test(s)) s = "'" + s;
  return `"${s.replace(/"/g, '""')}"`;
}

function aggregate(rows: FertLedgerRow[], level: Level): FertLedgerRow[] {
  if (level === "batch") return rows;
  const map = new Map<string, FertLedgerRow>();
  for (const r of rows) {
    const key = level === "product" ? r.product_id : `${r.product_id}|${r.location_id ?? ""}`;
    const cur = map.get(key);
    if (!cur) {
      map.set(key, {
        ...r,
        batch_id: null, batch_number: null,
        ...(level === "product" ? { location_id: null, location_name: null, location_kind: "" } : {}),
      });
      continue;
    }
    for (const [k] of QTY_COLS) cur[k] = Number(cur[k]) + Number(r[k]);
  }
  return Array.from(map.values());
}

export default function FertLedgerClient({ rows, from, to }: { rows: FertLedgerRow[]; from: string; to: string }) {
  const [level, setLevel] = useState<Level>("location");
  const [search, setSearch] = useState("");
  const [subsidy, setSubsidy] = useState<"" | "Y" | "N">("");

  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    const filtered = rows.filter((r) =>
      (!subsidy || (subsidy === "Y") === r.is_subsidised) &&
      (!q || r.product_name.toLowerCase().includes(q) || (r.grade ?? "").toLowerCase().includes(q)
        || (r.manufacturer ?? "").toLowerCase().includes(q) || (r.batch_number ?? "").toLowerCase().includes(q)));
    return aggregate(filtered, level);
  }, [rows, level, search, subsidy]);

  const totals = useMemo(() => {
    const t = Object.fromEntries(QTY_COLS.map(([k]) => [k, 0])) as Record<QtyKey, number>;
    for (const r of shown) for (const [k] of QTY_COLS) t[k] += Number(r[k]);
    return t;
  }, [shown]);
  const mixedUnits = new Set(shown.map((r) => r.uom)).size > 1;

  function exportCsv() {
    const header = ["Product", "Code", "Category", "Manufacturer", "Grade", "Subsidised", "Pack", "UoM",
      ...(level !== "product" ? ["Location", "Location type"] : []), ...(level === "batch" ? ["Batch"] : []),
      ...QTY_COLS.map(([, l]) => l)];
    const lines = shown.map((r) => [
      r.product_name, r.product_code, r.category, r.manufacturer, r.grade, r.is_subsidised ? "Yes" : "No",
      r.pack_size ? `${r.pack_size} ${r.pack_uom ?? ""}`.trim() : "", r.uom,
      ...(level !== "product" ? [r.location_name, r.location_kind] : []), ...(level === "batch" ? [r.batch_number] : []),
      ...QTY_COLS.map(([k]) => Number(r[k])),
    ].map(csvCell).join(","));
    const title = [`Statutory fertilizer ledger ${from} to ${to}`].map(csvCell).join(",");
    const blob = new Blob(["﻿" + [title, header.map(csvCell).join(","), ...lines].join("\r\n")], { type: "text/csv;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url; a.download = `statutory-fertilizer-ledger-${from}-to-${to}.csv`; a.click();
    URL.revokeObjectURL(url);
  }

  return (
    <div className="space-y-4">
      <div className="grid grid-cols-2 lg:grid-cols-5 gap-4">
        <div className="stat-card"><p className="stat-label">Opening</p><p className="stat-value">{fmt(totals.opening)}</p></div>
        <div className="stat-card"><p className="stat-label">Receipts</p><p className="stat-value">{fmt(totals.receipt_own + totals.receipt_cf + totals.opening_entry)}</p></div>
        <div className="stat-card"><p className="stat-label">Sales (net of returns)</p>
          <p className="stat-value">{fmt(totals.sale_wholesale + totals.sale_retail + totals.sale_farmer + totals.sale_other - totals.sales_return)}</p></div>
        <div className="stat-card"><p className="stat-label">Losses</p><p className="stat-value">{fmt(totals.damaged + totals.expired + totals.shortage - totals.excess)}</p></div>
        <div className="stat-card"><p className="stat-label">Closing book stock</p><p className="stat-value">{fmt(totals.closing)}</p></div>
      </div>
      {mixedUnits && <p className="text-xs text-ink-muted">Totals add products with different units of measure; read them per product.</p>}

      <div className="card p-4 flex flex-wrap items-end gap-3">
        <input className="form-input text-sm w-full sm:w-64" type="search" placeholder="Search product, grade, maker, batch…"
          value={search} onChange={(e) => setSearch(e.target.value)} />
        <select className="form-input text-sm" value={subsidy} onChange={(e) => setSubsidy(e.target.value as "" | "Y" | "N")} aria-label="Subsidy filter">
          <option value="">Subsidised and non-subsidised</option>
          <option value="Y">Subsidised only</option>
          <option value="N">Non-subsidised only</option>
        </select>
        <div className="flex rounded-lg border border-surface-border overflow-hidden text-sm">
          {(["product", "location", "batch"] as Level[]).map((l) => (
            <button key={l} type="button" onClick={() => setLevel(l)}
              className={cn("px-3 py-1.5", level === l ? "bg-leaf-600 text-white" : "bg-white text-ink-muted")}>
              By {l}
            </button>
          ))}
        </div>
        <button onClick={exportCsv} disabled={shown.length === 0} className="btn-primary ml-auto flex items-center gap-2 disabled:opacity-50">
          <Download className="w-4 h-4" />Export CSV
        </button>
      </div>

      <div className="card overflow-x-auto">
        {shown.length === 0 ? (
          <div className="p-12 text-center">
            <Sprout className="w-8 h-8 text-ink-faint mx-auto mb-3" strokeWidth={1.5} />
            <p className="text-ink-muted font-medium">No fertilizer stock or movements in this period</p>
            <p className="text-sm text-ink-faint mt-1">Posted purchases, sales, transfers and adjustments of FERTILIZER products appear here.</p>
          </div>
        ) : (
          <table className="data-table text-xs">
            <thead>
              <tr>
                <th className="sticky left-0 bg-surface-subtle">Product</th>
                {level !== "product" && <th>Location</th>}
                {level === "batch" && <th>Batch</th>}
                {QTY_COLS.map(([k, l]) => <th key={k} className={cn("text-right whitespace-nowrap", k === "closing" && "font-bold")}>{l}</th>)}
              </tr>
            </thead>
            <tbody>
              {shown.map((r) => (
                <tr key={`${r.product_id}|${r.location_id ?? ""}|${r.batch_id ?? ""}`}>
                  <td className="sticky left-0 bg-white min-w-[200px]">
                    <div className="font-medium text-sm">{r.product_name}</div>
                    <div className="text-ink-faint">
                      {[r.grade, r.manufacturer, r.pack_size ? `${r.pack_size} ${r.pack_uom ?? ""}`.trim() : null, r.uom].filter(Boolean).join(" · ")}
                      {r.is_subsidised && <span className="badge badge-green text-2xs ml-1">Subsidised</span>}
                    </div>
                  </td>
                  {level !== "product" && (
                    <td className="whitespace-nowrap">{r.location_name ?? "—"}
                      {r.location_kind === "CF" && <span className="badge badge-gold text-2xs ml-1">C&amp;F</span>}</td>
                  )}
                  {level === "batch" && <td className="font-mono">{r.batch_number ?? "—"}</td>}
                  {QTY_COLS.map(([k]) => (
                    <td key={k} className={cn("text-right font-mono", k === "closing" && "font-bold")}>{fmt(Number(r[k]))}</td>
                  ))}
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr className="font-semibold bg-surface-subtle">
                <td className="sticky left-0 bg-surface-subtle">Total</td>
                {level !== "product" && <td />}
                {level === "batch" && <td />}
                {QTY_COLS.map(([k]) => <td key={k} className="text-right font-mono">{fmt(totals[k])}</td>)}
              </tr>
            </tfoot>
          </table>
        )}
      </div>
      <p className="text-xs text-ink-faint">
        Sales are grouped by the buyer&apos;s current fertilizer authorization (Parties). Swap in/out are memo-purchase settlements and
        stock journals, not physical gains or losses. Physical, iFMS and GST comparisons are on the 4-Way Reconciliation screen.
      </p>
    </div>
  );
}
