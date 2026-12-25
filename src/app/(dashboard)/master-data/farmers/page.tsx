// Farmers master-data page — server component
// Fetches data server-side and passes to FarmersClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFarmers, getKycRights, type KycRights } from "@/actions/farmers";
import { getParties } from "@/actions/parties";
import LoadError from "@/components/LoadError";
import FarmersClient, { type Farmer } from "./FarmersClient";

export const metadata: Metadata = { title: "Farmers" };

const NO_RIGHTS: KycRights = { can_read: false, can_create: false, can_update: false, can_reveal: false, is_admin: false, bulk_export: false, retention_years: 8 };

export default async function FarmersPage() {
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let loaded: [Awaited<ReturnType<typeof getFarmers>>, KycRights, Awaited<ReturnType<typeof getParties>>];
  try {
    loaded = await Promise.all([getFarmers(), getKycRights().catch(() => NO_RIGHTS), getParties()]);
  } catch (e) {
    return <LoadError title="Farmers" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  const [items, rights, parties] = loaded;
  // a farmer can be linked only to an active customer without an LOA (the database checks this again)
  const retailers = parties
    .filter((p) => p.is_customer && !p.loa_applicable)
    .map((p) => ({ id: p.id, name: p.display_name ?? p.name }));
  return <FarmersClient initialData={items as unknown as Farmer[]} rights={rights} retailers={retailers} />;
}
