/** The lists of farmer sales and credit notes, and the checklist line of unposted farmer sales, through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getReissueList } from "@/actions/fms";
import { getReturnExport, getReturnRegister } from "@/actions/sales-returns";
import { returnFilters } from "@/lib/sales-list";
import { getFarmerSales } from "@/actions/farmer-sales";
import { getCreditNotes, postCreditNote } from "@/actions/credit-notes";
import { getDailyChecklist } from "@/actions/daily-work";

const N = 53, who = `Sales pager ${tag}, 50%_off`;
let waitingBefore = 0;
const waiting = async () => (await getDailyChecklist()).find((c) => c.item === "DRAFT_FARMER_SALES")?.pending ?? 0;
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  waitingBefore = await waiting();
  const tid = await tenantId();
  const one = async (t: string) => (await admin.from(t).select("id").eq("tenant_id", tid).limit(1).single()).data!.id as string;
  const [org, loc, product, farmer, invoice] = await Promise.all(["organisations", "locations", "products", "farmers", "sales_invoices"].map(one));
  const rows = <T extends object>(f: (i: number, date: string) => T) => Array.from({ length: N }, (_, i) => ({ tenant_id: tid, organisation_id: org, ...f(i, i < 3 ? "2026-10-01" : "2026-11-01") }));
  const f = await admin.from("farmer_sales").insert(rows((i, d) => ({ sale_number: `FP${tag}/${String(i).padStart(2, "0")}`, sale_date: d, farmer_id: farmer, farmer_name: who,
    sale_at_location: loc, product_id: product, hsn_code: "3102", qty_sold: 1, unit_of_measure: "BAG", selling_price_per_unit: 10, net_amount: 10, status: "POS_PENDING" })));
  const c = await admin.from("credit_notes").insert(rows((i, d) => ({ credit_note_number: `CP${tag}/${String(i).padStart(2, "0")}`, credit_note_date: d, reason: "OTHER",
    original_invoice_id: invoice, customer_name: who, total_amount: 10, goods_returned: false, status: "DRAFT" })));
  const r = await admin.from("sales_return_requests").insert(rows((i, d) => ({ request_no: `RP${tag}/${String(i).padStart(2, "0")}`, request_date: d, original_invoice_id: invoice,
    reason_code: "OTHER", reason_detail: "Pager test", party_letter_ref: who, goods_delivered: true, status: i < 2 ? "REJECTED" : "SUBMITTED" })));
  if (f.error || c.error || r.error) throw new Error((f.error ?? c.error ?? r.error)!.message);
});

describe.each([["farmer sales", getFarmerSales, "POS_PENDING"], ["credit notes", getCreditNotes, "DRAFT"]] as const)("list of %s", (_, get, status) => {
  it("finds them by name, each on exactly one page", async () => {
    const p1 = await get({ q: who.toLowerCase() }), p2 = await get({ q: who, page: "2" });
    expect([p1.rows.length, p2.rows.length, p1.total, p1.counts[status]]).toEqual([50, 3, N, N]);
    expect(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size).toBe(N);
    expect((await get({ q: who, page: "99" })).filters.page).toBe(2);
  });
  it("filters by dates and status", async () => {
    expect((await get({ q: who, from: "2026-10-15" })).total).toBe(50);
    expect(await get({ q: who, status: "CANCELLED" })).toMatchObject({ rows: [], total: 0, counts: { [status]: N } });
  });
  it("a viewer reads it too", async () => { actAs("viewer"); expect((await get({ q: who })).total).toBe(N); actAs("admin"); });
});

it("farmer sales not posted yet: found under their button and counted on the daily checklist", async () => {
  expect((await getFarmerSales({ q: who, show: "waiting" })).total).toBe(N);
  expect((await getFarmerSales({ q: who, show: "unclaimed" })).total).toBe(0);
  expect((await waiting()) - waitingBefore).toBe(N);
});
it("a credit note that cannot be posted says so", async () => {
  const [row] = (await getCreditNotes({ q: who })).rows;
  const r = await postCreditNote(row.id);
  expect(r.success).toBeUndefined();
  expect(r.error).toBeTruthy();
});
it("cancel & reissue finds the oldest sale, on exactly one page", async () => {
  const p1 = await getReissueList({ q: who }), p2 = await getReissueList({ q: who, page: "2" });
  expect([p1.rows.length, p2.rows.length, p1.total, p1.filters.show, p1.counts.CANCELLABLE]).toEqual([50, 3, N, "ALL", N]);
  expect(await getReissueList({ q: who, show: "done" })).toMatchObject({ total: 0, filters: { show: "DONE" } });
  expect((await getReissueList({ q: `FP${tag}/00` })).rows).toHaveLength(1);
});
it("return requests: first what needs action; all, one status, dates and the export on request", async () => {
  const open = await getReturnRegister({ q: who });
  expect([open.total, open.rows.length, open.counts.EVERY, open.counts.REJECTED]).toEqual([N - 2, 50, N, 2]);
  expect((await getReturnRegister({ q: who, show: "every" })).total).toBe(N);
  expect((await getReturnRegister({ q: who, status: "rejected" })).total).toBe(2);
  expect((await getReturnRegister({ q: who, from: "2026-10-15" })).total).toBe(50);
  const all = await getReturnExport(returnFilters({ q: who, show: "every", page: "2" }));
  expect("rows" in all && new Set(all.rows.map((r) => r.request_id)).size).toBe(N);
  actAs("viewer"); expect((await getReturnRegister({ q: who })).total).toBe(N - 2); actAs("admin");
});
