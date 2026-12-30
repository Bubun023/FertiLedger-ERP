import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getPurchaseInvoices, getSupplierPayables } from "@/actions/purchase-invoices";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import PurchaseInvoicesClient from "./PurchaseInvoicesClient";

export const metadata: Metadata = { title: "Purchase Invoices — Purchases" };

type Params = Record<string, string | string[] | undefined>;
const load = (params: Params) => Promise.all([getPurchaseInvoices(params), getSupplierPayables(), getFormLookups(["parties", "locations", "products"]), getMyEntryRights()]);

export default async function PurchaseInvoicesPage({ searchParams = {} }: { searchParams?: Params }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Purchase Invoices" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, payables, lookups, rights] = data;
  return <PurchaseInvoicesClient list={list} supplierPayables={payables} lookups={lookups} right={rights.purchase_invoices} />;
}
