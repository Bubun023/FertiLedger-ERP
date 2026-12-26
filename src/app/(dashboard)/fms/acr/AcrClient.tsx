"use client";

import { useState, useTransition } from "react";
import { usePathname, useRouter } from "next/navigation";
import { toast } from "sonner";
import { CalendarRange, Download, Gauge, Plus, Scale } from "lucide-react";
import type { AcrLimit, AcrUsageRow, AgriSeason, SeasonType } from "@/actions/acr";
import { saveAcrLimit, saveAgriSeason } from "@/actions/acr";
import type { FormLookups } from "@/actions/lookups";
import LookupSelect, { partyOptions, productOptions } from "@/components/forms/LookupSelect";
import { cn, formatDate } from "@/lib/utils";

const SEASON_TYPES: SeasonType[] = ["KHARIF", "RABI", "ZAID", "OTHER"];
const STATUS_STYLE: Record<AcrUsageRow["status"], string> = {
  OVER: "badge-danger", NEAR: "badge-warning", NO_LAND: "badge-warning", WITHIN: "badge-success",
};
const STATUS_LABEL: Record<AcrUsageRow["status"], string> = { OVER: "Over limit", NEAR: "80%+ used", NO_LAND: "No land recorded", WITHIN: "Within" };
const fmt = (n: number | null | undefined) => (n == null ? "—" : n.toLocaleString("en-IN", { maximumFractionDigits: 3 }));

