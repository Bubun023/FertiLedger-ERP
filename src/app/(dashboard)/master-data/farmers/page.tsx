// Farmers master-data page — server component
// Fetches data server-side and passes to FarmersClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFarmers, getKycRights, type KycRights } from "@/actions/farmers";
import { getParties } from "@/actions/parties";
import FarmersClient, { type Farmer } from "./FarmersClient";

export const metadata: Metadata = { title: "Farmers" };

const NO_RIGHTS: KycRights = { can_read: false, can_create: false, can_update: false, can_reveal: false, is_admin: false, bulk_export: false, retention_years: 8 };

export default async function FarmersPage() {
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  const [items, rights, parties] = await Promise.all([getFarmers(), getKycRights().catch(() => NO_RIGHTS), getParties()]);
  type P = { id: string; name: string; party_type: string; is_customer: boolean | null; fert_authorization: string | null };
  const retailers = (parties as P[])
    .filter((p) => p.fert_authorization === "RETAILER" || p.fert_authorization === "WHOLESALE_AND_RETAIL" || p.is_customer)
    .map((p) => ({ id: p.id, name: p.name }));
  return <FarmersClient initialData={items as unknown as Farmer[]} rights={rights} retailers={retailers} />;
}
