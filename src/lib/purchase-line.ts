/**
 * Arithmetic of a purchase invoice as the supplier's bill is typed (migration 097). Pure functions, used by the form and by the
 * server action, so that the screen shows exactly what is saved.
 *
 *  - Discount: percent or rupees, always taken off the price before GST is applied (client's rule of 2027-01-01).
 *  - GST: CGST and SGST are rounded each on its own (2.5% + 2.5%), as on the companies' bills, so both are always equal.
 *  - Total: when the amount of an item is typed instead of its rate, the rate is worked out from it and the amount is kept to the paisa.
 *  - Round-off: per item and for the whole invoice, automatic (nearest rupee) or typed. It changes what is paid, never the GST.
 *  - Reverse charge: the bill carries no GST, so a total "with GST" means the same as one before GST.
 */
import { round2, splitGst, splitGstAmount, sumLines, type DocTotals, type GstSplit, type LineResult } from "./gst";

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

/** GST of a purchase: each half rounded by itself (a supplier's bill shows 28,965.48 + 28,965.48, not .48 + .47). */
export function purchaseGst(taxable: number, gstRate: number, isInterstate: boolean): GstSplit {
  if (isInterstate) return splitGst(taxable, gstRate, true);
  const half = round2((taxable * gstRate) / 200);
  return { cgst: half, cgstRate: gstRate / 2, sgst: half, sgstRate: gstRate / 2, igst: 0, igstRate: 0 };
}

/** Value and GST inside a total with GST: a value whose GST gives exactly this total, if there is one within a paisa. */
function outOfTotal(total: number, gstRate: number, isInterstate: boolean): { taxable: number; split: GstSplit } {
  const about = round2(total / (1 + gstRate / 100));
  for (const d of [0, -0.01, 0.01]) {
    const taxable = round2(about + d), split = purchaseGst(taxable, gstRate, isInterstate);
    if (taxable >= 0 && round2(taxable + split.cgst + split.sgst + split.igst) === round2(total)) return { taxable, split };
  }
  return { taxable: about, split: splitGstAmount(round2(total - about), gstRate, isInterstate) };
}

/** What to add to reach the nearest rupee. */
export const autoRound = (n: number): number => round2(Math.round(round2(n)) - round2(n)) + 0;

export function computePurchaseLine(i: PurchaseLineInput): PurchaseLineResult {
  const type = i.discountType ?? "PERCENT", value = i.discountValue ?? 0;
  let error: string | null = null;
  let gross: number, taxable: number, inside: GstSplit | null = null, unitPrice = i.unitPrice;

  if (i.enteredTotal != null) {
    const inclusive = (i.totalBasis ?? "AFTER_TAX") === "AFTER_TAX" && !i.isRcm;
    if (inclusive) ({ taxable, split: inside } = outOfTotal(i.enteredTotal, i.gstRate, i.isInterstate));
    else taxable = round2(i.enteredTotal);
    if (type === "PERCENT") {
      if (value >= 100) { error = "the rate cannot be worked out with a discount of 100%"; gross = taxable; }
      else gross = round2(taxable / (1 - value / 100));
    } else gross = round2(taxable + value);
    unitPrice = i.qty > 0 ? round4(gross / i.qty) : 0;
  } else {
    gross = round2(i.qty * i.unitPrice);
    taxable = round2(gross - (type === "PERCENT" ? round2((gross * value) / 100) : value));
  }
  if (taxable < 0) error = "the discount is more than the price";

  const split = inside ?? purchaseGst(taxable, i.gstRate, i.isInterstate);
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
