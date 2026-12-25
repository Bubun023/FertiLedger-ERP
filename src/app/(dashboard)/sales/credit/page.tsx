import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getCreditHolds, getCreditPositions } from "@/actions/credit";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import CreditClient from "./CreditClient";

export const metadata: Metadata = { title: "Credit Control" };
export const dynamic = "force-dynamic";

const load = () => Promise.all([getCreditHolds(), getCreditPositions()]);

export default async function CreditPage() {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(); }
  catch (e) { return <LoadError title="Credit Control" message={dbErrorMessage(e, "Please try again.")} />; }
  return <CreditClient holds={data[0]} positions={data[1]} isAdmin={role === "SUPER_ADMIN" || role === "BRANCH_ADMIN"} />;
}
