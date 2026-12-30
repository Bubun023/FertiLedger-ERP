/** The lists of sales orders and quotations: pages, counts, totals and search through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getOrderNumber, getQuotations, getSalesOrders } from "@/actions/sales-orders";

const N = 53;
const party = `Order pager ${tag}, 50%_off`;
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data: p, error: pe } = await admin.from("parties").insert({ tenant_id: tid, organisation_id: org!.id, name: party, party_type: "CUSTOMER", is_customer: true }).select("id").single();
  if (pe) throw new Error(pe.message);
  const rows = <T extends object>(f: (i: number, date: string) => T) => Array.from({ length: N }, (_, i) =>
    ({ tenant_id: tid, organisation_id: org!.id, customer_id: p!.id, total_amount: 10, ...f(i, i < 3 ? "2026-10-01" : "2026-11-01") }));
  const o = await admin.from("sales_orders").insert(rows((i, d) => ({ order_number: `PO${tag}/${String(i).padStart(2, "0")}`, order_date: d })));
  const q = await admin.from("sales_quotations").insert(rows((i, d) => ({ quotation_number: `PQ${tag}/${String(i).padStart(2, "0")}`, quotation_date: d, valid_until: i < 3 ? "2026-10-05" : null })));
  if (o.error || q.error) throw new Error((o.error ?? q.error)!.message);
});

describe.each([["orders", getSalesOrders], ["quotations", getQuotations]] as const)("list of %s", (_, get) => {
  it("finds the customer's entries, each on exactly one page", async () => {
    const p1 = await get({ q: party.toLowerCase() }), p2 = await get({ q: party, page: "2" });
    expect([p1.rows.length, p2.rows.length, p1.total, p1.counts.DRAFT, p1.totals.value]).toEqual([50, 3, N, N, N * 10]);
    expect(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size).toBe(N);
    expect((await get({ q: party, page: "99" })).filters.page).toBe(2);
  });
  it("filters by dates and status", async () => {
    expect((await get({ q: party, from: "2026-10-15" })).total).toBe(50);
    expect(await get({ q: party, status: "CANCELLED" })).toMatchObject({ rows: [], total: 0, counts: { DRAFT: N } });
  });
  it("a viewer reads it too", async () => { actAs("viewer"); expect((await get({ q: party })).total).toBe(N); actAs("admin"); });
});

it("quotations whose validity is over", async () => { expect((await getQuotations({ q: party, show: "lapsed" })).total).toBe(3); });
it("an order opened by a link is found by its number", async () => {
  const { id, order_number, lines } = (await getSalesOrders({ q: `po${tag}/07` })).rows[0];
  expect([await getOrderNumber(id), lines]).toEqual([order_number, []]);
  expect(await getOrderNumber("nonsense")).toBeNull();
});
