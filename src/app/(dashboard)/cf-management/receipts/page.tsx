import type { Metadata } from "next";
import { getPendingCfReceipts, getCfReceiptAcks, type PendingCfReceipt, type CfReceiptAck } from "@/actions/cf-dispatch";
import CfReceiptsClient from "./CfReceiptsClient";

export const metadata: Metadata = { title: "C&F Receipts — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function CfReceiptsPage() {
  let pending: PendingCfReceipt[] = [];
  let acks: CfReceiptAck[] = [];
  let error: string | null = null;
  try {
    [pending, acks] = await Promise.all([getPendingCfReceipts(), getCfReceiptAcks()]);
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load C&F receipts.";
  }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">C&amp;F Receipt Acknowledgement</h1>
          <p className="page-subtitle">
            Company invoices booked straight into a C&amp;F depot wait here until the agent confirms what arrived. A shortage or
            damage opens a claim automatically. Stock is never changed here: once the claim is decided, post a stock adjustment
            for the loss.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div>
             : <CfReceiptsClient pending={pending} acks={acks} />}
    </div>
  );
}
