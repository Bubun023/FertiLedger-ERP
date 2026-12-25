/** Daily work (migration 075) through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, mustSucceed, tenantId } from "@/test/int/helpers";
import { istToday } from "@/lib/daily-work";
import { addStandardTasks, carryOverSalesOrder, getDailyChecklist, getOrdersDue, getWorkTasks, getWorkTaskStatus, saveWorkTask, setWorkTaskDone } from "@/actions/daily-work";
import { getMissingUpdates, getSystemCheck } from "@/actions/system-check";

const today = istToday();
beforeAll(async () => { for (const u of ["admin", "sales", "viewer"] as const) await signInAs(u); });

describe("daily work", () => {
  it("adds the usual tasks once, admins only", async () => {
    actAs("sales");
    expect((await saveWorkTask({ name: `No ${tag}`, recurrence: "DAILY", start_date: today, priority: "LOW", tag: "OTHER" })).success).toBe(false);
    actAs("admin");
    mustSucceed(await addStandardTasks(), "addStandardTasks");
    expect(await addStandardTasks()).toEqual({ success: true, added: 0 });
    expect((await getWorkTasks()).length).toBeGreaterThanOrEqual(9);
  });

  it("a task is ticked and unticked; a viewer cannot", async () => {
    mustSucceed(await saveWorkTask({ name: `Task ${tag}`, recurrence: "DAILY", start_date: today, priority: "HIGH", tag: "OTHER" }), "saveWorkTask");
    const find = async () => (await getWorkTaskStatus()).filter((t) => t.name === `Task ${tag}`);
    const [t] = await find();
    expect(t.status).toBe("OPEN");
    actAs("viewer");
    expect((await setWorkTaskDone(t.task_id, today, true)).success).toBe(false);
    actAs("sales");
    mustSucceed(await setWorkTaskDone(t.task_id, today, true), "tick");
    expect((await find())[0]).toMatchObject({ status: "DONE" });
    mustSucceed(await setWorkTaskDone(t.task_id, today, false), "untick");
    expect((await find())[0].status).toBe("OPEN");
  });

  it("a late order is on the checklist until it is carried over", async () => {
    const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", await tenantId()).limit(1).single();
    const old = new Date(Date.parse(today) - 4 * 864e5).toISOString().slice(0, 10);
    const { data: so, error } = await admin.from("sales_orders").insert({ tenant_id: await tenantId(), organisation_id: org!.id,
      order_number: `SO-${tag}`, order_date: old, customer_name: "Late buyer" }).select("id").single();
    expect(error).toBeNull();
    const late = async () => (await getDailyChecklist()).find((c) => c.item === "ORDERS_OVERDUE")!.pending;
    const before = await late();
    expect((await getOrdersDue()).find((o) => o.id === so!.id)).toMatchObject({ days_overdue: 3 });
    expect((await carryOverSalesOrder(so!.id, today, "")).success).toBe(false);
    mustSucceed(await carryOverSalesOrder(so!.id, today, "waiting for the truck"), "carryOver");
    expect(await late()).toBe(before - 1);
  });
});

describe("system check", () => {
  it("finds every update on an up-to-date database; hidden from other roles", async () => {
    actAs("admin");
    expect((await getSystemCheck())!.rows.filter((r) => r.status !== "OK")).toEqual([]);
    expect(await getMissingUpdates()).toEqual([]);
    actAs("sales");
    expect(await getSystemCheck()).toBeNull();
  });
});
