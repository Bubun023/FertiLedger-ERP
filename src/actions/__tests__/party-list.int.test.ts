/** Migration 103: the Parties list page by page, and the light list for pickers, through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { approveParties, getParties, getPartyList, getPartyNames } from "@/actions/parties";

const N = 53;
const name = `Pager Agro ${tag}, 50%_off`;
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data, error } = await admin.from("parties").insert(Array.from({ length: N }, (_, i) => ({
    tenant_id: tid, organisation_id: org!.id, name: `${name} ${String(i).padStart(2, "0")}`, party_type: "CUSTOMER", is_customer: true, loa_applicable: false,
    district: i < 3 ? `North ${tag}` : `South ${tag}`, sub_division: i < 3 ? "Hill" : "Sea", is_active: i !== 52 }))).select("id, name");
  if (error) throw new Error(error.message);
  const ids = data!.filter((p) => /0[0-4]$/.test(p.name)).map((p) => p.id);
  const u = await admin.from("parties").update({ approval_status: "PENDING" }).in("id", ids);
  if (u.error) throw new Error(u.error.message);
});

describe("parties, page by page", () => {
  it("finds every party once, by name", async () => {
    const q = name.toLowerCase(), p1 = await getPartyList({ q }), p2 = await getPartyList({ q, page: "2" });
    expect([p1.total, p1.rows.length, p2.rows.length, p1.counts.PENDING, p1.counts.APPROVED]).toEqual([52, 50, 2, 5, 47]);
    const names = [...p1.rows, ...p2.rows].map((r) => r.name);
    expect(new Set(names).size).toBe(52);
    expect(names).toEqual([...names].sort());
    expect((await getPartyList({ q, page: "99" })).filters.page).toBe(2);
  });
  it("filters by area, approval and archived", async () => {
    const r = await getPartyList({ q: name, district: `North ${tag}`, approval: "pending" });
    expect([r.total, r.waiting.length, r.rows[0].issues.length > 0]).toEqual([3, 3, true]);
    expect(r.areas).toContainEqual([`South ${tag}`, "Sea"]);
    expect((await getPartyList({ q: `sea pager ${tag}` })).total).toBe(49);
    expect((await getPartyList({ q: name, archived: "1" })).rows.map((x) => x.name)).toEqual([`${name} 52`]);
    expect((await getPartyList({ q: name })).waiting).toEqual([]);
  });
  it("a row is the same as in the full list", async () => {
    const full = new Map((await getParties()).map((p) => [p.id, p]));
    const loa = (await getPartyList({ q: "F" })).rows.filter((r) => r.loas.length);
    for (const r of [...(await getPartyList({ approval: "pending" })).rows, ...loa]) {
      const { loas, issues, ...want } = full.get(r.id)!;
      expect(r).toMatchObject(want);
      expect([...r.issues].sort()).toEqual([...issues].sort());
      const key = (l: typeof loas) => l.map((x) => ({ ...x })).sort((a, b) => a.licence_number.localeCompare(b.licence_number));
      expect(key(r.loas)).toMatchObject(key(loas));
    }
  });
  it("approves everything that matches, those with something missing only with a note", async () => {
    const { waiting } = await getPartyList({ q: name, approval: "pending" });
    expect(waiting.length).toBe(5);
    expect(await approveParties(waiting, "")).toMatchObject({ success: true, approved: 0 });
    expect(await approveParties(waiting, "Checked by phone today")).toMatchObject({ success: true, approved: 5, skipped: [] });
    expect((await getPartyList({ q: name, approval: "pending" })).total).toBe(0);
  });
  it("a viewer reads both lists; the light one has active parties only", async () => {
    actAs("viewer");
    expect((await getPartyList({ q: name })).total).toBe(52);
    expect((await getPartyNames()).filter((p) => p.name.startsWith(name)).length).toBe(52);
    actAs("admin");
  });
});
