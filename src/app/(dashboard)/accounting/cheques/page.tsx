import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getChequeDiary } from "@/actions/cheques";
import { getFormLookups } from "@/actions/lookups";
import { dbErrorMessage } from "@/lib/db-error";
import { istToday } from "@/lib/daily-work";
import LoadError from "@/components/LoadError";
import { CHEQUE_TABS, type ChequeTab } from "@/lib/receipts";
import ChequesClient from "./ChequesClient";

export const metadata: Metadata = { title: "Cheque Diary" };
export const dynamic = "force-dynamic";

const load = () => Promise.all([getChequeDiary(), getFormLookups(["accounts"])]);

export default async function ChequesPage({ searchParams }: { searchParams?: { tab?: string } }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(); }
  catch (e) { return <LoadError title="Cheque Diary" message={dbErrorMessage(e, "Please try again.")} />; }
  const tab = CHEQUE_TABS.some((t) => t === searchParams?.tab) ? (searchParams!.tab as ChequeTab) : "hand";
  const banks = data[1].accounts.filter((a) => a.controlType === "BANK" || a.code === "1002");
  return <ChequesClient key={tab} initialTab={tab} rows={data[0]} banks={banks} today={istToday()} canWrite={role !== "VIEWER"} />;
}
