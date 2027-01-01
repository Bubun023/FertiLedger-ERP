/**
 * Arithmetic of a purchase invoice as the supplier's bill is typed (migration 097). Pure functions, used by the form and by the
 * server action, so that the screen shows exactly what is saved.
 *
 *  - Discount: percent or rupees, taken off before GST or off the price with GST ("after tax"). A discount after tax lowers the value
 *    GST is charged on too (value = amount / (1 + rate)), as on a bill whose prices include GST.
 *  - Total: when the amount of an item is typed instead of its rate, the rate is worked out from it and the amount is kept to the paisa.
 *  - Round-off: per item and for the whole invoice, automatic (nearest rupee) or typed. It changes what is paid, never the GST.
 *  - Reverse charge: the bill carries no GST, so "after tax" means the same as "before tax".
 */
import { round2, splitGst, splitGstAmount, sumLines, type DocTotals, type LineResult } from "./gst";

export type DiscountType = "PERCENT" | "AMOUNT";
export type TaxBasis = "BEFORE_TAX" | "AFTER_TAX";
export type RoundMode = "NONE" | "AUTO" | "MANUAL";

/** Most that one round-off may change (a larger difference is a discount or a charge). */
export const ROUND_LIMIT = 10;

export interface PurchaseLineInput {
  qty: number;
  unitPrice: number;
  gstRate: number;
  isInterstate: boolean;
  isRcm?: boolean;
  discountType?: DiscountType;
  discountBasis?: TaxBasis;
  /** percent or rupees */
  discountValue?: number;
  /** amount of the item after discount, typed instead of the rate */
  enteredTotal?: number | null;
  totalBasis?: TaxBasis;
  roundMode?: RoundMode;
  /** typed round-off, used with MANUAL */
  roundOff?: number;
}

export interface PurchaseLineResult extends LineResult {
  /** rate before GST and discount (worked out when the total was typed) */
  unitPrice: number;
  roundOff: number;
  /** what the supplier is owed for the item, rounded off */
  payable: number;
  error: string | null;
}

const round4 = (n: number) => Math.round((n + Number.EPSILON) * 10000) / 10000;

/** What to add to reach the nearest rupee. */
export const autoRound = (n: number): number => round2(Math.round(round2(n)) - round2(n)) + 0;

export function computePurchaseLine(i: PurchaseLineInput): PurchaseLineResult {
  const type = i.discountType ?? "PERCENT", value = i.discountValue ?? 0;
  const factor = i.isRcm ? 1 : 1 + i.gstRate / 100;
  const afterTax = (b: TaxBasis | undefined) => b === "AFTER_TAX" && !i.isRcm;
  let error: string | null = null;
  let gross: number, taxable: number, gst: number | null = null, unitPrice = i.unitPrice;

  if (i.enteredTotal != null) {
    const inclusive = afterTax(i.totalBasis ?? "AFTER_TAX");
    taxable = inclusive ? round2(i.enteredTotal / factor) : round2(i.enteredTotal);
    if (inclusive) gst = round2(i.enteredTotal - taxable);
    if (type === "PERCENT") {
      if (value >= 100) { error = "the rate cannot be worked out with a discount of 100%"; gross = taxable; }
      else gross = round2(taxable / (1 - value / 100));
    } else if (afterTax(i.discountBasis)) {
      const paid = inclusive ? i.enteredTotal : taxable + round2((taxable * i.gstRate) / 100);
      gross = value ? round2((paid + value) / factor) : taxable;
    } else gross = round2(taxable + value);
    unitPrice = i.qty > 0 ? round4(gross / i.qty) : 0;
  } else {
    gross = round2(i.qty * i.unitPrice);
    if (value && afterTax(i.discountBasis)) {
      const full = round2(gross * factor);
      const paid = round2(full - (type === "PERCENT" ? round2((full * value) / 100) : value));
      taxable = round2(paid / factor);
      gst = round2(paid - taxable);
    } else taxable = round2(gross - (type === "PERCENT" ? round2((gross * value) / 100) : value));
  }
  if (taxable < 0) error = "the discount is more than the price";

  const split = gst === null ? splitGst(taxable, i.gstRate, i.isInterstate) : splitGstAmount(gst, i.gstRate, i.isInterstate);
  const withGst = round2(taxable + split.cgst + split.sgst + split.igst);
  const base = i.isRcm ? taxable : withGst;
  const mode = i.roundMode ?? "NONE";
  const roundOff = mode === "AUTO" ? autoRound(base) : mode === "MANUAL" ? round2(i.roundOff ?? 0) : 0;
  if (Math.abs(roundOff) > ROUND_LIMIT) error = `round-off can be at most Rs ${ROUND_LIMIT}`;
  return {
    gross, taxable, discount: round2(gross - taxable), ...split,
    lineTotal: round2(withGst + roundOff), unitPrice, roundOff, payable: round2(base + roundOff), error,
  };
}

export interface PurchaseTotals extends DocTotals {
  gst: number;
  /** round-offs of the items */
  lineRound: number;
  /** round-off of the whole invoice */
  invoiceRound: number;
  /** both together = purchase_invoices.round_off */
  roundOff: number;
  net: number;
  error: string | null;
}

export function purchaseTotals(lines: ReadonlyArray<PurchaseLineResult>, o: { otherCharges: number; isRcm: boolean; roundMode: RoundMode; roundOff: number }): PurchaseTotals {
  const t = sumLines(lines);
  const gst = round2(t.cgst + t.sgst + t.igst);
  const lineRound = round2(lines.reduce((s, l) => s + l.roundOff, 0));
  const before = round2(t.taxable + (o.isRcm ? 0 : gst) + o.otherCharges + lineRound);
  const invoiceRound = o.roundMode === "AUTO" ? autoRound(before) : o.roundMode === "MANUAL" ? round2(o.roundOff) : 0;
  const bad = lines.findIndex((l) => l.error);
  const error = bad >= 0 ? `Item ${bad + 1}: ${lines[bad].error}.`
    : Math.abs(invoiceRound) > ROUND_LIMIT ? `Round-off can be at most Rs ${ROUND_LIMIT}. Use Other Charges or a discount for more.` : null;
  return { ...t, gst, lineRound, invoiceRound, roundOff: round2(lineRound + invoiceRound), net: round2(before + invoiceRound), error };
}

// ─── Due date ─────────────────────────────────────────────────
const DAY = 86400000;
export const MAX_TERMS_DAYS = 365;
const at = (iso: string) => (/^\d{4}-\d{2}-\d{2}$/.test(iso) ? Date.parse(`${iso}T00:00:00Z`) : NaN);

/** "2027-01-01" + 30 = "2027-01-31"; "" when the date is not complete. */
export function addDays(iso: string, days: number): string {
  const t = at(iso) + days * DAY;
  return Number.isFinite(t) ? new Date(t).toISOString().slice(0, 10) : "";
}

/** Days from one date to another, or null when one of them is not complete. */
export function daysBetween(from: string, to: string): number | null {
  const d = (at(to) - at(from)) / DAY;
  return Number.isFinite(d) ? Math.round(d) : null;
}
