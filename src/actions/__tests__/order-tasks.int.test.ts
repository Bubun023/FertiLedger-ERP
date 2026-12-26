/** Tasks linked to a sales order (migration 079) through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, mustSucceed, tenantId } from "@/test/int/helpers";
import { istToday } from "@/lib/daily-work";
import { getDailyChecklist } from "@/actions/daily-work";
import { cancelEntry } from "@/actions/entries";
import { getCompanyPeople, getOrderTasks, loadOrderTasks, saveOrderTask, setOrderTaskStatus } from "@/actions/order-tasks";

const today = istToday();
let so = "";
beforeAll(async () => {
  for (const u of ["admin", "sales", "stock", "viewer"] as const) await signInAs(u);
  const tenant = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tenant).limit(1).single();
  const { data, error } = await admin.from("sales_orders").insert({ tenant_id: tenant, organisation_id: org!.id, order_number: `OT-${tag}`,
    order_date: today, customer_name: "Task buyer" }).select("id").single();
  expect(error).toBeNull();
  so = data!.id;
});
const due = async () => (await getDailyChecklist()).find((c) => c.item === "ORDER_TASKS")!.pending;

describe("order tasks", () => {
  it("sales adds one for the stock manager, who ticks it", async () => {
    actAs("sales");
    const { data: sm } = await admin.auth.admin.listUsers({ perPage: 1000 });
    const stockId = sm.users.find((u) => u.email === "stock@fertiledger.test")!.id;
    expect((await getCompanyPeople()).some((p) => p.id === stockId)).toBe(true);
    const before = await due();
    mustSucceed(await saveOrderTask({ so_id: so, title: "Arrange a vehicle", due_date: today, assigned_to: stockId }), "add");
    expect(await due()).toBe(before + 1);
    const [t] = (await getOrderTasks()).filter((x) => x.so_id === so);
    expect(t).toMatchObject({ title: "Arrange a vehicle", assigned_to: stockId, customer_name: "Task buyer", status: "OPEN" });
    actAs("viewer");
    expect((await setOrderTaskStatus(t.id, "DONE")).success).toBe(false);
    actAs("stock");
    mustSucceed(await setOrderTaskStatus(t.id, "DONE"), "tick");
    expect(await due()).toBe(before);
  });
  it("an empty title is refused; cancelling the order cancels its open tasks", async () => {
    actAs("sales");
    expect((await saveOrderTask({ so_id: so, title: " ", due_date: today })).success).toBe(false);
    mustSucceed(await saveOrderTask({ so_id: so, title: "Call the buyer", due_date: today }), "add");
    expect(await cancelEntry("sales_orders", so, "buyer withdrew")).toMatchObject({ success: false });       // no right until the admin gives it
    actAs("admin");
    mustSucceed(await cancelEntry("sales_orders", so, "buyer withdrew"), "cancel order");
    actAs("sales");
    const r = await loadOrderTasks(so);
    expect("tasks" in r && r.tasks.map((t) => `${t.title}:${t.status}`).sort()).toEqual(["Arrange a vehicle:DONE", "Call the buyer:CANCELLED"]);
    expect((await saveOrderTask({ so_id: so, title: "One more", due_date: today })).success).toBe(false);
  });
});
