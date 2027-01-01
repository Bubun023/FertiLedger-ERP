"use client";

import { useState, useTransition } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, Settings2 } from "lucide-react";
import { cn } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import { DUPLICATE_MATCH_LABEL, type AnomalySettings } from "@/lib/agri-insights";
import {
  setAnomalySettings,
  type QtyPerAcreRow, type AboveMrpRow, type HighQuantityRow, type FrequentBuyerRow, type DuplicateFarmerRow,
} from "@/actions/agri-insights";

export type AnomalyTab = "acre" | "mrp" | "high" | "frequent" | "duplicates";

type Props = {
  acre: QtyPerAcreRow[]; mrp: AboveMrpRow[]; high: HighQuantityRow[]; frequent: FrequentBuyerRow[];
  duplicates: DuplicateFarmerRow[]; settings: AnomalySettings;
  from: string; to: string; initialTab: AnomalyTab; canSetThresholds: boolean;
};

const qty = (n: number | null) => (n === null || n === undefined ? "–" : Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 }));
const inr = (n: number) => "₹" + Number(n).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const dt = (s: string) => new Date(s).toLocaleDateString("en-IN", { timeZone: "Asia/Kolkata", day: "2-digit", month: "short", year: "numeric" });

export default function AnomaliesClient(p: Props) {
  const router = useRouter();
  const [tab, setTab] = useState<AnomalyTab>(p.initialTab);
  const [showAllAcre, setShowAllAcre] = useState(false);
  const [search, setSearch] = useState("");
  const [showSettings, setShowSettings] = useState(false);
  const [form, setForm] = useState({
    qtyPerAcre: String(p.settings.qty_per_acre), highQty: String(p.settings.high_qty),
    frequentCount: String(p.settings.frequent_count), frequentDays: String(p.settings.frequent_days),
  });
  const [pending, start] = useTransition();

  const acreFlagged = p.acre.filter((r) => r.flag !== "OK");
  const counts: Record<AnomalyTab, number> = {
    acre: acreFlagged.length, mrp: p.mrp.length, high: p.high.length, frequent: p.frequent.length, duplicates: p.duplicates.length,
  };
  const TABS: [AnomalyTab, string][] = [
    ["acre", "Quantity per acre"], ["mrp", "Above MRP"], ["high", "High quantity"], ["frequent", "Frequent buyers"], ["duplicates", "Duplicate identity"],
  ];

  const q = search.trim().toLowerCase();
  const hit = (...v: (string | null | undefined)[]) => !q || v.some((x) => (x ?? "").toLowerCase().includes(q));

  const acreRows = (showAllAcre ? p.acre : acreFlagged)
    .filter((r) => hit(r.farmer_name, r.farmer_code, r.village, r.product_name))
    .sort((a, b) => Number(b.qty_per_acre ?? Infinity) - Number(a.qty_per_acre ?? Infinity));
  const mrpRows = p.mrp.filter((r) => hit(r.document_no, r.buyer, r.product_name, r.batch_number))
    .sort((a, b) => Number(b.excess_total) - Number(a.excess_total));
  const highRows = p.high.filter((r) => hit(r.farmer_name, r.farmer_code, r.village, r.product_name));
  const freqRows = p.frequent.filter((r) => hit(r.farmer_name, r.farmer_code, r.village, r.phone))
    .sort((a, b) => Number(b.max_in_window) - Number(a.max_in_window));
  const dupRows = p.duplicates.filter((r) => hit(r.match_key, ...r.farmer_names, ...r.farmer_codes));

  function exportCsv() {
    const f = `${tab}-anomalies-${p.from}-to-${p.to}.csv`;
    if (tab === "acre") downloadCsv(f, ["Farmer code", "Farmer", "Village", "District", "Acres", "Product", "UoM", "Sales", "Qty", "Qty per acre", "Limit per acre", "Flag"],
      acreRows.map((r) => [r.farmer_code, r.farmer_name, r.village, r.district, r.acres, r.product_name, r.unit_of_measure, r.sales, r.qty, r.qty_per_acre, r.limit_per_acre, r.flag]));
    if (tab === "mrp") downloadCsv(f, ["Source", "Document", "Date", "Buyer", "Product", "Batch", "Qty", "Price incl. tax", "MRP", "Excess per unit", "Excess total"],
      mrpRows.map((r) => [r.source === "FARMER_SALE" ? "Farmer sale" : "Tax invoice", r.document_no, r.document_date, r.buyer, r.product_name, r.batch_number, r.qty, r.price_incl_tax, r.mrp, r.excess_per_unit, r.excess_total]));
    if (tab === "high") downloadCsv(f, ["Farmer code", "Farmer", "Village", "Acres", "Product", "UoM", "Sales", "Qty", "Largest sale", "Threshold"],
      highRows.map((r) => [r.farmer_code, r.farmer_name, r.village, r.acres, r.product_name, r.unit_of_measure, r.sales, r.qty, r.largest_sale, r.threshold]));
    if (tab === "frequent") downloadCsv(f, ["Farmer code", "Farmer", "Village", "Mobile", "Sales in period", "Most in window", "Window days", "First sale", "Last sale", "Total qty"],
      freqRows.map((r) => [r.farmer_code, r.farmer_name, r.village, r.phone, r.total_sales, r.max_in_window, r.window_days, r.first_sale, r.last_sale, r.total_qty]));
    if (tab === "duplicates") downloadCsv(`duplicate-farmers.csv`, ["Match", "Matched on", "Farmers", "Farmer codes", "Names"],
      dupRows.map((r) => [DUPLICATE_MATCH_LABEL[r.match_type] ?? r.match_type, r.match_key, r.farmers, r.farmer_codes.filter(Boolean).join(" | "), r.farmer_names.join(" | ")]));
  }

  function saveSettings() {
    start(async () => {
      const res = await setAnomalySettings({
        qtyPerAcre: Number(form.qtyPerAcre), highQty: Number(form.highQty),
        frequentCount: Number(form.frequentCount), frequentDays: Number(form.frequentDays),
      });
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Thresholds saved");
      setShowSettings(false);
      router.refresh();
    });
  }

  const empty = (cols: number, text: string) => <tr><td colSpan={cols} className="text-center text-ink-muted py-8">{text}</td></tr>;

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap gap-2">
        {TABS.map(([k, label]) => (
          <button key={k} type="button" onClick={() => setTab(k)}
            className={cn("px-3 py-1.5 rounded-lg text-sm border transition-colors",
              tab === k ? "bg-navy-800 text-white border-navy-800" : "bg-white border-surface-border text-ink-muted hover:text-ink")}>
            {label}
            <span className={cn("ml-2 badge", counts[k] > 0 ? "badge-danger" : "badge-gray")}>{counts[k]}</span>
          </button>
        ))}
      </div>

      <div className="card p-4 flex flex-wrap items-center gap-3">
        <input className="form-input text-sm w-full sm:w-72" type="search" placeholder="Search farmer, village, product, document…"
          value={search} onChange={(e) => setSearch(e.target.value)} />
        {tab === "acre" && (
          <label className="text-sm flex items-center gap-2">
            <input type="checkbox" checked={showAllAcre} onChange={(e) => setShowAllAcre(e.target.checked)} /> Show farmers within the limit too
          </label>
        )}
        <div className="ml-auto flex gap-2">
          <button type="button" className="btn-secondary inline-flex items-center gap-1.5" onClick={() => setShowSettings((s) => !s)}>
            <Settings2 className="w-4 h-4" /> Thresholds
          </button>
          <button type="button" className="btn-secondary inline-flex items-center gap-1.5" onClick={exportCsv}>
            <Download className="w-4 h-4" /> Export CSV
          </button>
        </div>
      </div>

      {showSettings && (
        <div className="card p-4 space-y-3">
          <p className="text-sm text-ink-muted">
            Company-wide limits. A product can carry its own limits in its fertilizer details
            (<code>max_qty_per_acre</code>, <code>high_qty_threshold</code>), which take precedence.
            {!p.canSetThresholds && " Only a Super Admin or Branch Admin can change them."}
          </p>
          <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
            {([
              ["qtyPerAcre", "Max units per acre (per product, per period)"],
              ["highQty", "High quantity: units of one product in the period"],
              ["frequentCount", "Frequent buyer: purchases…"],
              ["frequentDays", "…within this many days"],
            ] as const).map(([k, label]) => (
              <label key={k} className="text-xs text-ink-muted">{label}
                <input type="number" min={k === "frequentCount" ? 2 : 1} step={k === "frequentCount" || k === "frequentDays" ? 1 : "any"}
                  className="form-input text-sm block w-full" value={form[k]} disabled={!p.canSetThresholds}
                  onChange={(e) => setForm({ ...form, [k]: e.target.value })} />
              </label>
            ))}
          </div>
          {p.canSetThresholds && (
            <button type="button" className="btn-primary" disabled={pending} onClick={saveSettings}>{pending ? "Saving…" : "Save thresholds"}</button>
          )}
        </div>
      )}

      <div className="card overflow-x-auto">
        {tab === "acre" && (
          <table className="data-table">
            <thead><tr><th>Farmer</th><th>Village</th><th className="text-right">Acres</th><th>Product</th><th className="text-right">Sales</th>
              <th className="text-right">Qty</th><th className="text-right">Per acre</th><th className="text-right">Limit</th><th>Flag</th></tr></thead>
            <tbody>
              {acreRows.length === 0 && empty(9, "No farmer bought more than the limit per acre in this period")}
              {acreRows.map((r) => (
                <tr key={`${r.farmer_id}-${r.product_id}`}>
                  <td><div className="font-medium">{r.farmer_name}</div><div className="text-xs text-ink-muted">{r.farmer_code}</div></td>
                  <td>{r.village ?? "–"}</td>
                  <td className="text-right">{qty(r.acres)}</td>
                  <td>{r.product_name}</td>
                  <td className="text-right">{r.sales}</td>
                  <td className="text-right">{qty(r.qty)} {r.unit_of_measure}</td>
                  <td className="text-right font-medium">{qty(r.qty_per_acre)}</td>
                  <td className="text-right">{qty(r.limit_per_acre)}</td>
                  <td>{r.flag === "ABOVE_LIMIT" ? <span className="badge badge-danger">Above limit</span>
                    : r.flag === "NO_LAND_RECORDED" ? <span className="badge badge-warning">No land recorded</span>
                    : <span className="badge badge-green">OK</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}

        {tab === "mrp" && (
          <table className="data-table">
            <thead><tr><th>Document</th><th>Date</th><th>Buyer</th><th>Product</th><th className="text-right">Qty</th>
              <th className="text-right">Price incl. tax</th><th className="text-right">MRP</th><th className="text-right">Excess / unit</th><th className="text-right">Excess total</th></tr></thead>
            <tbody>
              {mrpRows.length === 0 && empty(9, "Nothing was sold above MRP in this period")}
              {mrpRows.map((r) => (
                <tr key={`${r.source}-${r.document_id}-${r.product_name}-${r.batch_number}-${r.price_incl_tax}`}>
                  <td>
                    <Link className="text-navy-700 hover:underline" href={r.source === "FARMER_SALE" ? "/fms/ledger" : `/sales/invoices?q=${encodeURIComponent(r.document_no)}`}>{r.document_no}</Link>
                    <div className="text-xs text-ink-muted">{r.source === "FARMER_SALE" ? "Farmer sale" : "Tax invoice"}</div>
                  </td>
                  <td>{dt(r.document_date)}</td>
                  <td>{r.buyer ?? "–"}</td>
                  <td>{r.product_name}{r.batch_number && <div className="text-xs text-ink-muted">Batch {r.batch_number}</div>}</td>
                  <td className="text-right">{qty(r.qty)}</td>
                  <td className="text-right">{inr(r.price_incl_tax)}</td>
                  <td className="text-right">{inr(r.mrp)}</td>
                  <td className="text-right text-danger-600">{inr(r.excess_per_unit)}</td>
                  <td className="text-right font-medium text-danger-600">{inr(r.excess_total)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}

        {tab === "high" && (
          <table className="data-table">
            <thead><tr><th>Farmer</th><th>Village</th><th className="text-right">Acres</th><th>Product</th><th className="text-right">Sales</th>
              <th className="text-right">Qty</th><th className="text-right">Largest sale</th><th className="text-right">Threshold</th></tr></thead>
            <tbody>
              {highRows.length === 0 && empty(8, "No farmer bought more than the high-quantity threshold in this period")}
              {highRows.map((r) => (
                <tr key={`${r.farmer_id}-${r.product_name}`}>
                  <td><div className="font-medium">{r.farmer_name}</div><div className="text-xs text-ink-muted">{r.farmer_code}</div></td>
                  <td>{r.village ?? "–"}</td>
                  <td className="text-right">{qty(r.acres)}</td>
                  <td>{r.product_name}</td>
                  <td className="text-right">{r.sales}</td>
                  <td className="text-right font-medium">{qty(r.qty)} {r.unit_of_measure}</td>
                  <td className="text-right">{qty(r.largest_sale)}</td>
                  <td className="text-right">{qty(r.threshold)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}

        {tab === "frequent" && (
          <table className="data-table">
            <thead><tr><th>Farmer</th><th>Village</th><th>Mobile</th><th className="text-right">Sales in period</th>
              <th className="text-right">Most in {p.settings.frequent_days} days</th><th>First sale</th><th>Last sale</th><th className="text-right">Total qty</th></tr></thead>
            <tbody>
              {freqRows.length === 0 && empty(8, `No farmer bought ${p.settings.frequent_count} or more times within ${p.settings.frequent_days} days`)}
              {freqRows.map((r) => (
                <tr key={r.farmer_id}>
                  <td><div className="font-medium">{r.farmer_name}</div><div className="text-xs text-ink-muted">{r.farmer_code}</div></td>
                  <td>{r.village ?? "–"}</td>
                  <td>{r.phone ?? "–"}</td>
                  <td className="text-right">{r.total_sales}</td>
                  <td className="text-right font-medium">{r.max_in_window}</td>
                  <td>{dt(r.first_sale)}</td>
                  <td>{dt(r.last_sale)}</td>
                  <td className="text-right">{qty(r.total_qty)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}

        {tab === "duplicates" && (
          <table className="data-table">
            <thead><tr><th>Match</th><th>Matched on</th><th className="text-right">Farmers</th><th>Farmer records</th></tr></thead>
            <tbody>
              {dupRows.length === 0 && empty(4, "No likely duplicate farmers among active farmers")}
              {dupRows.map((r) => (
                <tr key={`${r.match_type}-${r.match_key}`}>
                  <td><span className="badge badge-warning">{DUPLICATE_MATCH_LABEL[r.match_type] ?? r.match_type}</span></td>
                  <td>{r.match_key}</td>
                  <td className="text-right">{r.farmers}</td>
                  <td>
                    {r.farmer_names.map((n, i) => (
                      <span key={i} className="inline-block mr-3">{n}{r.farmer_codes[i] ? <span className="text-xs text-ink-muted"> ({r.farmer_codes[i]})</span> : null}</span>
                    ))}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      {tab === "duplicates" && (
        <p className="text-xs text-ink-muted">
          Covers all active farmers, not just the period. Identical full Aadhaar or PAN numbers are already refused when they are entered.
          Check each group in <Link href="/master-data/farmers" className="text-navy-700 hover:underline">Farmers</Link> and archive the duplicate record.
        </p>
      )}
    </div>
  );
}
