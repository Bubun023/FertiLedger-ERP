import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getCreditExcess, getCreditExcessSales, getCreditHolds, getCreditPositions } from "@/actions/credit";
import { istToday } from "@/lib/daily-work";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import CreditClient from "./CreditClient";

export const metadata: Metadata = { title: "Credit Control" };
export const dynamic = "force-dynamic";

const ISO = /^\d{4}-\d{2}-\d{2}$/;
const load = (from: string, to: string) => Promise.all([getCreditHolds(), getCreditPositions(), getCreditExcess(), getCreditExcessSales(from, to)]);

export default async function CreditPage({ searchParams }: { searchParams?: { from?: string; to?: string } }) {
  const day = (v: string | undefined) => (v && ISO.test(v) && !Number.isNaN(Date.parse(v)) ? v : null);
  const today = istToday(), to = day(searchParams?.to) ?? today, from = day(searchParams?.from) ?? `${today.slice(0, 8)}01`;
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(from, to); }
  catch (e) { return <LoadError title="Credit Control" message={dbErrorMessage(e, "Please try again.")} />; }
  return <CreditClient holds={data[0]} positions={data[1]} excess={data[2]} sales={data[3]} from={from} to={to} isAdmin={role === "SUPER_ADMIN" || role === "BRANCH_ADMIN"} />;
}
