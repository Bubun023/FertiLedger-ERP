import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getDailyChecklist, getMfmsPending, getOrdersDue, getWorkTasks, getWorkTaskStatus } from "@/actions/daily-work";
import { getOrgUsers } from "@/actions/admin";
import { dbErrorMessage } from "@/lib/db-error";
import { DAILY_TABS, istToday, type DailyTab } from "@/lib/daily-work";
import LoadError from "@/components/LoadError";
import DailyWorkClient from "./DailyWorkClient";

export const metadata: Metadata = { title: "Daily Work" };
export const dynamic = "force-dynamic";

const load = (isAdmin: boolean) => Promise.all([
  getDailyChecklist(), getMfmsPending(), getOrdersDue(), getWorkTaskStatus(), getWorkTasks(),
  isAdmin ? getOrgUsers() : Promise.resolve([]),
]);

export default async function DailyWorkPage({ searchParams }: { searchParams?: { tab?: string } }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  const isAdmin = role === "SUPER_ADMIN" || role === "BRANCH_ADMIN";
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(isAdmin); }
  catch (e) { return <LoadError title="Daily Work" message={dbErrorMessage(e, "Please try again.")} />; }
  const [checklist, mfms, orders, tasks, taskList, users] = data;
  const people = Array.from(new Map(users.filter((u) => u.is_active).map((u) => [u.user_id, u.full_name ?? u.email ?? ""])))
    .map(([id, name]) => ({ id, name }));
  const tab = (DAILY_TABS as readonly string[]).includes(searchParams?.tab ?? "") ? (searchParams!.tab as DailyTab) : "checklist";
  return <DailyWorkClient key={tab} initialTab={tab} today={istToday()} canWrite={role !== "VIEWER"} isAdmin={isAdmin}
    checklist={checklist} mfms={mfms} orders={orders} tasks={tasks} taskList={taskList} people={people} />;
}
