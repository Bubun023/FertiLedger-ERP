import type { Metadata } from "next";
import { istToday } from "@/lib/ist";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getGstr1Data } from "@/actions/gst";
import Gstr1Client from "./Gstr1Client";

export const metadata: Metadata = { title: "GSTR-1 — FertiLedger ERP" };

// Default to current period
function currentPeriod() {
  const [year, month] = istToday().split("-");
  return `${month}${year}`;
}

export default async function Gstr1Page({ searchParams }: { searchParams: { period?: string } }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  const period = searchParams.period ?? currentPeriod();
  const data = await getGstr1Data(period);
  return <Gstr1Client data={data} currentPeriod={period} />;
}
