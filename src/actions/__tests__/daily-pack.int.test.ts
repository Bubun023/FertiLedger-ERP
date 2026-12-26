/** The daily pack agrees with the registers and the ledger it is built from. */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tenantId } from "@/test/int/helpers";
import { getDailyPack } from "@/actions/daily-pack";
import { getDayBook } from "@/actions/reports";
import { sumOf } from "@/lib/daily-pack";
import { istToday } from "@/lib/daily-work";

let days: string[] = [], org = "";
beforeAll(async () => {
  for (const u of ["admin", "viewer"] as const) await signInAs(u);
  org = (await admin.from("organisations").select("id").eq("tenant_id", await tenantId()).limit(1).single()).data!.id;
  const { data } = await admin.from("journal_vouchers").select("voucher_date").eq("tenant_id", await tenantId()).eq("status", "POSTED")
    .lte("voucher_date", istToday()).order("voucher_date", { ascending: false }).limit(1000);
  days = Array.from(new Set((data ?? []).map((d) => d.voucher_date as string))).slice(0, 4);
});

describe("daily pack", () => {
  it("agrees with the day book, the GST registers and the balances on the last busy days", async () => {
    actAs("admin");
    expect(days.length).toBeGreaterThan(0);
    for (const day of days) {
      const p = await getDailyPack(day);
      expect(p.date).toBe(day);
      const book = await getDayBook({ fromDate: day, toDate: day });
      expect(book.length).toBeLessThan(1000);
      const count = (...t: string[]) => book.filter((b) => t.includes(b.doc_type)).length;
      expect(p.sales.filter((s) => !s.type.startsWith("Farmer")).length, `${day} sales`).toBe(count("SALE_INVOICE", "CREDIT_NOTE"));
      expect(p.purchases.filter((s) => s.type !== "Supplier credit note").length, `${day} purchases`).toBe(count("PURCHASE_INVOICE", "DEBIT_NOTE"));
      expect(p.money.length, `${day} money`).toBe(count("RECEIPT", "PAYMENT"));
      expect(p.others.length, `${day} others`).toBe(count("JOURNAL", "SYSTEM"));
      const { data: gst, error } = await admin.from("vw_gst_sales_register").select("net_receivable").eq("organisation_id", org).eq("invoice_date", day);
      expect(error).toBeNull();
      expect(sumOf(p.sales, (s) => s.total), `${day} sales value`).toBeCloseTo((gst ?? []).reduce((a, r) => a + Number(r.net_receivable), 0), 2);
      for (const c of p.cash) expect(c.opening + c.in - c.out, `${day} ${c.code}`).toBeCloseTo(c.closing, 2);
    }
  }, 60_000);
  it("a viewer can print it; a wrong or future date means today", async () => {
    actAs("viewer");
    expect((await getDailyPack("2099-01-01")).date).toBe(istToday());
  });
});
