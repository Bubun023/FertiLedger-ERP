import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getFormLookups } from "@/actions/lookups";
import { getPurchaseRequests } from "@/actions/purchase-requests";
import LoadError from "@/components/LoadError";
import { dbErrorMessage } from "@/lib/db-error";
import { mayDecideRequest, mayRaiseRequest } from "@/lib/purchase-requests";
import PurchaseRequestsClient from "./PurchaseRequestsClient";

export const metadata: Metadata = { title: "Purchase Requests — Purchases" };

export default async function PurchaseRequestsPage() {
  let ctx: Awaited<ReturnType<typeof getUserContext>>;
  try { ctx = await getUserContext(); } catch { redirect("/login"); }
  let data;
  try { data = await Promise.all([getPurchaseRequests(), getFormLookups(["parties", "locations", "products"])]); }
  catch (err) { return <LoadError title="Purchase Requests" message={dbErrorMessage(err, "Please try again.")} />; }
  return <PurchaseRequestsClient requests={data[0]} lookups={data[1]} userId={ctx.userId}
    canRaise={mayRaiseRequest(ctx.roleName)} canDecide={mayDecideRequest(ctx.roleName)} />;
}
