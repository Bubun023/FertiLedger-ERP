import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFormLookups } from "@/actions/lookups";
import { getSalesInvoices } from "@/actions/sales-invoices";
import CounterSaleClient, { type RecentMemo } from "./CounterSaleClient";

export const metadata: Metadata = { title: "Counter Sale — Sales" };

export default async function CounterSalePage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const [lookups, invoices] = await Promise.all([
    getFormLookups(["locations", "products", "batches"]),
    getSalesInvoices(),
  ]);
  const today = new Date().toISOString().slice(0, 10);
  const recent = (invoices as unknown as (RecentMemo & { is_counter_memo: boolean | null })[])
    .filter((i) => i.is_counter_memo && i.invoice_date === today)
    .map(({ id, invoice_number, invoice_date, customer_name, net_receivable, status }) =>
      ({ id, invoice_number, invoice_date, customer_name, net_receivable, status }));

  return <CounterSaleClient lookups={lookups} recent={recent} />;
}
