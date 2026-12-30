/** The lists of purchase invoices and orders, and the search of the invoice picker, through the REAL server actions. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getPurchaseInvoices } from "@/actions/purchase-invoices";
import { getPurchaseOrders } from "@/actions/purchase-orders";
import { getReturnableInvoices } from "@/actions/sales-returns";

const N = 53;
const party = `Purchase pager ${tag}, 50%_off`;
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data: loc } = await admin.from("locations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data: p, error: pe } = await admin.from("parties").insert({ tenant_id: tid, organisation_id: org!.id, name: party, party_type: "SUPPLIER", is_supplier: true }).select("id").single();
  if (pe) throw new Error(pe.message);
  const rows = <T extends object>(f: (i: number, date: string) => T) => Array.from({ length: N }, (_, i) =>
    ({ tenant_id: tid, organisation_id: org!.id, supplier_id: p!.id, ...f(i, i < 3 ? "2026-10-01" : "2026-11-01") }));
  const o = await admin.from("purchase_orders").insert(rows((i, d) => ({ po_number: `PP${tag}/${String(i).padStart(2, "0")}`, po_date: d, total_amount: 10 })));
  const b = await admin.from("purchase_invoices").insert(rows((i, d) => ({ invoice_number: `PB${tag}/${String(i).padStart(2, "0")}`, invoice_date: d, net_payable: 10,
    received_at_location: loc!.id, supplier_invoice_no: `SB${tag}${i}`, due_date: "2026-11-02" })));
  if (o.error || b.error) throw new Error((o.error ?? b.error)!.message);
});

describe.each([["invoices", getPurchaseInvoices], ["orders", getPurchaseOrders]] as const)("list of purchase %s", (_, get) => {
  it("finds the supplier's entries, each on exactly one page", async () => {
    const p1 = await get({ q: party.toLowerCase() }), p2 = await get({ q: party, page: "2" });
    expect([p1.rows.length, p2.rows.length, p1.total, p1.counts.DRAFT]).toEqual([50, 3, N, N]);
    expect(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size).toBe(N);
    expect((await get({ q: party, page: "99" })).filters.page).toBe(2);
  });
  it("filters by dates and status", async () => {
    expect((await get({ q: party, from: "2026-10-15" })).total).toBe(50);
    expect(await get({ q: party, status: "CANCELLED" })).toMatchObject({ rows: [], total: 0, counts: { DRAFT: N } });
  });
  it("a viewer reads it too", async () => { actAs("viewer"); expect((await get({ q: party })).total).toBe(N); actAs("admin"); });
});

it("a purchase invoice is found by the supplier's bill number; a draft owes nothing yet", async () => {
  expect((await getPurchaseInvoices({ q: `sb${tag}7` })).rows).toMatchObject([{ status: "DRAFT", outstanding: 0, overdue: false }]);
});
it("the invoice picker finds the oldest posted invoice, and only posted ones", async () => {
  const tid = await tenantId();
  const { data } = await admin.from("sales_invoices").select("id, invoice_number").eq("tenant_id", tid).eq("status", "POSTED").eq("is_active", true).order("invoice_date").order("created_at").limit(1).single();
  expect((await getReturnableInvoices(data!.invoice_number)).some((i) => i.id === data!.id)).toBe(true);
  const { data: draft } = await admin.from("sales_invoices").select("id, invoice_number").eq("tenant_id", tid).eq("status", "DRAFT").limit(1).single();
  expect((await getReturnableInvoices(draft!.invoice_number)).some((i) => i.id === draft!.id)).toBe(false);
  expect((await getReturnableInvoices()).length).toBeLessThanOrEqual(100);
});
