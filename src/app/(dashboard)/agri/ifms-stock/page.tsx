import type { Metadata } from "next";
import { getIfmsStatements, type IfmsStatement } from "@/actions/agri";
import IfmsStockClient from "./IfmsStockClient";

export const metadata: Metadata = { title: "iFMS Stock Statement — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function IfmsStockPage() {
  let statements: IfmsStatement[] = [];
  let error: string | null = null;
  try { statements = await getIfmsStatements(); } catch (e) { error = e instanceof Error ? e.message : "Could not load statements."; }

  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">iFMS Stock Statement</h1>
          <p className="page-subtitle">
            Upload the dealer stock report (opening, receipts, sales, closing per product) downloaded from the iFMS portal.
            It is stored as received and used by the 4-Way Reconciliation; it never changes your stock.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load statements: {error}</div>
             : <IfmsStockClient initialStatements={statements} />}
    </div>
  );
}
