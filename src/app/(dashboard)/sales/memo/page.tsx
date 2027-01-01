import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFarmerSales } from "@/actions/farmer-sales";
import { getFormLookups } from "@/actions/lookups";
import { dbErrorMessage } from "@/lib/db-error";
import type { RawFilters } from "@/lib/voucher-list";
import LoadError from "@/components/LoadError";
import FarmerSalesClient from "./FarmerSalesClient";

export const metadata: Metadata = { title: "Farmer Sales — Sales" };

const load = (params: RawFilters) => Promise.all([getFarmerSales(params), getFormLookups(["farmers", "locations", "products"])]);

export default async function FarmerSalesPage({ searchParams = {} }: { searchParams?: RawFilters }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Farmer Sales" message={dbErrorMessage(e, "Please try again.")} />; }
  return <FarmerSalesClient list={data[0]} lookups={data[1]} />;
}
