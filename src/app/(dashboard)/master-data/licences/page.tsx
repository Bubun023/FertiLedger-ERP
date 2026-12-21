// Licences master-data page — server component
// Fetches data server-side and passes to LicencesClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getLicences } from "@/actions/licences";
import { getParties } from "@/actions/parties";
import { getLocations } from "@/actions/locations";
import LicencesClient from "./LicencesClient";

export const metadata: Metadata = { title: "Licences" };

export default async function LicencesPage() {
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  const [items, parties, locations] = await Promise.all([getLicences(), getParties(), getLocations()]);
  return (
    <LicencesClient
      initialData={items}
      parties={parties.map((p) => ({ id: p.id as string, name: p.name as string }))}
      locations={locations.map((l) => ({ id: l.id as string, name: l.name as string }))}
    />
  );
}
