import type { Metadata } from "next";
import { getReinvoiceDrafts, getReturnRegister, getReturnableInvoices,
         type ReinvoiceDraft, type ReturnRegisterRow, type ReturnableInvoice } from "@/actions/sales-returns";
import { getParties } from "@/actions/parties";
import { getLocations } from "@/actions/locations";
import { getMyEntryRights } from "@/actions/entries";
import { NO_RIGHT, type EntryRight } from "@/lib/entries";
import ReturnsClient from "./ReturnsClient";

export const metadata: Metadata = { title: "Sales Returns — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function SalesReturnsPage() {
  let rows: ReturnRegisterRow[] = [];
  let invoices: ReturnableInvoice[] = [];
  let drafts: ReinvoiceDraft[] = [];
  let customers: { id: string; name: string }[] = [];
  let locations: { id: string; name: string; type: string }[] = [];
  let right: EntryRight = NO_RIGHT;
  let error: string | null = null;
  try {
    const [r, i, d, pa, lo, rights] = await Promise.all([getReturnRegister(), getReturnableInvoices(), getReinvoiceDrafts(), getParties(), getLocations(), getMyEntryRights()]);
    right = rights.sales_return_requests;
    rows = r; invoices = i; drafts = d;
    type P = { id: string; name: string; party_type: string; is_customer: boolean | null };
    customers = (pa as P[]).filter((p) => p.is_customer || ["CUSTOMER", "BOTH"].includes(p.party_type)).map((p) => ({ id: p.id, name: p.name }));
    type L = { id: string; name: string; location_type: string };
    locations = (lo as L[]).filter((l) => l.location_type !== "IN_TRANSIT" && l.location_type !== "VIRTUAL")
      .map((l) => ({ id: l.id, name: l.name, type: l.location_type }));
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load sales returns.";
  }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Sales Returns &amp; Re-invoicing</h1>
          <p className="page-subtitle">
            A return goes: request (with the party&apos;s letter) → compliance check
            (iFMS / PoS, buyer ITC) → goods check (what actually happened, where the goods are) → admin approval → credit note →
            fresh invoice for goods that came back. Re-invoicing the same buyer needs an admin override with a written approval.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div>
             : <ReturnsClient rows={rows} invoices={invoices} drafts={drafts} customers={customers} locations={locations} right={right} />}
    </div>
  );
}
