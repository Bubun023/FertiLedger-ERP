/** Migration 105: the customer search box of a form, through the REAL server actions. */
import { beforeAll, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { findCustomers, getPartiesById } from "@/actions/party-search";

const name = `Findme ${tag}%_`;
let ids: string[];
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data, error } = await admin.from("parties").insert(Array.from({ length: 24 }, (_, i) => ({
    tenant_id: tid, organisation_id: org!.id, name: `${name} ${String(i).padStart(2, "0")}`, party_type: i === 23 ? "SUPPLIER" : "CUSTOMER", is_customer: i !== 23, is_supplier: i === 23,
    addr_village: "Wadgaon", district: `D${tag}`, credit_days: 21, state_code: "27", is_active: i !== 22 }))).select("id, name");
  if (error) throw new Error(error.message);
  ids = data!.sort((a, b) => a.name.localeCompare(b.name)).map((p) => p.id);
});

it("20 at a time, active customers only", async () => {
  const r = await findCustomers(`wadgaon ${name.toUpperCase()}`);
  expect([r.total, r.rows.length]).toEqual([22, 20]);
  expect((await findCustomers(`${name} 03`)).rows).toMatchObject([{ id: ids[3], district: `D${tag}`, credit_days: 21, state_code: "27", approval: "APPROVED", is_active: true }]);
  for (const n of ["22", "23"]) expect((await findCustomers(`${name} ${n}`)).total).toBe(0);
});
it("by id: archived ones too, nonsense ignored", async () => {
  expect((await getPartiesById([ids[22], ids[3], ids[3], "x"])).map((p) => [p.id, p.is_active])).toEqual([[ids[3], true], [ids[22], false]]);
  expect(await getPartiesById([])).toEqual([]);
});
it("a viewer finds them too", async () => { actAs("viewer"); expect((await findCustomers(name)).total).toBe(22); actAs("admin"); });
