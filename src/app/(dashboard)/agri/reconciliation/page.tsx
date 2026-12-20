import type { Metadata } from "next";
import { getReconRuns, getIfmsStatements, type ReconRun, type IfmsStatement } from "@/actions/agri";
import { getFmsImportBatches, type FmsImportBatch } from "@/actions/fms";
import ReconClient from "./ReconClient";

export const metadata: Metadata = { title: "4-Way Agriculture Reconciliation — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function AgriReconPage() {
  let runs: ReconRun[] = [];
  let statements: IfmsStatement[] = [];
  let batches: FmsImportBatch[] = [];
  let error: string | null = null;
  try {
    [runs, statements, batches] = await Promise.all([getReconRuns(), getIfmsStatements(), getFmsImportBatches()]);
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load reconciliations.";
  }

  return (
    <div className="max-w-[1500px] mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">4-Way Agriculture Reconciliation</h1>
          <p className="page-subtitle">
            For each fertilizer product, compares ERP stock with physical counts, the books (stock value), the GST purchase and
            sales registers, and the iFMS stock statement and PoS file. Every difference goes to the exception register below.
            Nothing is corrected automatically.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load reconciliations: {error}</div>
             : <ReconClient initialRuns={runs} statements={statements} batches={batches} />}
    </div>
  );
}
