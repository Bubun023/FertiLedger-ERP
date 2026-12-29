/** The voucher list: pages, counts, search and dates through the REAL server action. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, tenantId } from "@/test/int/helpers";
import { getJournalVouchers } from "@/actions/accounting";

const N = 53;       // one more than a page, and then some
let tid: string;
beforeAll(async () => {
  await signInAs("admin"); actAs("admin");
  tid = await tenantId();
  const { data: org } = await admin.from("organisations").select("id").eq("tenant_id", tid).limit(1).single();
  const { error } = await admin.from("journal_vouchers").insert(Array.from({ length: N }, (_, i) => ({
    tenant_id: tid, organisation_id: org!.id, voucher_no: `VL-${tag}-${String(i).padStart(2, "0")}`, voucher_type: "JOURNAL", status: "DRAFT",
    voucher_date: i < 3 ? "2026-05-01" : "2026-06-01", narration: i === 0 ? `Odd ${tag} 5%_off, "x"` : `Plain ${tag}`,
  })));
  if (error) throw new Error(error.message);
});

describe("voucher list", () => {
  it("every voucher is on exactly one page", async () => {
    const p1 = await getJournalVouchers({ q: `VL-${tag}` }), p2 = await getJournalVouchers({ q: `VL-${tag}`, page: "2" });
    expect([p1.rows.length, p2.rows.length, p1.total, p1.counts.DRAFT]).toEqual([50, 3, N, N]);
    expect(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size).toBe(N);
    expect(p2.rows.every((r) => r.voucher_date === "2026-05-01")).toBe(true);        // the oldest come last
    expect((await getJournalVouchers({ q: `VL-${tag}`, page: "99" })).filters.page).toBe(2);
  });
  it("filters by status and dates", async () => {
    expect((await getJournalVouchers({ q: tag, status: "POSTED" })).rows).toEqual([]);
    expect((await getJournalVouchers({ q: `VL-${tag}`, to: "2026-05-31" })).total).toBe(3);
    expect((await getJournalVouchers({ q: `VL-${tag}`, from: "2026-05-02" })).total).toBe(N - 3);
  });
  it("searches the narration, taking signs literally", async () => {
    expect((await getJournalVouchers({ q: `${tag} 5%_off, "x"` })).total).toBe(1);
    expect((await getJournalVouchers({ q: `Plain%${tag}` })).total).toBe(0);
  });
  it("adds up to all vouchers of the company", async () => {
    const { total, counts } = await getJournalVouchers();
    const { count } = await admin.from("journal_vouchers").select("id", { count: "exact", head: true }).eq("tenant_id", tid);
    expect(total).toBe(count);
    expect(counts.DRAFT + counts.POSTED + counts.CANCELLED).toBe(count);
  });
});
