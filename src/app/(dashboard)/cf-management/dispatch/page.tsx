import type { Metadata } from "next";
import { getDispatchRegister, type DispatchRow } from "@/actions/cf-dispatch";
import DispatchClient from "./DispatchClient";

export const metadata: Metadata = { title: "Dispatch & Delivery — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function DispatchPage() {
  let rows: DispatchRow[] = [];
  let error: string | null = null;
  try { rows = await getDispatchRegister(); }
  catch (e) { error = e instanceof Error ? e.message : "Could not load the register."; }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Dispatch &amp; Delivery Register</h1>
          <p className="page-subtitle">
            Every posted tax invoice with where it left from. &ldquo;C&amp;F direct&rdquo; invoices were dispatched straight from the
            C&amp;F depot to the buyer: stock left the depot only, with no movement through our own godown. Bill-to is the buyer,
            ship-to is whoever physically received the goods. Record the proof of delivery here.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div> : <DispatchClient rows={rows} />}
    </div>
  );
}