function csv(rows: AcrUsageRow[], season: string) {
  const head = ["Farmer code", "Farmer", "Village", "Acres", "Linked retailer", "Product", "Unit", "Sales", "Qty", "Limit", "Basis", "Remaining", "Used %", "Status", "Enforcement", "Exceptions"];
  const esc = (v: unknown) => { const s = v == null ? "" : String(v); return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
  const body = rows.map((r) => [r.farmer_code, r.farmer_name, r.village, r.acres, r.linked_retailer, r.product_name, r.unit_of_measure, r.sales,
    r.qty, r.limit_qty, r.basis, r.remaining, r.used_pct, r.status, r.enforcement, r.overrides].map(esc).join(","));
  const blob = new Blob([[head.join(","), ...body].join("\n")], { type: "text/csv" });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = `acr-usage-${season.replace(/\W+/g, "-").toLowerCase()}.csv`;
  a.click();
  URL.revokeObjectURL(a.href);
}

export default function AcrClient({ seasons, limits, usage, lookups, seasonId, retailerId }: {
  seasons: AgriSeason[]; limits: AcrLimit[]; usage: AcrUsageRow[]; lookups: FormLookups; seasonId: string; retailerId: string;
}) {
  const router = useRouter();
  const pathname = usePathname();
  const [tab, setTab] = useState<"usage" | "limits" | "seasons">(seasons.length === 0 ? "seasons" : "usage");
  const [onlyFlagged, setOnlyFlagged] = useState(false);
  const [isPending, startTransition] = useTransition();
  const season = seasons.find((s) => s.id === seasonId);
  const customers = lookups.parties.filter((p) => p.isCustomer);

  const go = (season: string, retailer: string) => {
    const q = new URLSearchParams();
    if (season) q.set("season", season);
    if (retailer) q.set("retailer", retailer);
    router.push(`${pathname}?${q.toString()}`);
  };
  const shown = onlyFlagged ? usage.filter((r) => r.status !== "WITHIN") : usage;
  const over = usage.filter((r) => r.status === "OVER").length;

  /* ── season form ── */
  const blankSeason = { id: "", name: "", season_type: "KHARIF" as SeasonType, start_date: "", end_date: "", is_active: true };
  const [sf, setSf] = useState(blankSeason);
  function submitSeason(e: React.FormEvent) {
    e.preventDefault();
    startTransition(async () => {
      const r = await saveAgriSeason(sf);
      if (r.success) { toast.success(`Season ${sf.name} saved`); setSf(blankSeason); router.refresh(); }
      else toast.error(r.error);
    });
  }

  /* ── limit form ── */
  const blankLimit = { product_id: "", season_type: "KHARIF" as SeasonType, per_farmer: "", per_acre: "", enforcement: "WARN" as "WARN" | "BLOCK", is_active: true, note: "" };
  const [lf, setLf] = useState(blankLimit);
  function editLimit(l: AcrLimit) {
    setLf({ product_id: l.product_id, season_type: l.season_type, per_farmer: l.max_qty_per_farmer?.toString() ?? "",
            per_acre: l.max_qty_per_acre?.toString() ?? "", enforcement: l.enforcement, is_active: l.is_active, note: l.note ?? "" });
    window.scrollTo({ top: 0, behavior: "smooth" });
  }
  function submitLimit(e: React.FormEvent) {
    e.preventDefault();
    if (lf.enforcement === "BLOCK" && !confirm("BLOCK refuses farmer sales over this limit unless a Super Admin or Branch Admin approves an exception. Continue?")) return;
    startTransition(async () => {
      const r = await saveAcrLimit({
        product_id: lf.product_id, season_type: lf.season_type,
        max_qty_per_farmer: lf.per_farmer ? Number(lf.per_farmer) : null, max_qty_per_acre: lf.per_acre ? Number(lf.per_acre) : null,
        enforcement: lf.enforcement, is_active: lf.is_active, note: lf.note,
      });
      if (r.success) { toast.success("Limit saved"); setLf(blankLimit); router.refresh(); }
      else toast.error(r.error);
    });
  }

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">ACR Limits</h1>
          <p className="page-subtitle">How much of each product one farmer may buy in a season, checked whenever a farmer sale is posted.</p>
        </div>
      </div>

      <div className="flex gap-1 border-b border-surface-border">
        {([["usage", "Usage", Gauge], ["limits", `Limits (${limits.length})`, Scale], ["seasons", `Seasons (${seasons.length})`, CalendarRange]] as const).map(([t, label, Icon]) => (
          <button key={t} onClick={() => setTab(t)}
            className={cn("flex items-center gap-1.5 px-4 py-2 text-sm font-medium border-b-2 -mb-px transition-colors",
              tab === t ? "border-leaf-700 text-leaf-700" : "border-transparent text-ink-muted hover:text-ink")}>
            <Icon className="h-4 w-4" /> {label}
          </button>
        ))}
      </div>

      {tab === "usage" && (
        <>
          <div className="flex flex-wrap items-end gap-3">
            <div>
              <label className="form-label" htmlFor="acr-season">Season</label>
              <select id="acr-season" value={seasonId} onChange={(e) => go(e.target.value, retailerId)} className="input w-full sm:min-w-[220px]">
                {seasons.length === 0 && <option value="">No seasons yet</option>}
                {seasons.map((s) => <option key={s.id} value={s.id}>{s.name} ({formatDate(s.start_date)} – {formatDate(s.end_date)})</option>)}
              </select>
            </div>
            <div className="w-full sm:w-auto sm:min-w-[260px]">
              <label className="form-label">Farmers linked to retailer</label>
              <LookupSelect value={retailerId} onChange={(v) => go(seasonId, v)} options={partyOptions(customers)} placeholder="All farmers" className="input w-full" />
            </div>
            <label className="flex items-center gap-2 pb-2 text-sm">
              <input type="checkbox" checked={onlyFlagged} onChange={(e) => setOnlyFlagged(e.target.checked)} className="h-4 w-4 accent-leaf-700" />
              Only over / near / no land
            </label>
            <button type="button" disabled={usage.length === 0} onClick={() => csv(shown, season?.name ?? "season")}
              className="btn border border-surface-border text-ink-muted hover:bg-surface-subtle flex items-center gap-2 disabled:opacity-50">
              <Download className="h-4 w-4" /> CSV
            </button>
          </div>
          {over > 0 && <p className="text-sm text-red-700">{over} farmer/product row{over === 1 ? "" : "s"} over the limit this season.</p>}
          <div className="card overflow-x-auto">
            {shown.length === 0 ? (
              <p className="p-10 text-center text-sm text-ink-muted">
                {seasons.length === 0 ? "Add a season first, then set limits." : limits.length === 0 ? "No limits set yet." : "No farmer purchases of limited products in this season."}
              </p>
            ) : (
              <table className="data-table w-full text-sm">
                <thead>
                  <tr><th>Farmer</th><th>Village</th><th>Acres</th><th>Linked retailer</th><th>Product</th><th>Sales</th>
                      <th>Bought</th><th>Limit</th><th>Left</th><th>Status</th><th>Exceptions</th></tr>
                </thead>
                <tbody>
                  {shown.map((r) => (
                    <tr key={`${r.farmer_id}-${r.product_id}`}>
                      <td className="font-medium">{r.farmer_name}{r.farmer_code && <span className="ml-1 text-xs text-ink-faint">{r.farmer_code}</span>}</td>
                      <td className="text-xs text-ink-muted">{r.village ?? "—"}</td>
                      <td className="text-right">{fmt(r.acres)}</td>
                      <td className="max-w-[200px] truncate text-xs">{r.linked_retailer ?? "—"}</td>
                      <td>{r.product_name}</td>
                      <td className="text-right">{r.sales}</td>
                      <td className="text-right font-medium">{fmt(r.qty)} {r.unit_of_measure}</td>
                      <td className="text-right text-xs">{fmt(r.limit_qty)}{r.basis === "PER_ACRE" ? " (per acre)" : ""}</td>
                      <td className="text-right">{fmt(r.remaining)}</td>
                      <td>
                        <span className={cn("badge text-xs", STATUS_STYLE[r.status])}>{STATUS_LABEL[r.status]}</span>
                        <span className="ml-1 text-[10px] text-ink-faint">{r.enforcement === "BLOCK" ? "blocks" : "warns"}</span>
                      </td>
                      <td className="text-right">{r.overrides || ""}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}

      {tab === "limits" && (
        <>
          <form onSubmit={submitLimit} className="card p-4 grid grid-cols-1 gap-3 md:grid-cols-6 items-end">
            <div className="md:col-span-2">
              <label className="form-label">Product</label>
              <LookupSelect value={lf.product_id} onChange={(v) => setLf({ ...lf, product_id: v })} options={productOptions(lookups.products)} className="input w-full" />
            </div>
            <div>
              <label className="form-label" htmlFor="lf-type">Season type</label>
              <select id="lf-type" value={lf.season_type} onChange={(e) => setLf({ ...lf, season_type: e.target.value as SeasonType })} className="input w-full">
                {SEASON_TYPES.map((t) => <option key={t}>{t}</option>)}
              </select>
            </div>
            <div>
              <label className="form-label" htmlFor="lf-farmer">Max per farmer</label>
              <input id="lf-farmer" type="number" min={0} step="any" value={lf.per_farmer} onChange={(e) => setLf({ ...lf, per_farmer: e.target.value })} className="input w-full" placeholder="e.g. 10" />
            </div>
            <div>
              <label className="form-label" htmlFor="lf-acre">Max per acre</label>
              <input id="lf-acre" type="number" min={0} step="any" value={lf.per_acre} onChange={(e) => setLf({ ...lf, per_acre: e.target.value })} className="input w-full" placeholder="optional" />
            </div>
            <div>
              <label className="form-label" htmlFor="lf-enf">When over</label>
              <select id="lf-enf" value={lf.enforcement} onChange={(e) => setLf({ ...lf, enforcement: e.target.value as "WARN" | "BLOCK" })} className="input w-full">
                <option value="WARN">Warn (report only)</option>
                <option value="BLOCK">Block posting</option>
              </select>
            </div>
            <div className="md:col-span-4">
              <label className="form-label" htmlFor="lf-note">Note (e.g. order / circular reference)</label>
              <input id="lf-note" value={lf.note} maxLength={300} onChange={(e) => setLf({ ...lf, note: e.target.value })} className="input w-full" />
            </div>
            <label className="flex items-center gap-2 pb-2 text-sm">
              <input type="checkbox" checked={lf.is_active} onChange={(e) => setLf({ ...lf, is_active: e.target.checked })} className="h-4 w-4 accent-leaf-700" /> Active
            </label>
            <button type="submit" disabled={isPending} className="btn btn-primary flex items-center justify-center gap-2 disabled:opacity-50">
              <Plus className="h-4 w-4" /> Save limit
            </button>
            <p className="md:col-span-6 text-xs text-ink-muted">
              One limit per product and season type; saving again replaces it. With both maximums set, the smaller applies
              (per acre uses the farmer&apos;s cultivated area). Quantities are in the product&apos;s own unit.
            </p>
          </form>
          <div className="card overflow-x-auto">
            {limits.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">No limits set yet.</p> : (
              <table className="data-table w-full text-sm">
                <thead><tr><th>Product</th><th>Season type</th><th>Per farmer</th><th>Per acre</th><th>When over</th><th>Active</th><th>Note</th><th></th></tr></thead>
                <tbody>
                  {limits.map((l) => (
                    <tr key={l.id} className={l.is_active ? "" : "opacity-60"}>
                      <td className="font-medium">{l.products?.name}</td>
                      <td>{l.season_type}</td>
                      <td className="text-right">{fmt(l.max_qty_per_farmer)} {l.max_qty_per_farmer != null ? l.products?.unit_of_measure : ""}</td>
                      <td className="text-right">{fmt(l.max_qty_per_acre)}</td>
                      <td><span className={cn("badge text-xs", l.enforcement === "BLOCK" ? "badge-danger" : "badge-info")}>{l.enforcement === "BLOCK" ? "Block" : "Warn"}</span></td>
                      <td>{l.is_active ? "Yes" : "No"}</td>
                      <td className="max-w-[240px] truncate text-xs text-ink-muted">{l.note ?? ""}</td>
                      <td><button type="button" onClick={() => editLimit(l)} className="text-xs text-leaf-700 hover:underline">Edit</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}

      {tab === "seasons" && (
        <>
          <form onSubmit={submitSeason} className="card p-4 grid grid-cols-1 gap-3 md:grid-cols-6 items-end">
            <div className="md:col-span-2">
              <label className="form-label" htmlFor="sf-name">Season name</label>
              <input id="sf-name" required value={sf.name} onChange={(e) => setSf({ ...sf, name: e.target.value })} className="input w-full" placeholder="Kharif 2027" />
            </div>
            <div>
              <label className="form-label" htmlFor="sf-type">Type</label>
              <select id="sf-type" value={sf.season_type} onChange={(e) => setSf({ ...sf, season_type: e.target.value as SeasonType })} className="input w-full">
                {SEASON_TYPES.map((t) => <option key={t}>{t}</option>)}
              </select>
            </div>
            <div>
              <label className="form-label" htmlFor="sf-start">Starts</label>
              <input id="sf-start" type="date" required value={sf.start_date} onChange={(e) => setSf({ ...sf, start_date: e.target.value })} className="input w-full" />
            </div>
            <div>
              <label className="form-label" htmlFor="sf-end">Ends</label>
              <input id="sf-end" type="date" required value={sf.end_date} onChange={(e) => setSf({ ...sf, end_date: e.target.value })} className="input w-full" />
            </div>
            <button type="submit" disabled={isPending} className="btn btn-primary flex items-center justify-center gap-2 disabled:opacity-50">
              <Plus className="h-4 w-4" /> {sf.id ? "Update" : "Add season"}
            </button>
            {sf.id && (
              <label className="md:col-span-6 flex items-center gap-2 text-sm">
                <input type="checkbox" checked={sf.is_active} onChange={(e) => setSf({ ...sf, is_active: e.target.checked })} className="h-4 w-4 accent-leaf-700" />
                Active (an inactive season is ignored by the check)
              </label>
            )}
          </form>
          <div className="card overflow-x-auto">
            {seasons.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">No seasons yet. Add Kharif and Rabi with their dates.</p> : (
              <table className="data-table w-full text-sm">
                <thead><tr><th>Season</th><th>Type</th><th>From</th><th>To</th><th>Active</th><th></th></tr></thead>
                <tbody>
                  {seasons.map((s) => (
                    <tr key={s.id} className={s.is_active ? "" : "opacity-60"}>
                      <td className="font-medium">{s.name}</td><td>{s.season_type}</td>
                      <td>{formatDate(s.start_date)}</td><td>{formatDate(s.end_date)}</td><td>{s.is_active ? "Yes" : "No"}</td>
                      <td><button type="button" onClick={() => setSf({ ...s })} className="text-xs text-leaf-700 hover:underline">Edit</button></td>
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
