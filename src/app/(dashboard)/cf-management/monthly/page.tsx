import type { Metadata } from "next";
import { getCfMonthlyStatements, getCfLocations, type CfMonthlyStatement, type CfLocation } from "@/actions/cf-dispatch";
import CfMonthlyClient from "./CfMonthlyClient";

export const metadata: Metadata = { title: "Monthly C&F Statement — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function CfMonthlyPage() {
  let statements: CfMonthlyStatement[] = [];
  let locations: CfLocation[] = [];
  let error: string | null = null;
  try {
    [statements, locations] = await Promise.all([getCfMonthlyStatements(), getCfLocations()]);
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load statements.";
  }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Monthly C&amp;F Statement</h1>
          <p className="page-subtitle">
            Enter the C&amp;F agent&apos;s month-end statement. It is compared batch by batch with our books, and product by product with
            the iFMS dealer stock statement for the same period (import it first under Agri Compliance → iFMS Stock Import, warehouse
            code = location code). Charges are recorded for reference; book the agent&apos;s bill in Accounting.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div>
             : <CfMonthlyClient statements={statements} locations={locations} />}
    </div>
  );
}
