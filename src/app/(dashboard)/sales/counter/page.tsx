import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFormLookups } from "@/actions/lookups";
import { getCounterMemos } from "@/actions/sales-invoices";
import CounterSaleClient from "./CounterSaleClient";

export const metadata: Metadata = { title: "Counter Sale — Sales" };

export default async function CounterSalePage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const [lookups, recent] = await Promise.all([
    getFormLookups(["locations", "products", "batches"]),
    getCounterMemos(),
  ]);
  return <CounterSaleClient lookups={lookups} recent={recent} />;
}
