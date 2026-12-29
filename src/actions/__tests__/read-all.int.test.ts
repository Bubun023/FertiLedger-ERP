/** Lists longer than the 1000 rows the API gives per request (the local stack cuts them like the hosted service). */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { createClient } from "@supabase/supabase-js";
import { API_URL, SERVICE_KEY, signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getFormLookups } from "@/actions/lookups";
import { getFarmers } from "@/actions/farmers";

const N = 1050;
const village = `Bulk ${tag}`;
beforeAll(async () => {
  await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const base = 6_000_000_000 + Math.floor(Math.random() * 900_000) * 1100;
  const { error } = await admin.from("farmers").insert(Array.from({ length: N }, (_, i) => ({
    tenant_id: tid, organisation_id: org!.id, farmer_code: `RA-${tag}-${i}`, first_name: "Same", last_name: "Name", phone: String(base + i), village,
  })));
  if (error) throw new Error(error.message);
});
afterAll(async () => { await admin.from("farmers").delete().eq("village", village); });

describe("more than 1000 rows", () => {
  it("the local API cuts an answer without an error, like the hosted one", async () => {
    const plain = createClient(API_URL, SERVICE_KEY, { auth: { persistSession: false } });
    const { data, error } = await plain.from("farmers").select("id").eq("village", village);
    expect(error).toBeNull(); expect(data).toHaveLength(1000);
  });
  it("lists and pickers hold every row once, although all names are the same", async () => {
    const list = ((await getFarmers()) as unknown as { id: string; village: string }[]).filter((f) => f.village === village);
    expect(new Set(list.map((f) => f.id)).size).toBe(N); expect(list).toHaveLength(N);
    const { farmers } = await getFormLookups(["farmers"]);
    expect(new Set(farmers.map((f) => f.id)).size).toBe(farmers.length);
    const { count } = await admin.from("farmers").select("id", { count: "exact", head: true }).eq("is_active", true).eq("tenant_id", await tenantId());
    expect(farmers).toHaveLength(count!);
  });
});
