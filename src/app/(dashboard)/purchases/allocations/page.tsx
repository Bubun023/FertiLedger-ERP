import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getCompanyAllocations, getShortOrders } from "@/actions/company-allocations";
import { getUserContext } from "@/actions/context";
import { getFormLookups } from "@/actions/lookups";
import LoadError from "@/components/LoadError";
import { mayDecideAllocation, mayEnterAllocation, mayEnterMfmsRef, maySetAside } from "@/lib/company-allocations";
import { dbErrorMessage } from "@/lib/db-error";
import AllocationsClient, { type Tab } from "./AllocationsClient";

export const metadata: Metadata = { title: "Company Allocations — Purchases" };

export default async function CompanyAllocationsPage({ searchParams }: { searchParams?: { tab?: string } }) {
  let ctx: Awaited<ReturnType<typeof getUserContext>>;
  try { ctx = await getUserContext(); } catch { redirect("/login"); }
  let data;
  try { data = await Promise.all([getCompanyAllocations(), getShortOrders(), getFormLookups(["parties", "locations", "products", "transporters"])]); }
  catch (err) { return <LoadError title="Company Allocations" message={dbErrorMessage(err, "Please try again.")} />; }
  const tab = (["short", "approve", "lift", "papers", "all"] as const).find((t) => t === searchParams?.tab) as Tab | undefined;
  return <AllocationsClient key={tab ?? ""} allocations={data[0]} shortOrders={data[1]} lookups={data[2]} userId={ctx.userId} initialTab={tab}
    can={{ enter: mayEnterAllocation(ctx.roleName), decide: mayDecideAllocation(ctx.roleName), setAside: maySetAside(ctx.roleName), mfms: mayEnterMfmsRef(ctx.roleName) }} />;
}
