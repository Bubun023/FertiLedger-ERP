import type { Metadata } from "next";
import { getFertLedger, type FertLedgerRow } from "@/actions/agri";
import FertLedgerClient from "./FertLedgerClient";

export const metadata: Metadata = { title: "Statutory Fertilizer Ledger — FertiLedger ERP" };
export const dynamic = "force-dynamic";

const iso = (d: Date) => d.toISOString().slice(0, 10);
const valid = (s?: string) => (s && /^\d{4}-\d{2}-\d{2}$/.test(s) ? s : undefined);

export default async function FertLedgerPage({ searchParams }: { searchParams: { from?: string; to?: string; all?: string } }) {
  const now = new Date();
  const from = valid(searchParams.from) ?? iso(new Date(now.getFullYear(), now.getMonth(), 1));
  const to = valid(searchParams.to) ?? iso(now);
  const all = searchParams.all === "1";

  let rows: FertLedgerRow[] = [];
  let error: string | null = null;
  try {
    rows = await getFertLedger(from, to, all);
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load the ledger.";
  }

  return (
    <div className="max-w-[1600px] mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Statutory Fertilizer Ledger</h1>
          <p className="page-subtitle">
            Opening, receipts (own godown and C&amp;F), transfers, sales by buyer type, returns, losses and closing stock,
            by product, grade, pack, location and batch. Built from posted stock movements.
          </p>
        </div>
      </div>

      <form className="card p-4 mb-4 flex flex-wrap items-end gap-3" method="get">
        <label className="text-xs text-ink-muted">From
          <input name="from" type="date" defaultValue={from} className="form-input text-sm block" /></label>
        <label className="text-xs text-ink-muted">To
          <input name="to" type="date" defaultValue={to} className="form-input text-sm block" /></label>
        <label className="text-sm flex items-center gap-2 pb-2">
          <input type="checkbox" name="all" value="1" defaultChecked={all} /> Include seeds, pesticides and other products
        </label>
        <button type="submit" className="btn-primary">Show</button>
      </form>

      {error ? (
        <div className="card p-4 text-sm text-danger-600">Could not load the ledger: {error}</div>
      ) : (
        <FertLedgerClient rows={rows} from={from} to={to} />
      )}
    </div>
  );
}
