import { describe, expect, it } from "vitest";
import { chequeNote, isChequeMode, unusedAmount } from "@/lib/receipts";

const c = { status: "RECEIVED" as const, cheque_date: "2026-12-01", valid_until: "2027-03-01", deposit_date: null };

describe("cheque diary notes", () => {
  it("tells what to do with a cheque in hand", () => {
    expect(chequeNote(c, "2026-11-30")).toEqual({ text: "Post-dated: deposit from 01-12-2026", tone: "plain" });
    expect(chequeNote(c, "2026-12-01").text).toBe("Ready to deposit");
    expect(chequeNote(c, "2027-02-28")).toEqual({ text: "Deposit now: expires in 1 day", tone: "bad" });
    expect(chequeNote(c, "2027-03-02").text).toBe("Expired on 01-03-2027: ask for a new cheque");
  });
  it("counts the days with the bank", () => {
    const d = { ...c, status: "DEPOSITED" as const, deposit_date: "2026-12-10" };
    expect(chequeNote(d, "2026-12-10").text).toBe("Deposited today");
    expect(chequeNote(d, "2026-12-14")).toEqual({ text: "Waiting 4 days for the bank", tone: "bad" });
    expect(chequeNote({ ...c, status: "CLEARED" }, "2026-12-14").text).toBe("");
  });
});

describe("unused amount", () => {
  const r = { amount: 100.1, status: "POSTED", party_id: "p", allocated: 30.05, cheque_status: null };
  it("is what is left of a posted receipt", () => expect(unusedAmount(r)).toBe(70.05));
  it("is nothing for drafts, unknown payers and bounced cheques", () => {
    expect([unusedAmount({ ...r, status: "DRAFT" }), unusedAmount({ ...r, party_id: null }), unusedAmount({ ...r, cheque_status: "BOUNCED" })]).toEqual([0, 0, 0]);
  });
  it("knows cheque modes", () => expect([isChequeMode("DD"), isChequeMode("UPI")]).toEqual([true, false]));
});
