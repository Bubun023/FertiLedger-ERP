import type { Metadata } from "next";
import { getReinvoiceDrafts, getReturnRegister, getReturnableInvoices } from "@/actions/sales-returns";
import { getInvoiceCustomers } from "@/actions/sales-invoices";
import { getLocations } from "@/actions/locations";
import { getMyEntryRights } from "@/actions/entries";
import { dbErrorMessage } from "@/lib/db-error";
import type { RawFilters } from "@/lib/voucher-list";
import LoadError from "@/components/LoadError";
import ReturnsClient from "./ReturnsClient";

export const metadata: Metadata = { title: "Sales Returns — FertiLedger ERP" };
export const dynamic = "force-dynamic";

const load = (params: RawFilters) => Promise.all([getReturnRegister(params), getReturnableInvoices(), getReinvoiceDrafts(), getInvoiceCustomers(), getLocations(), getMyEntryRights()]);

export default async function SalesReturnsPage({ searchParams = {} }: { searchParams?: RawFilters }) {
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Sales Returns" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, invoices, drafts, parties, lo, rights] = data;
  const customers = parties.map((p) => ({ id: p.id, name: p.display_name ?? p.name }));
  type L = { id: string; name: string; location_type: string };
  const locations = (lo as L[]).filter((l) => l.location_type !== "IN_TRANSIT" && l.location_type !== "VIRTUAL").map((l) => ({ id: l.id, name: l.name, type: l.location_type }));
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
      <ReturnsClient list={list} invoices={invoices} drafts={drafts} customers={customers} locations={locations} right={rights.sales_return_requests} />
    </div>
  );
}
