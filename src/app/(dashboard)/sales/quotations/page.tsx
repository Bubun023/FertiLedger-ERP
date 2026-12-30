import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getQuotations } from "@/actions/sales-orders";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import QuotationsClient from "./QuotationsClient";

export const metadata: Metadata = { title: "Quotations — Sales" };

type Params = Record<string, string | string[] | undefined>;
const load = (params: Params) => Promise.all([getQuotations(params), getFormLookups(["parties", "products"]), getMyEntryRights()]);

export default async function QuotationsPage({ searchParams = {} }: { searchParams?: Params }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Quotations" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, lookups, rights] = data;
  return <QuotationsClient list={list} lookups={lookups} right={rights.sales_quotations} />;
}
