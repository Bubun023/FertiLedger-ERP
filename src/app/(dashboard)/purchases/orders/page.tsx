import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getPurchaseOrders } from "@/actions/purchase-orders";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getPurchaseRequests } from "@/actions/purchase-requests";
import { mayDecideRequest, toOrder } from "@/lib/purchase-requests";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import PurchaseOrdersClient from "./PurchaseOrdersClient";

export const metadata: Metadata = { title: "Purchase Orders — Purchases" };

type Params = Record<string, string | string[] | undefined>;
const load = (params: Params) => {
  const request = Array.isArray(params.request) ? params.request[0] : params.request;
  return Promise.all([getPurchaseOrders(params), getFormLookups(["parties", "locations", "products"]),
    request ? getPurchaseRequests(request) : Promise.resolve([]), getMyEntryRights()]);
};

export default async function PurchaseOrdersPage({ searchParams = {} }: { searchParams?: Params }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Purchase Orders" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, lookups, requests, rights] = data;
  const request = requests.find(toOrder);
  // the key starts the form afresh when it is opened from another request
  return <PurchaseOrdersClient key={request?.id ?? "list"} request={request} isAdmin={mayDecideRequest(role)} right={rights.purchase_orders} list={list} lookups={lookups} />;
}
