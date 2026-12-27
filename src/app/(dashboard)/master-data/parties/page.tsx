import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getParties } from "@/actions/parties";
import LoadError from "@/components/LoadError";
import PartiesClient from "./PartiesClient";
import { getMyEntryRights } from "@/actions/entries";

export const metadata: Metadata = { title: "Parties" };

export default async function PartiesPage({ searchParams }: { searchParams: { archived?: string } }) {
  const archived = searchParams.archived === "1";
  // getUserContext() only throws when NOT authenticated.
  let role: string | null = null;
  try {
    role = (await getUserContext()).roleName;
  } catch {
    redirect("/login");
  }

  let items: Awaited<ReturnType<typeof getParties>>, rights: Awaited<ReturnType<typeof getMyEntryRights>>;
  try {
    [items, rights] = await Promise.all([getParties(archived), getMyEntryRights()]);
    items = items.filter((x) => x.is_active === !archived);
  } catch (e) {
    return <LoadError title="Parties" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  // only admins may mark an LOA verified (the database checks this again in save_party_loas)
  return <PartiesClient initialData={items} canVerify={role === "SUPER_ADMIN" || role === "BRANCH_ADMIN"} right={rights.parties} archived={archived} />;
}
