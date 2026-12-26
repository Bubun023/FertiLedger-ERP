import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getSalesOrders } from "@/actions/sales-orders";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getCompanyPeople, getOrderTasks } from "@/actions/order-tasks";
import SalesOrdersClient from "./SalesOrdersClient";

export const metadata: Metadata = { title: "Sales Orders — Sales" };

export default async function SalesOrdersPage({ searchParams }: { searchParams?: { order?: string } }) {
  let ctx: Awaited<ReturnType<typeof getUserContext>>;
  try { ctx = await getUserContext(); } catch { redirect("/login"); }
  const [orders, lookups, tasks, people, rights] = await Promise.all([getSalesOrders(), getFormLookups(["parties", "locations", "products"]), getOrderTasks(), getCompanyPeople(), getMyEntryRights()]);
  const isAdmin = ctx.roleName === "SUPER_ADMIN" || ctx.roleName === "BRANCH_ADMIN";
  return <SalesOrdersClient initialOrders={orders as unknown as Parameters<typeof SalesOrdersClient>[0]["initialOrders"]} lookups={lookups}
    openTasks={tasks.filter((t) => t.status === "OPEN").map((t) => ({ so_id: t.so_id, late: t.days_overdue > 0 }))} people={people} initialOrderId={searchParams?.order}
    me={{ userId: ctx.userId, isAdmin, canWrite: ctx.roleName !== "VIEWER" }} right={rights.sales_orders} />;
}
