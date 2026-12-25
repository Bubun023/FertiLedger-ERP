// Locations master-data page — server component
// Fetches data server-side and passes to LocationsClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getLocations } from "@/actions/locations";
import LoadError from "@/components/LoadError";
import LocationsClient from "./LocationsClient";

export const metadata: Metadata = { title: "Locations" };

export default async function LocationsPage() {
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let items: Awaited<ReturnType<typeof getLocations>>;
  try {
    items = await getLocations();
  } catch (e) {
    return <LoadError title="Locations" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  return <LocationsClient initialData={items} />;
}
