import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getDailyChecklist, getMfmsPending, getOpenDrafts, getOrdersDue, getWorkTasks, getWorkTaskStatus } from "@/actions/daily-work";
import { getCompanyPeople, getOrderTasks } from "@/actions/order-tasks";
import { dbErrorMessage } from "@/lib/db-error";
import { DAILY_TABS, istToday, type DailyTab } from "@/lib/daily-work";
import LoadError from "@/components/LoadError";
import DailyWorkClient from "./DailyWorkClient";

export const metadata: Metadata = { title: "Daily Work" };
export const dynamic = "force-dynamic";

const load = () => Promise.all([
  getDailyChecklist(), getMfmsPending(), getOrdersDue(), getWorkTaskStatus(), getWorkTasks(),
  getOrderTasks(), getCompanyPeople(), getOpenDrafts(),
]);

export default async function DailyWorkPage({ searchParams }: { searchParams?: { tab?: string } }) {
  let role: string | null, userId: string;
  try { ({ roleName: role, userId } = await getUserContext()); } catch { redirect("/login"); }
  const isAdmin = role === "SUPER_ADMIN" || role === "BRANCH_ADMIN";
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(); }
  catch (e) { return <LoadError title="Daily Work" message={dbErrorMessage(e, "Please try again.")} />; }
  const [checklist, mfms, orders, tasks, taskList, orderTasks, people, drafts] = data;
  const tab = (DAILY_TABS as readonly string[]).includes(searchParams?.tab ?? "") ? (searchParams!.tab as DailyTab) : "checklist";
  return <DailyWorkClient key={tab} initialTab={tab} today={istToday()} canWrite={role !== "VIEWER"} isAdmin={isAdmin}
    checklist={checklist} drafts={drafts} mfms={mfms} orders={orders} tasks={tasks} taskList={taskList} orderTasks={orderTasks} userId={userId} people={people} />;
}
