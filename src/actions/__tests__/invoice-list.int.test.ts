/** The list of tax invoices: pages, counts, totals and search through the REAL server action. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getSalesInvoices } from "@/actions/sales-invoices";

const N = 53;
const party = `Invoice pager ${tag}, 50%_off`;
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data: loc } = await admin.from("locations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data: p, error: pe } = await admin.from("parties").insert({ tenant_id: tid, organisation_id: org!.id, name: party, party_type: "CUSTOMER", is_customer: true }).select("id").single();
  if (pe) throw new Error(pe.message);
  const { error } = await admin.from("sales_invoices").insert(Array.from({ length: N }, (_, i) => ({
    tenant_id: tid, organisation_id: org!.id, invoice_number: `PG${tag}/${String(i).padStart(2, "0")}`, customer_id: p!.id, from_location: loc!.id,
    invoice_type: i < 3 ? "B2B" : "B2C_SMALL", sale_type: "CREDIT", net_receivable: 10, taxable_amount: 10, is_counter_memo: i === 5,
    invoice_date: i < 3 ? "2026-10-01" : "2026-11-01", due_date: "2026-11-02",
  })));
  if (error) throw new Error(error.message);
});

describe("invoice list", () => {
  it("finds the customer's invoices, each on exactly one page", async () => {
    const p1 = await getSalesInvoices({ q: party.toLowerCase() }), p2 = await getSalesInvoices({ q: party, page: "2" });
    expect([p1.rows.length, p2.rows.length, p1.total, p1.counts.DRAFT, p1.counts.POSTED]).toEqual([50, 3, N, N, 0]);
    expect(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size).toBe(N);
    expect(p2.rows.every((r) => r.invoice_date === "2026-10-01")).toBe(true);
    expect((await getSalesInvoices({ q: party, page: "99" })).filters.page).toBe(2);
    expect(p1.totals).toEqual({ posted: 0, outstanding: 0, overdue: 0 });       // drafts are no sales yet
  });
  it("filters by type, dates, status, counter memos and number", async () => {
    expect((await getSalesInvoices({ q: party, type: "b2b" })).total).toBe(3);
    expect((await getSalesInvoices({ q: party, from: "2026-10-15" })).total).toBe(50);
    expect((await getSalesInvoices({ q: party, show: "counter" })).rows.map((r) => r.is_counter_memo)).toEqual([true]);
    expect(await getSalesInvoices({ q: party, status: "POSTED" })).toMatchObject({ rows: [], total: 0, counts: { DRAFT: N } });
    expect((await getSalesInvoices({ q: `pg${tag}/07` })).rows).toMatchObject([{ net_receivable: 10, status: "DRAFT", outstanding: 0, overdue: false }]);
  });
  it("a viewer reads it too", async () => { actAs("viewer"); expect((await getSalesInvoices({ q: party })).total).toBe(N); actAs("admin"); });
});
