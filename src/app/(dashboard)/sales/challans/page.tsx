import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getChallanControls, getOpenChallans, getSaleChallans } from "@/actions/sale-challans";
import { getOrdersToInvoice } from "@/actions/sales-invoices";
import LoadError from "@/components/LoadError";
import { dbErrorMessage } from "@/lib/db-error";
import ChallansClient, { type Tab } from "./ChallansClient";
import { hasRole, isAdminRole, isDraftsOnly } from "@/lib/roles";

export const metadata: Metadata = { title: "Deliveries on Challan — Sales" };

export default async function SaleChallansPage({ searchParams }: { searchParams?: { tab?: string; order?: string } }) {
  let ctx: Awaited<ReturnType<typeof getUserContext>>;
  try { ctx = await getUserContext(); } catch { redirect("/login"); }
  let data;
  try {
    data = await Promise.all([getOpenChallans(), getSaleChallans(), getChallanControls(), getFormLookups(["parties", "locations", "products"]), getOrdersToInvoice(), getMyEntryRights()]);
  } catch (err) { return <LoadError title="Deliveries on Challan" message={dbErrorMessage(err, "Please try again.")} />; }
  const [open, { drafts, latest }, controls, lookups, orders, rights] = data;
  const role = ctx.roleName ?? "";
  const tab = (["open", "drafts", "all", "gaps"] as const).find((t) => t === searchParams?.tab) as Tab | undefined;
  return <ChallansClient key={`${tab ?? ""}${searchParams?.order ?? ""}`} open={open} drafts={drafts} latest={latest} gaps={controls.gaps} days={controls.days} lookups={lookups}
    orders={orders} right={rights.sale_challans} initialTab={tab} initialOrderId={searchParams?.order}
    can={{ enter: role !== "VIEWER" && role !== "FMS_COMPLIANCE", post: !isDraftsOnly(role), admin: isAdminRole(role), invoice: isDraftsOnly(role) || hasRole(role, ["SUPER_ADMIN", "BRANCH_ADMIN", "SALES_MANAGER", "ACCOUNTANT"]) }} />;
}
