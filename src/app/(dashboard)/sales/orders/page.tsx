import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getOrderNumber, getSalesOrders } from "@/actions/sales-orders";
import { getMyEntryRights } from "@/actions/entries";
import { getFormLookups } from "@/actions/lookups";
import { getCompanyPeople, getOrderTasks } from "@/actions/order-tasks";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import SalesOrdersClient from "./SalesOrdersClient";

export const metadata: Metadata = { title: "Sales Orders — Sales" };

type Params = Record<string, string | string[] | undefined>;
/** ?order=<id> (from a task or an allocation) lists that order, opened. */
async function load(params: Params) {
  const wanted = Array.isArray(params.order) ? params.order[0] : params.order;
  const number = wanted ? await getOrderNumber(wanted) : null;
  return Promise.all([getSalesOrders(number ? { ...params, q: number } : params), getFormLookups(["parties", "locations", "products"]),
    getOrderTasks(), getCompanyPeople(), getMyEntryRights(), number ? wanted : undefined]);
}

export default async function SalesOrdersPage({ searchParams = {} }: { searchParams?: Params }) {
  let ctx: Awaited<ReturnType<typeof getUserContext>>;
  try { ctx = await getUserContext(); } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Sales Orders" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, lookups, tasks, people, rights, orderId] = data;
  const isAdmin = ctx.roleName === "SUPER_ADMIN" || ctx.roleName === "BRANCH_ADMIN";
  return <SalesOrdersClient list={list} lookups={lookups}
    openTasks={tasks.filter((t) => t.status === "OPEN").map((t) => ({ so_id: t.so_id, late: t.days_overdue > 0 }))} people={people} initialOrderId={orderId}
    me={{ userId: ctx.userId, isAdmin, canWrite: ctx.roleName !== "VIEWER" }} right={rights.sales_orders} />;
}
