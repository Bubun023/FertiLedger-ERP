import type { Metadata } from "next";
import { getStockCustody, type CustodyRow } from "@/actions/cf-dispatch";
import CustodyClient from "./CustodyClient";

export const metadata: Metadata = { title: "Ownership & Custody — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function CustodyPage() {
  let rows: CustodyRow[] = [];
  let error: string | null = null;
  try { rows = await getStockCustody(); }
  catch (e) { error = e instanceof Error ? e.message : "Could not load stock."; }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Stock Ownership &amp; Custody</h1>
          <p className="page-subtitle">
            All stock here is owned by the company (it sits in the stock account at cost). Custody shows who physically holds it:
            own staff, a C&amp;F agent, or a transporter while in transit. &ldquo;Available&rdquo; leaves out stock reserved by approved
            C&amp;F withdrawals and anything damaged, expired, quarantined or in transit.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div> : <CustodyClient rows={rows} />}
    </div>
  );
}
