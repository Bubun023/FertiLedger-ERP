import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getCreditNotes } from "@/actions/credit-notes";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getReturnableInvoices } from "@/actions/sales-returns";
import CreditNotesClient from "./CreditNotesClient";

export const metadata: Metadata = { title: "Credit Notes — Sales" };

export default async function CreditNotesPage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const [notes, invoices, lookups, rights] = await Promise.all([getCreditNotes(), getReturnableInvoices(), getFormLookups(["locations", "products"]), getMyEntryRights()]);
  return <CreditNotesClient initialNotes={notes as unknown as Parameters<typeof CreditNotesClient>[0]["initialNotes"]} invoices={invoices} lookups={lookups} right={rights.credit_notes} />;
}
