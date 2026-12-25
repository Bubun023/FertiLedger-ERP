// Receipts, advances, unidentified money and the cheque diary (migration 077). Shared by the screens and actions.
export const PURPOSES = [
  { value: "INVOICE",      label: "Invoice payment",      series: "AR-C",  help: "Settles the party's invoices: the ones you choose, or the oldest first." },
  { value: "ADVANCE",      label: "Advance",              series: "AR-A",  help: "Stays on the party's account until you set it against an invoice." },
  { value: "UNIDENTIFIED", label: "Payer not known yet",  series: "AR-UN", help: "Money seen in the bank with no known payer. Kept aside until you find out who paid." },
] as const;
export type ReceiptPurpose = (typeof PURPOSES)[number]["value"];
export const purposeLabel = (p: string) => PURPOSES.find((x) => x.value === p)?.label ?? p;

export const isChequeMode = (mode: string) => mode === "CHEQUE" || mode === "DD";

export type ChequeStatus = "RECEIVED" | "DEPOSITED" | "CLEARED" | "BOUNCED" | "GIVEN_BACK";
export const CHEQUE_LABEL: Record<ChequeStatus, string> = {
  RECEIVED: "In hand", DEPOSITED: "Deposited", CLEARED: "Cleared", BOUNCED: "Bounced", GIVEN_BACK: "Given back",
};

export const CHEQUE_TABS = ["hand", "deposited", "cleared", "returned"] as const;
export type ChequeTab = (typeof CHEQUE_TABS)[number];

export const dmy = (iso: string) => iso.slice(0, 10).split("-").reverse().join("-");
const days = (from: string, to: string) => Math.round((Date.parse(`${to.slice(0, 10)}T00:00:00Z`) - Date.parse(`${from.slice(0, 10)}T00:00:00Z`)) / 864e5);

/** What to do with a cheque today, in words, and how pressing it is. */
export function chequeNote(c: { status: ChequeStatus; cheque_date: string; valid_until: string; deposit_date: string | null }, today: string):
  { text: string; tone: "plain" | "warn" | "bad" } {
  if (c.status === "RECEIVED") {
    if (c.cheque_date > today) return { text: `Post-dated: deposit from ${dmy(c.cheque_date)}`, tone: "plain" };
    const left = days(today, c.valid_until);
    if (left < 0) return { text: `Expired on ${dmy(c.valid_until)}: ask for a new cheque`, tone: "bad" };
    if (left <= 15) return { text: `Deposit now: expires in ${left} day${left === 1 ? "" : "s"}`, tone: "bad" };
    return { text: "Ready to deposit", tone: "warn" };
  }
  if (c.status === "DEPOSITED" && c.deposit_date) {
    const n = days(c.deposit_date, today);
    return { text: n <= 0 ? "Deposited today" : `Waiting ${n} day${n === 1 ? "" : "s"} for the bank`, tone: n > 3 ? "bad" : "plain" };
  }
  return { text: "", tone: "plain" };
}

/** Amount of a posted receipt not yet set against an invoice; a bounced cheque brought no money. */
export function unusedAmount(r: { amount: number; status: string; party_id: string | null; allocated: number; cheque_status: ChequeStatus | null }): number {
  if (r.status !== "POSTED" || !r.party_id || r.cheque_status === "BOUNCED" || r.cheque_status === "GIVEN_BACK") return 0;
  return Math.max(0, Math.round((r.amount - r.allocated) * 100) / 100);
}
