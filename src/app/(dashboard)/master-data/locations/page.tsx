// Locations master-data page — server component
// Fetches data server-side and passes to LocationsClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getLocations } from "@/actions/locations";
import LoadError from "@/components/LoadError";
import LocationsClient from "./LocationsClient";
import { getMyEntryRights } from "@/actions/entries";

export const metadata: Metadata = { title: "Locations" };

export default async function LocationsPage({ searchParams }: { searchParams: { archived?: string } }) {
  const archived = searchParams.archived === "1";
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let items: Awaited<ReturnType<typeof getLocations>>, rights: Awaited<ReturnType<typeof getMyEntryRights>>;
  try {
    [items, rights] = await Promise.all([getLocations(archived), getMyEntryRights()]);
    items = items.filter((x) => x.is_active === !archived);
  } catch (e) {
    return <LoadError title="Locations" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  return <LocationsClient initialData={items} right={rights.locations} archived={archived} />;
}
