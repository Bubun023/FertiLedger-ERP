// Licences master-data page — server component
// Fetches data server-side and passes to LicencesClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getLicences } from "@/actions/licences";
import { getParties } from "@/actions/parties";
import { getLocations } from "@/actions/locations";
import LoadError from "@/components/LoadError";
import { getMyEntryRights } from "@/actions/entries";
import LicencesClient from "./LicencesClient";

export const metadata: Metadata = { title: "Licences" };

export default async function LicencesPage({ searchParams }: { searchParams: { archived?: string } }) {
  const archived = searchParams.archived === "1";
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let data: [Awaited<ReturnType<typeof getLicences>>, Awaited<ReturnType<typeof getParties>>, Awaited<ReturnType<typeof getLocations>>, Awaited<ReturnType<typeof getMyEntryRights>>];
  try {
    data = await Promise.all([getLicences(archived), getParties(), getLocations(), getMyEntryRights()]);
  } catch (e) {
    return <LoadError title="Licences" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  const [items, parties, locations, rights] = data;
  return (
    <LicencesClient
      initialData={items}
      parties={parties.map((p) => ({ id: p.id as string, name: ((p.display_name ?? p.name) as string) }))}
      locations={locations.map((l) => ({ id: l.id as string, name: l.name as string }))}
      right={rights.licences}
      archived={archived}
    />
  );
}
