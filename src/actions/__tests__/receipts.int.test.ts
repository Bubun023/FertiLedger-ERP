/** The list of receipts and payments: pages, counts, totals and search through the REAL server action. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getPaymentReceipts } from "@/actions/accounting";

const N = 53;
const party = `Pager ${tag}, 50%_off`;
beforeAll(async () => {
  await signInAs("viewer"); await signInAs("admin"); actAs("admin");
  const tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { data: p, error: pe } = await admin.from("parties").insert({ tenant_id: tid, organisation_id: org!.id, name: party, party_type: "CUSTOMER", is_customer: true }).select("id").single();
  if (pe) throw new Error(pe.message);
  const { error } = await admin.from("payment_receipts").insert(Array.from({ length: N }, (_, i) => ({
    tenant_id: tid, organisation_id: org!.id, receipt_type: i < 3 ? "PAYMENT" : "RECEIPT", receipt_purpose: "INVOICE", party_id: p!.id, payment_mode: "NEFT",
    amount: 10, utr_no: `U${tag}${String(i).padStart(2, "0")}`, receipt_date: i < 3 ? "2026-10-01" : "2026-11-01",
  })));
  if (error) throw new Error(error.message);
});

describe("receipt list", () => {
  it("finds the party's entries, each on exactly one page", async () => {
    const p1 = await getPaymentReceipts({ q: party.toLowerCase() }), p2 = await getPaymentReceipts({ q: party, page: "2" });
    expect([p1.rows.length, p2.rows.length, p1.total, p1.counts.DRAFT, p1.counts.POSTED]).toEqual([50, 3, N, N, 0]);
    expect(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size).toBe(N);
    expect(p2.rows.every((r) => r.receipt_date === "2026-10-01")).toBe(true);
    expect((await getPaymentReceipts({ q: party, page: "99" })).filters.page).toBe(2);
    expect(p1.totals).toEqual({ received: 0, uncleared: 0, paid: 0 });       // drafts are no money yet
  });
  it("filters by type, dates, status and reference", async () => {
    expect((await getPaymentReceipts({ q: party, type: "payment" })).total).toBe(3);
    expect((await getPaymentReceipts({ q: party, from: "2026-10-15" })).total).toBe(50);
    expect((await getPaymentReceipts({ q: party, status: "POSTED" }))).toMatchObject({ rows: [], total: 0, counts: { DRAFT: N } });
    expect((await getPaymentReceipts({ q: `u${tag}07` })).rows.map((r) => [r.party_name?.includes(`${tag}`.toUpperCase()) || r.party_name?.includes(tag), Number(r.amount)])).toEqual([[true, 10]]);
  });
  it("a viewer reads it too", async () => { actAs("viewer"); expect((await getPaymentReceipts({ q: party })).total).toBe(N); actAs("admin"); });
});
