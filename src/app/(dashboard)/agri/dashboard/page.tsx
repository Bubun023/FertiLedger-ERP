import type { Metadata } from "next";
import Link from "next/link";
import {
  getAgriDashboard, getFarmerSalesBreakdown, getSalesByBuyerCategory,
  type AgriDashboard, type BreakdownRow, type BuyerCategoryRow,
} from "@/actions/agri-insights";
import { BREAKDOWN_DIMENSIONS, defaultPeriod, isIsoDate, type BreakdownDimension } from "@/lib/agri-insights";

export const metadata: Metadata = { title: "Agri Dashboard — FertiLedger ERP" };
export const dynamic = "force-dynamic";

const qty = (n: number) => Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 });
const inr = (n: number) => "₹" + Number(n).toLocaleString("en-IN", { maximumFractionDigits: 0 });

const DIM_LABEL: Record<BreakdownDimension, string> = {
  DISTRICT: "District", BLOCK: "Block", VILLAGE: "Village", PRODUCT: "Product", CROP: "Crop", SEASON: "Season",
};
const CATEGORY_LABEL: Record<string, string> = {
  DISTRIBUTOR: "Other distributor", WHOLESALER: "Wholesaler / dealer", RETAILER: "Retailer", UNCLASSIFIED: "Not classified",
};

function Stat({ label, value, sub, href, tone }: { label: string; value: string; sub?: string; href?: string; tone?: "warn" | "bad" }) {
  const body = (
    <div className={`stat-card h-full ${href ? "hover:border-navy-300 transition-colors" : ""}`}>
      <p className="stat-label">{label}</p>
      <p className={`stat-value ${tone === "bad" ? "text-danger-600" : tone === "warn" ? "text-warning-600" : ""}`}>{value}</p>
      {sub && <p className="stat-sub">{sub}</p>}
    </div>
  );
  return href ? <Link href={href} className="block">{body}</Link> : body;
}

