import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getPurchaseReturns, getDebitNoteInvoices } from "@/actions/purchase-returns";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import DebitNotesClient from "./DebitNotesClient";

export const metadata: Metadata = { title: "Debit Notes — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function DebitNotesPage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const [notes, invoices, lookups, rights] = await Promise.all([
    getPurchaseReturns(), getDebitNoteInvoices(), getFormLookups(["locations"]), getMyEntryRights(),
  ]);

  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Debit Notes</h1>
          <p className="page-subtitle">
            Goods returned to a supplier, or a value claim on a supplier&apos;s bill. Posting takes the goods out of stock,
            reverses the input tax credit and reduces what you owe the supplier.
          </p>
        </div>
      </div>
      <DebitNotesClient right={rights.purchase_returns} notes={notes} invoices={invoices} locations={lookups.locations.map((l) => ({ id: l.id, name: l.name, code: l.code }))} />
    </div>
  );
}
