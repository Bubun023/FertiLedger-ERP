// Shared by the debit-note action and screen (a "use server" file may only export async functions).
import { computePurchaseLine, type PurchaseLineResult } from "./purchase-line";

export const DEBIT_NOTE_TYPES = ["QUALITY", "EXCESS", "WRONG_GOODS", "DAMAGED", "EXPIRED", "RATE_DIFFERENCE", "OTHER"] as const;
export type DebitNoteType = (typeof DEBIT_NOTE_TYPES)[number];

export const DEBIT_NOTE_TYPE_LABEL: Record<DebitNoteType, string> = {
  QUALITY: "Quality / not as ordered",
  EXCESS: "Excess supplied",
  WRONG_GOODS: "Wrong goods",
  DAMAGED: "Damaged in transit",
  EXPIRED: "Expired / short expiry",
  RATE_DIFFERENCE: "Rate difference (no goods)",
  OTHER: "Other",
};

type Bought = { bought_qty: number; returned_qty: number; debited_value: number; taxable_amount: number; gst_rate: number };

/** What one unit really cost on the bill: after the discount, spread over paid and free units, before GST. */
export const netRate = (l: { bought_qty: number; taxable_amount: number }) => (l.bought_qty > 0 ? Number((l.taxable_amount / l.bought_qty).toFixed(4)) : 0);

/**
 * Value and GST of a debit note line. When all that is left goes back at the bill's rate, the value is exactly what is left of the
 * bill's line: the rate has only 4 decimals, so 580 bags x rate could be some paise more or less than was billed.
 */
export function debitLine(l: Bought, qty: number, unitPrice: number, goods: boolean, isInterstate: boolean): PurchaseLineResult {
  const c = computePurchaseLine({ qty, unitPrice, gstRate: l.gst_rate, isInterstate });
  const rest = Number((l.taxable_amount - l.debited_value).toFixed(2));
  if (!goods || unitPrice !== netRate(l) || qty !== l.bought_qty - l.returned_qty || rest <= 0 || Math.abs(rest - c.taxable) > 0.05 + qty * 0.0001) return c;
  return computePurchaseLine({ qty, unitPrice: 0, gstRate: l.gst_rate, isInterstate, enteredTotal: rest, totalBasis: "BEFORE_TAX" });
}
