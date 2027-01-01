// Farmers master-data page — server component
// Fetches data server-side and passes to FarmersClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFarmers, getKycRights, type KycRights } from "@/actions/farmers";
import { getPartyNames } from "@/actions/parties";
import LoadError from "@/components/LoadError";
import FarmersClient, { type Farmer } from "./FarmersClient";
import { getMyEntryRights } from "@/actions/entries";

export const metadata: Metadata = { title: "Farmers" };

const NO_RIGHTS: KycRights = { can_read: false, can_create: false, can_update: false, can_reveal: false, is_admin: false, bulk_export: false, retention_years: 8 };

export default async function FarmersPage({ searchParams }: { searchParams: { archived?: string } }) {
  const archived = searchParams.archived === "1";
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let loaded: [Awaited<ReturnType<typeof getFarmers>>, KycRights, Awaited<ReturnType<typeof getPartyNames>>, Awaited<ReturnType<typeof getMyEntryRights>>];
  try {
    loaded = await Promise.all([getFarmers(archived), getKycRights().catch(() => NO_RIGHTS), getPartyNames(), getMyEntryRights()]);
  } catch (e) {
    return <LoadError title="Farmers" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  const [all, rights, parties, entryRights] = loaded;
  const items = (all as unknown as Farmer[]).filter((x) => x.is_active === !archived);
  // a farmer can be linked only to an active customer without an LOA (the database checks this again)
  const retailers = parties
    .filter((p) => p.is_customer && !p.loa_applicable)
    .map((p) => ({ id: p.id, name: p.display_name ?? p.name }));
  return <FarmersClient initialData={items} rights={rights} retailers={retailers} right={entryRights.farmers} archived={archived} />;
}
