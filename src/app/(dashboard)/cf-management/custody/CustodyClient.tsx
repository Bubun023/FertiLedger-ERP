"use client";

import { istToday } from "@/lib/ist";
import { useMemo, useState } from "react";
import { Download } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import type { CustodyRow } from "@/actions/cf-dispatch";

const q = (n: number) => Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 });
const CUSTODY_LABEL: Record<string, string> = {
  OWN: "Own staff", CF_AGENT: "C&F agent", COMPANY: "Company", THIRD_PARTY: "Third party",
  GOVERNMENT: "Government", CUSTOMER: "Customer", IN_TRANSIT: "In transit",
};

export default function CustodyClient({ rows }: { rows: CustodyRow[] }) {
  const [custody, setCustody] = useState("ALL");
  const [location, setLocation] = useState("ALL");
  const [fertOnly, setFertOnly] = useState(false);
  const [search, setSearch] = useState("");

  const locations = useMemo(() => Array.from(new Map(rows.map((r) => [r.location_id, r.location_name])).entries())
    .sort((a, b) => a[1].localeCompare(b[1])), [rows]);
  const custodies = useMemo(() => Array.from(new Set(rows.map((r) => r.custody_type))), [rows]);

  const shown = rows.filter((r) =>
    (custody === "ALL" || r.custody_type === custody) &&
    (location === "ALL" || r.location_id === location) &&
    (!fertOnly || r.category === "FERTILIZER") &&
    (!search || `${r.product_name} ${r.batch_number ?? ""} ${r.product_code ?? ""}`.toLowerCase().includes(search.toLowerCase())));

  const sum = (pred: (r: CustodyRow) => boolean) => shown.filter(pred).reduce((s, r) => s + Number(r.value_at_cost), 0);
  const totals = {
    own: sum((r) => r.stock_position === "ON_HAND" && !r.is_cf && r.custody_type === "OWN"),
    cf: sum((r) => r.stock_position === "ON_HAND" && r.is_cf),
    transit: sum((r) => r.stock_position === "IN_TRANSIT"),
    all: sum(() => true),
  };

  function exportCsv() {
    downloadCsv(`stock-custody-${istToday()}.csv`,
      ["Position", "Owner", "Location", "Location type", "Custody", "Custodian", "Product", "Grade", "Subsidised", "Batch", "Expiry",
       "Qty", "UOM", "Reserved", "Requested", "Available for sale", "Value at cost", "Transfer"],
      shown.map((r) => [r.stock_position, r.owner_name, r.location_name, r.location_type, r.custody_type, r.custodian_name,
                        r.product_name, r.grade, r.is_subsidised ? "Yes" : "No", r.batch_number, r.expiry_date, r.qty, r.unit_of_measure,
                        r.reserved_qty, r.requested_qty, r.available_for_sale, r.value_at_cost, r.transfer_no]));
  }

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">At own godowns</p><p className="text-xl font-bold mt-1">{formatCurrency(totals.own)}</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Held by C&amp;F agents</p><p className="text-xl font-bold mt-1">{formatCurrency(totals.cf)}</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">In transit</p><p className="text-xl font-bold mt-1">{formatCurrency(totals.transit)}</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Total owned (at cost)</p><p className="text-xl font-bold mt-1 text-leaf-700">{formatCurrency(totals.all)}</p></div>
      </div>

      <div className="flex flex-wrap gap-3 items-center">
        <input className="form-input w-64" placeholder="Search product / batch…" value={search} onChange={(e) => setSearch(e.target.value)} />
        <select className="form-input" value={location} onChange={(e) => setLocation(e.target.value)}>
          <option value="ALL">All locations</option>
          {locations.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
        </select>
        <select className="form-input" value={custody} onChange={(e) => setCustody(e.target.value)}>
          <option value="ALL">Any custody</option>
          {custodies.map((c) => <option key={c} value={c}>{CUSTODY_LABEL[c] ?? c}</option>)}
        </select>
        <label className="text-sm flex items-center gap-2"><input type="checkbox" checked={fertOnly} onChange={(e) => setFertOnly(e.target.checked)} />Fertilizer only</label>
        <button onClick={exportCsv} className="btn border border-surface-border flex items-center gap-1 text-sm ml-auto"><Download className="w-4 h-4" />CSV</button>
      </div>

      <div className="card overflow-x-auto">
        {shown.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">No stock.</p> : (
          <table className="data-table">
            <thead><tr>
              <th>Location</th><th>Custody</th><th>Product</th><th>Batch</th><th>Expiry</th>
              <th className="text-right">Qty</th><th className="text-right">Reserved</th><th className="text-right">Available</th>
              <th className="text-right">Value at cost</th>
            </tr></thead>
            <tbody>
              {shown.map((r, i) => (
                <tr key={`${r.stock_position}-${r.location_id}-${r.product_id}-${r.batch_id}-${r.transfer_no}-${i}`}
                    className={cn(r.stock_position === "IN_TRANSIT" && "bg-surface-subtle")}>
                  <td>{r.location_name}<div className="text-xs text-ink-faint">{r.location_type}{r.stock_position === "IN_TRANSIT" ? ` · ${r.transfer_no}` : ""}</div></td>
                  <td><span className={cn("badge text-xs", r.is_cf ? "badge-info" : r.stock_position === "IN_TRANSIT" ? "badge-warning" : "badge")}>
                    {CUSTODY_LABEL[r.custody_type] ?? r.custody_type}</span>
                    <div className="text-xs text-ink-faint">{r.custodian_name ?? ""}</div></td>
                  <td>{r.product_name}{r.grade && <span className="text-xs text-ink-faint"> · {r.grade}</span>}
                    {r.is_subsidised && <span className="badge badge-success text-[10px] ml-1">subsidised</span>}</td>
                  <td className="font-mono text-xs">{r.batch_number ?? "—"}
                    {r.batch_status && !["OPEN", "CLOSED"].includes(r.batch_status) && <div className="text-danger-600">{r.batch_status}</div>}</td>
                  <td className="text-xs">{r.expiry_date ? formatDate(r.expiry_date) : "—"}</td>
                  <td className="text-right">{q(r.qty)} <span className="text-xs text-ink-faint">{r.unit_of_measure}</span></td>
                  <td className="text-right">{Number(r.reserved_qty) ? q(r.reserved_qty) : "—"}
                    {Number(r.requested_qty) > 0 && <div className="text-xs text-ink-faint">+{q(r.requested_qty)} requested</div>}</td>
                  <td className={cn("text-right font-medium", !r.saleable && "text-ink-faint")}>{q(r.available_for_sale)}</td>
                  <td className="text-right">{formatCurrency(r.value_at_cost)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
