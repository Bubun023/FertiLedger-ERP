/** Migration 104: the Farmers list page by page and its export, through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { exportFarmers, findFarmers, getFarmerList, getFarmers, getKycRights, setKycSettings } from "@/actions/farmers";

const N = 53;
const first = `Pager${tag}%_`;
beforeAll(async () => {
  for (const u of ["viewer", "sales", "admin"] as const) await signInAs(u);
  actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const base = { tenant_id: tid, organisation_id: org!.id };
  const { data: p, error: pe } = await admin.from("parties").insert({ ...base, name: `Linkshop ${tag}`, party_type: "CUSTOMER", is_customer: true, loa_applicable: false }).select("id").single();
  if (pe) throw new Error(pe.message);
  const { error } = await admin.from("farmers").insert(Array.from({ length: N }, (_, i) => ({
    ...base, first_name: first, last_name: String(i).padStart(2, "0"), farmer_code: `PG${tag}-${i}`, village: i < 3 ? "Hillside" : "Seaside", district: i < 3 ? `North ${tag}` : `South ${tag}`,
    is_active: i !== 52, farmer_type: i === 1 ? "LINKED" : "INDEPENDENT", linked_retailer_id: i === 1 ? p!.id : null }))); 
  if (error) throw new Error(error.message);
});

describe("farmers, page by page", () => {
  it("finds every farmer once, by name", async () => {
    const q = first.toUpperCase(), p1 = await getFarmerList({ q }), p2 = await getFarmerList({ q, page: "2" });
    expect([p1.total, p1.rows.length, p2.rows.length, p1.counts.NOT_COLLECTED]).toEqual([52, 50, 2, 52]);
    expect([...p1.rows, ...p2.rows].map((r) => Number(r.last_name))).toEqual(Array.from({ length: 52 }, (_, i) => i));
    expect((await getFarmerList({ q, page: "99" })).filters.page).toBe(2);
  });
  it("filters by district, KYC and archived, finds by several words", async () => {
    const r = await getFarmerList({ q: first, district: `North ${tag}` });
    expect([r.total, r.districts.includes(`South ${tag}`)]).toEqual([3, true]);
    expect((await getFarmerList({ q: `hillside ${first}` })).total).toBe(3);
    expect(await getFarmerList({ q: first, kyc: "verified" })).toMatchObject({ total: 0, rows: [], counts: { NOT_COLLECTED: 52 } });
    expect((await getFarmerList({ q: first, archived: "1" })).rows.map((x) => x.last_name)).toEqual(["52"]);
  });
  it("shows and finds the linked retailer", async () => {
    const r = await getFarmerList({ q: `linkshop ${tag}` });
    expect(r.rows).toMatchObject([{ last_name: "01", linked_retailer_ok: true }]);
    expect(r.rows[0].linked_retailer_name).toContain(`Linkshop ${tag}`);
  });
  it("the search box of a form: 20 at a time, active farmers only, last 4 digits of the phone", async () => {
    const r = await findFarmers(first);
    expect([r.total, r.rows.length]).toEqual([52, 20]);
    expect((await findFarmers(`${first} 51`)).rows).toMatchObject([{ name: `${first} 51`, village: "Seaside", phone: null }]);
    expect((await findFarmers(`PG${tag}-52`)).total).toBe(0);
    expect((await findFarmers()).rows.every((f) => !f.phone || f.phone.length === 4)).toBe(true);
  });
  it("a row is the same as in the full list", async () => {
    const full = new Map(((await getFarmers()) as unknown as { id: string }[]).map((f) => [f.id, f]));
    for (const r of (await getFarmerList()).rows) expect(r).toMatchObject(full.get(r.id)!);
  });
  it("a viewer and a sales user read it too", async () => {
    for (const u of ["viewer", "sales"] as const) { actAs(u); expect((await getFarmerList({ q: first })).total).toBe(52); }
    actAs("admin");
  });
  it("exports everything that matches, only when switched on, and logs it", async () => {
    const was = await getKycRights();
    try {
      expect(await setKycSettings(was.retention_years, false)).toMatchObject({ success: true });
      expect(await exportFarmers({ q: first }, "Yearly record for the office")).toMatchObject({ success: false });
      expect(await setKycSettings(was.retention_years, true)).toMatchObject({ success: true });
      const r = await exportFarmers({ q: first, page: "2" }, `Yearly record ${tag}`);
      expect(r.success && r.rows.length).toBe(52);
      const { data } = await admin.from("kyc_access_log").select("rows_affected:row_count").eq("purpose", `Yearly record ${tag}`);
      expect(data).toEqual([{ rows_affected: 52 }]);
    } finally { await setKycSettings(was.retention_years, was.bulk_export); }
  });
});