export default async function AgriDashboardPage({ searchParams }: { searchParams: { from?: string; to?: string; dim?: string } }) {
  const d = defaultPeriod();
  const from = isIsoDate(searchParams.from) ? searchParams.from : d.from;
  const to = isIsoDate(searchParams.to) && searchParams.to >= from ? searchParams.to : d.to;
  const dim = (BREAKDOWN_DIMENSIONS as readonly string[]).includes(searchParams.dim ?? "") ? (searchParams.dim as BreakdownDimension) : "DISTRICT";

  let dash: AgriDashboard | null = null;
  let breakdown: BreakdownRow[] = [];
  let buyers: BuyerCategoryRow[] = [];
  let error: string | null = null;
  try {
    [dash, breakdown, buyers] = await Promise.all([
      getAgriDashboard(from, to), getFarmerSalesBreakdown(dim, from, to), getSalesByBuyerCategory(from, to),
    ]);
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load the dashboard.";
  }
  const q = `from=${from}&to=${to}`;
  const maxQty = Math.max(1, ...breakdown.map((r) => Number(r.qty)));
  const sortedBreakdown = [...breakdown].sort((a, b) => Number(b.qty) - Number(a.qty));

  return (
    <div className="max-w-[1400px] mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Agri Dashboard</h1>
          <p className="page-subtitle">Stock by custody, farmer and dealer sales, subsidy, open compliance items and anomalies</p>
        </div>
      </div>

      <form className="card p-4 mb-4 flex flex-wrap items-end gap-3" method="get">
        <label className="text-xs text-ink-muted">From
          <input name="from" type="date" defaultValue={from} className="form-input text-sm block" /></label>
        <label className="text-xs text-ink-muted">To
          <input name="to" type="date" defaultValue={to} className="form-input text-sm block" /></label>
        <input type="hidden" name="dim" value={dim} />
        <button type="submit" className="btn-primary">Show</button>
        <p className="text-xs text-ink-muted pb-2">Stock and open items are as of today; sales and anomalies are for the period.</p>
      </form>

      {error || !dash ? (
        <div className="card p-4 text-sm text-danger-600">Could not load the dashboard: {error}</div>
      ) : (
        <div className="space-y-6">
          <section>
            <h2 className="text-sm font-semibold text-ink mb-2">Stock today</h2>
            <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
              <Stat label="Own godowns" value={qty(dash.stock.own_qty)} sub="units on hand" href="/cf-management/custody" />
              <Stat label="At C&F depots" value={qty(dash.stock.cf_qty)} sub="held by C&F agents" href="/cf-management/custody" />
              <Stat label="In transit" value={qty(dash.stock.in_transit_qty)} sub="dispatched, not received" href="/logistics/transfers" />
              <Stat label="Stock value at cost" value={inr(dash.stock.value)} />
              <Stat label="Subsidised fertilizer" value={qty(dash.stock.subsidised_qty)} sub="units on hand" />
              <Stat label="Not saleable" value={qty(dash.stock.unsaleable_qty)} sub="damaged, expired, quarantine"
                tone={dash.stock.unsaleable_qty > 0 ? "warn" : undefined} />
              <Stat label="Reserved for withdrawals" value={qty(dash.stock.reserved_qty)} sub={`${qty(dash.stock.requested_qty)} more requested`} />
            </div>
          </section>

          <section>
            <h2 className="text-sm font-semibold text-ink mb-2">Sales in the period</h2>
            <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
              <Stat label="Farmer sales" value={String(dash.farmer_sales.sales)} sub={`${dash.farmer_sales.farmers} farmers, ${qty(dash.farmer_sales.qty)} units`} href="/fms/ledger" />
              <Stat label="Farmer sales value" value={inr(dash.farmer_sales.amount)} sub={`subsidy ${inr(dash.farmer_sales.subsidy)}`} />
              <Stat label="Tax invoices" value={String(dash.invoice_sales.invoices)} sub={`taxable ${inr(dash.invoice_sales.taxable)}`} href="/sales/invoices" />
              <Stat label="Sold under admin override" value={String(dash.invoice_sales.overrides)} sub="eligibility HOLD / BLOCK released"
                tone={dash.invoice_sales.overrides > 0 ? "warn" : undefined} />
              <Stat label="Subsidy not yet claimed" value={inr(dash.subsidy.unclaimed)} href="/fms/subsidy" />
              <Stat label="Subsidy claimed, not received" value={inr(dash.subsidy.claimed_pending)} href="/fms/subsidy" />
            </div>
          </section>

          <section>
            <h2 className="text-sm font-semibold text-ink mb-2">Needs attention</h2>
            <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
              <Stat label="Open reconciliation exceptions" value={String(dash.open_items.recon_exceptions)} href="/agri/reconciliation"
                tone={dash.open_items.recon_exceptions > 0 ? "bad" : undefined} />
              <Stat label="C&F receipts not acknowledged" value={String(dash.open_items.cf_receipts_pending)} href="/cf-management/receipts"
                tone={dash.open_items.cf_receipts_pending > 0 ? "warn" : undefined} />
              <Stat label="Open C&F claims" value={String(dash.open_items.cf_claims_open)} href="/cf-management/claims" />
              <Stat label="Dispatches not delivered" value={String(dash.open_items.undelivered)} href="/cf-management/dispatch"
                tone={dash.open_items.undelivered > 0 ? "warn" : undefined} />
              <Stat label="Return requests open" value={String(dash.open_items.returns_open)} href="/sales/returns" />
              <Stat label="Licences expiring in 30 days" value={String(dash.open_items.licences_expiring)} href="/master-data/licences"
                tone={dash.open_items.licences_expiring > 0 ? "warn" : undefined} />
              <Stat label="Licences expired" value={String(dash.open_items.licences_expired)} href="/master-data/licences"
                tone={dash.open_items.licences_expired > 0 ? "bad" : undefined} />
            </div>
          </section>

          <section>
            <div className="flex items-baseline justify-between mb-2">
              <h2 className="text-sm font-semibold text-ink">Anomalies in the period</h2>
              <Link href={`/agri/anomalies?${q}`} className="text-sm text-navy-700 hover:underline">Open the anomaly reports</Link>
            </div>
            <div className="grid grid-cols-2 lg:grid-cols-6 gap-4">
              <Stat label="Above qty per acre" value={String(dash.anomalies.qty_per_acre)} href={`/agri/anomalies?tab=acre&${q}`}
                tone={dash.anomalies.qty_per_acre > 0 ? "bad" : undefined} sub={`limit ${dash.settings.qty_per_acre}/acre`} />
              <Stat label="No land recorded" value={String(dash.anomalies.no_land)} href={`/agri/anomalies?tab=acre&${q}`}
                tone={dash.anomalies.no_land > 0 ? "warn" : undefined} />
              <Stat label="Above MRP" value={String(dash.anomalies.above_mrp)} href={`/agri/anomalies?tab=mrp&${q}`}
                tone={dash.anomalies.above_mrp > 0 ? "bad" : undefined} />
              <Stat label="High quantity" value={String(dash.anomalies.high_quantity)} href={`/agri/anomalies?tab=high&${q}`}
                tone={dash.anomalies.high_quantity > 0 ? "warn" : undefined} sub={`over ${dash.settings.high_qty} units`} />
              <Stat label="Frequent buyers" value={String(dash.anomalies.frequent)} href={`/agri/anomalies?tab=frequent&${q}`}
                tone={dash.anomalies.frequent > 0 ? "warn" : undefined}
                sub={`${dash.settings.frequent_count}+ in ${dash.settings.frequent_days} days`} />
              <Stat label="Possible duplicate farmers" value={String(dash.anomalies.duplicates)} href={`/agri/anomalies?tab=duplicates&${q}`}
                tone={dash.anomalies.duplicates > 0 ? "warn" : undefined} sub="groups, all time" />
            </div>
          </section>

          <div className="grid lg:grid-cols-2 gap-6">
            <section className="card overflow-hidden">
              <div className="p-4 flex flex-wrap items-center justify-between gap-2 border-b border-surface-border">
                <h2 className="text-sm font-semibold text-ink">Farmer sales by {DIM_LABEL[dim].toLowerCase()}</h2>
                <div className="flex flex-wrap gap-1">
                  {BREAKDOWN_DIMENSIONS.map((x) => (
                    <Link key={x} href={`/agri/dashboard?${q}&dim=${x}`}
                      className={`px-2 py-1 rounded text-xs ${x === dim ? "bg-navy-800 text-white" : "bg-surface-subtle text-ink-muted hover:text-ink"}`}>
                      {DIM_LABEL[x]}
                    </Link>
                  ))}
                </div>
              </div>
              <div className="overflow-x-auto max-h-[420px]">
                <table className="data-table">
                  <thead><tr><th>{DIM_LABEL[dim]}</th><th className="text-right">Sales</th><th className="text-right">Farmers</th>
                    <th className="text-right">Qty</th><th className="text-right">Value</th><th className="text-right">Subsidy</th></tr></thead>
                  <tbody>
                    {sortedBreakdown.length === 0 && <tr><td colSpan={6} className="text-center text-ink-muted py-6">No farmer sales in this period</td></tr>}
                    {sortedBreakdown.map((r) => (
                      <tr key={r.dimension_value}>
                        <td>
                          <div>{r.dimension_value}</div>
                          <div className="h-1 mt-1 rounded bg-leaf-500/70" style={{ width: `${(Number(r.qty) / maxQty) * 100}%` }} aria-hidden />
                        </td>
                        <td className="text-right">{r.sales}</td>
                        <td className="text-right">{r.farmers}</td>
                        <td className="text-right">{qty(r.qty)}</td>
                        <td className="text-right">{inr(r.amount)}</td>
                        <td className="text-right">{inr(r.subsidy)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>

            <section className="card overflow-hidden">
              <div className="p-4 border-b border-surface-border">
                <h2 className="text-sm font-semibold text-ink">Tax-invoice sales by buyer type</h2>
                <p className="text-xs text-ink-muted mt-0.5">Fertilizer authorization of the buyer, GST registration, and whether an admin override released the sale</p>
              </div>
              <div className="overflow-x-auto">
                <table className="data-table">
                  <thead><tr><th>Buyer type</th><th>GST</th><th>Override</th><th className="text-right">Invoices</th>
                    <th className="text-right">Buyers</th><th className="text-right">Taxable</th><th className="text-right">Total</th></tr></thead>
                  <tbody>
                    {buyers.length === 0 && <tr><td colSpan={7} className="text-center text-ink-muted py-6">No posted invoices in this period</td></tr>}
                    {buyers.map((r, i) => (
                      <tr key={i}>
                        <td>{CATEGORY_LABEL[r.buyer_category] ?? r.buyer_category.replace(/_/g, " ").toLowerCase()}</td>
                        <td>{r.gst_registered ? <span className="badge badge-green">Registered</span> : <span className="badge badge-gray">Unregistered</span>}</td>
                        <td>{r.under_override ? <span className="badge badge-warning">Override</span> : "–"}</td>
                        <td className="text-right">{r.invoices}</td>
                        <td className="text-right">{r.buyers}</td>
                        <td className="text-right">{inr(r.taxable)}</td>
                        <td className="text-right">{inr(r.total)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          </div>
        </div>
      )}
    </div>
  );
}
