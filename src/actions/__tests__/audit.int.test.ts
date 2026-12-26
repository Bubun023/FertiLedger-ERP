import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { getAuditLog, getAuditPeople, loadAuditLog } from "@/actions/audit";
import { addParty, updateParty } from "@/actions/parties";
import { admin, form, idByName, tag } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";

describe("audit log through the real actions", () => {
  const name = `Audit Trader ${tag}`;
  let id = "";
  beforeAll(async () => { for (const u of ["admin", "sales", "branch"] as const) await signInAs(u); });
  afterAll(() => actAs("admin"));

  it("shows who created and who changed a party, with old and new values, once each", async () => {
    actAs("sales");
    const base = { name, code: `AUD-${tag}`, party_type: "CUSTOMER", is_customer: true, phone: "9800011111", address: "Main road", district: "Hooghly", state: "West Bengal" };
    const made = await addParty({}, form(base)) as { success?: boolean; error?: string };
    expect(made.error).toBeUndefined();
    id = await idByName("parties", name);
    actAs("admin");
    const saved = await updateParty(id, {}, form({ ...base, phone: "9800022222" })) as { error?: string };
    expect(saved.error).toBeUndefined();
    const log = await getAuditLog({ record: id });
    expect(log.rows.map((r) => r.kind)).toEqual(["EDITED", "CREATED"]);
    expect(log.rows[0].user_name).not.toBe(log.rows[1].user_name);
    expect(log.rows[0].changes.find((c) => c.field === "phone")).toEqual({ field: "phone", old: "9800011111", new: "9800022222" });
    expect(log.rows[1].user_role).toBe("SALES_MANAGER");
    expect(log.rows[1].record_label).toContain(tag);
  });

  it("finds entries by value, type, kind and person", async () => {
    const who = (await getAuditPeople()).map((p) => p.id);
    expect(who.length).toBeGreaterThan(5);
    expect((await getAuditLog({ search: "9800022222", type: "group:Master data", kind: "EDITED" })).total).toBeGreaterThan(0);
    expect((await getAuditLog({ search: tag, type: "sales_invoices" })).total).toBe(0);
    // the export: items are rows of their own, with the document they belong to
    const flat = await getAuditLog({ type: "sales_invoices", items: true }, 0, 250);
    expect(flat.rows.some((r) => r.parent_table === "sales_invoices" && !!r.parent_label && !!r.record_label)).toBe(true);
  });

  it("is closed to everyone without the permission", async () => {
    actAs("branch");
    expect((await getAuditLog({}, 0, 1)).total).toBeGreaterThan(0);   // Branch Admins may read it (083)
    actAs("sales");
    const r = await loadAuditLog({});
    expect("error" in r && r.error).toMatch(/permission/);
    actAs("admin");
  });

  it("has no entry that could not be recorded in full", async () => {
    const { count, error } = await admin.from("audit_logs").select("id", { count: "exact", head: true }).like("reason", "Details could not be recorded%");
    expect(error).toBeNull();
    expect(count).toBe(0);
  });
});
