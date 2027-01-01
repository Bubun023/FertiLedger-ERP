import { istToday } from "@/lib/ist";
import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getAgriSeasons, getAcrLimits, getAcrUsage } from "@/actions/acr";
import { getFormLookups } from "@/actions/lookups";
import AcrClient from "./AcrClient";

export const metadata: Metadata = { title: "ACR Limits — FMS" };

export default async function AcrPage({ searchParams }: { searchParams?: { season?: string; retailer?: string } }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  const [seasons, limits, lookups] = await Promise.all([getAgriSeasons(), getAcrLimits(), getFormLookups(["products", "parties"])]);
  // default: the active season containing today, else the latest one
  const today = istToday();
  const current = seasons.find((s) => s.is_active && s.start_date <= today && s.end_date >= today) ?? seasons[0];
  const seasonId = seasons.some((s) => s.id === searchParams?.season) ? searchParams!.season! : current?.id;
  const retailerId = searchParams?.retailer ?? "";
  const usage = await getAcrUsage(seasonId, retailerId || undefined);

  return <AcrClient seasons={seasons} limits={limits} usage={usage} lookups={lookups} seasonId={seasonId ?? ""} retailerId={retailerId} />;
}
