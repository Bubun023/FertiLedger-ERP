import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getCreditNotes } from "@/actions/credit-notes";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getReturnableInvoices } from "@/actions/sales-returns";
import { dbErrorMessage } from "@/lib/db-error";
import type { RawFilters } from "@/lib/voucher-list";
import LoadError from "@/components/LoadError";
import CreditNotesClient from "./CreditNotesClient";

export const metadata: Metadata = { title: "Credit Notes — Sales" };

const load = (params: RawFilters) => Promise.all([getCreditNotes(params), getReturnableInvoices(), getFormLookups(["locations", "products"]), getMyEntryRights()]);

export default async function CreditNotesPage({ searchParams = {} }: { searchParams?: RawFilters }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Credit Notes" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, invoices, lookups, rights] = data;
  return <CreditNotesClient list={list} invoices={invoices} lookups={lookups} right={rights.credit_notes} />;
}
