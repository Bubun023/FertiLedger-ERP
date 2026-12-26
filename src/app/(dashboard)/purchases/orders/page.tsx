import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getPurchaseOrders } from "@/actions/purchase-orders";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getPurchaseRequests } from "@/actions/purchase-requests";
import { mayDecideRequest, toOrder } from "@/lib/purchase-requests";
import PurchaseOrdersClient from "./PurchaseOrdersClient";

export const metadata: Metadata = { title: "Purchase Orders — Purchases" };

export default async function PurchaseOrdersPage({ searchParams }: { searchParams?: { request?: string } }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  const [orders, lookups, requests, rights] = await Promise.all([getPurchaseOrders(), getFormLookups(["parties", "locations", "products"]),
    searchParams?.request ? getPurchaseRequests(searchParams.request) : Promise.resolve([]), getMyEntryRights()]);
  const request = requests.find(toOrder);
  // the key starts the form afresh when it is opened from another request
  return <PurchaseOrdersClient key={request?.id ?? "list"} request={request} isAdmin={mayDecideRequest(role)} right={rights.purchase_orders} initialOrders={orders as unknown as Parameters<typeof PurchaseOrdersClient>[0]["initialOrders"]} lookups={lookups} />;
}
