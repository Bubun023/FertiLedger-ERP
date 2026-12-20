import type { Metadata } from "next";
import { getUserContext } from "@/actions/context";
import {
  getQtyPerAcre, getAboveMrp, getHighQuantity, getFrequentBuyers, getDuplicateFarmers, getAnomalySettings,
} from "@/actions/agri-insights";
import { defaultPeriod, isIsoDate } from "@/lib/agri-insights";
import AnomaliesClient, { type AnomalyTab } from "./AnomaliesClient";

export const metadata: Metadata = { title: "Anomaly Reports — FertiLedger ERP" };
export const dynamic = "force-dynamic";

const TABS: AnomalyTab[] = ["acre", "mrp", "high", "frequent", "duplicates"];

export default async function AnomaliesPage({ searchParams }: { searchParams: { from?: string; to?: string; tab?: string } }) {
  const d = defaultPeriod();
  const from = isIsoDate(searchParams.from) ? searchParams.from : d.from;
  const to = isIsoDate(searchParams.to) && searchParams.to >= from ? searchParams.to : d.to;
  const tab = (TABS as string[]).includes(searchParams.tab ?? "") ? (searchParams.tab as AnomalyTab) : "acre";

  const ctx = await getUserContext();
  const canSetThresholds = ctx.roleName === "SUPER_ADMIN" || ctx.roleName === "BRANCH_ADMIN";

  let error: string | null = null;
  let data: Awaited<ReturnType<typeof load>> | null = null;
  async function load() {
    const [acre, mrp, high, frequent, duplicates, settings] = await Promise.all([
      getQtyPerAcre(from, to), getAboveMrp(from, to), getHighQuantity(from, to), getFrequentBuyers(from, to),
      getDuplicateFarmers(), getAnomalySettings(),
    ]);
    return { acre, mrp, high, frequent, duplicates, settings };
  }
  try { data = await load(); } catch (e) { error = e instanceof Error ? e.message : "Could not load the reports."; }

  return (
    <div className="max-w-[1500px] mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Anomaly Reports</h1>
          <p className="page-subtitle">
            Farmer purchases that look out of line: quantity per acre, prices above MRP, unusually large or frequent
            purchases, and farmers who may be registered twice. These reports only flag; nothing is blocked here.
          </p>
        </div>
      </div>

      <form className="card p-4 mb-4 flex flex-wrap items-end gap-3" method="get">
        <label className="text-xs text-ink-muted">From
          <input name="from" type="date" defaultValue={from} className="form-input text-sm block" /></label>
        <label className="text-xs text-ink-muted">To
          <input name="to" type="date" defaultValue={to} className="form-input text-sm block" /></label>
        <input type="hidden" name="tab" value={tab} />
        <button type="submit" className="btn-primary">Show</button>
      </form>

      {error || !data ? (
        <div className="card p-4 text-sm text-danger-600">Could not load the reports: {error}</div>
      ) : (
        <AnomaliesClient {...data} from={from} to={to} initialTab={tab} canSetThresholds={canSetThresholds} />
      )}
    </div>
  );
}
