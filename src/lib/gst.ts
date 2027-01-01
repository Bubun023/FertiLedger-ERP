/**
 * Shared invoice/GST arithmetic. Pure functions - no Supabase/Next imports,
 * so they are unit-testable.
 *
 * Rounding rule: every monetary figure is rounded to 2 decimals at LINE level,
 * and document totals are the sum of the ROUNDED line figures. This guarantees
 * header totals always equal the sum of the printed lines (required for GSTR-1
 * to tie out). For intrastate supply the total GST is rounded first, then
 * split so that CGST + SGST == total GST exactly (odd paise go to SGST).
 */

export function round2(n: number): number {
  return Math.round((n + Number.EPSILON) * 100) / 100;
}

export interface GstSplit {
  cgst: number; cgstRate: number;
  sgst: number; sgstRate: number;
  igst: number; igstRate: number;
}

export function splitGst(taxable: number, gstRate: number, isInterstate: boolean): GstSplit {
  return splitGstAmount(round2((taxable * gstRate) / 100), gstRate, isInterstate);
}

/** Splits a GST amount that is already known (e.g. taken out of a price with GST). */
export function splitGstAmount(total: number, gstRate: number, isInterstate: boolean): GstSplit {
  if (isInterstate) {
    return { cgst: 0, cgstRate: 0, sgst: 0, sgstRate: 0, igst: total, igstRate: gstRate };
  }
  const cgst = round2(total / 2);
  const sgst = round2(total - cgst);
  return { cgst, cgstRate: gstRate / 2, sgst, sgstRate: gstRate / 2, igst: 0, igstRate: 0 };
}

export interface LineInput {
  qty: number;
  unitPrice: number;
  discountPercent?: number;
  gstRate: number;
  isInterstate: boolean;
}

export interface LineResult extends GstSplit {
  gross: number;
  discount: number;
  taxable: number;
  lineTotal: number;
}

export function computeLine(i: LineInput): LineResult {
  const gross = round2(i.qty * i.unitPrice);
  const discount = round2((gross * (i.discountPercent ?? 0)) / 100);
  const taxable = round2(gross - discount);
  const g = splitGst(taxable, i.gstRate, i.isInterstate);
  return {
    gross, discount, taxable, ...g,
    lineTotal: round2(taxable + g.cgst + g.sgst + g.igst),
  };
}

export interface DocTotals {
  gross: number; discount: number; taxable: number;
  cgst: number; sgst: number; igst: number;
}

/** Sums already-rounded line results into document totals. */
export function sumLines(lines: ReadonlyArray<Pick<LineResult, "gross" | "discount" | "taxable" | "cgst" | "sgst" | "igst">>): DocTotals {
  const t: DocTotals = { gross: 0, discount: 0, taxable: 0, cgst: 0, sgst: 0, igst: 0 };
  for (const l of lines) {
    t.gross += l.gross; t.discount += l.discount; t.taxable += l.taxable;
    t.cgst += l.cgst; t.sgst += l.sgst; t.igst += l.igst;
  }
  return {
    gross: round2(t.gross), discount: round2(t.discount), taxable: round2(t.taxable),
    cgst: round2(t.cgst), sgst: round2(t.sgst), igst: round2(t.igst),
  };
}

/** Invoice value above which an inter-state sale to an unregistered buyer is B2C Large (Rs 1 lakh since 1 Aug 2024). */
export const B2CL_LIMIT = 100000;

/** B2B / B2C Large / B2C Small classification for GSTR-1 (B2CL: inter-state, unregistered, invoice value > Rs 1 lakh). */
export function resolveInvoiceType(
  customerGstin: string | null,
  isInterstate: boolean,
  netAmount: number
): "B2B" | "B2C_LARGE" | "B2C_SMALL" {
  if (customerGstin && customerGstin.length === 15) return "B2B";
  if (isInterstate && netAmount > B2CL_LIMIT) return "B2C_LARGE";
  return "B2C_SMALL";
}

// ─── Supply type (intra / inter-state) ─────────────────────────
const STATE_RE = /^\d{2}$/;

/** Two-digit state code at the start of a GSTIN, or null. */
export function stateFromGstin(gstin: string | null | undefined): string | null {
  const g = (gstin ?? "").trim().toUpperCase();
  return /^\d{2}[A-Z0-9]{13}$/.test(g) ? g.slice(0, 2) : null;
}

/** Place of supply: the one entered, else the buyer's GSTIN state, else the buyer's state code. */
export function resolvePlaceOfSupply(
  explicit: string | null | undefined, customerGstin: string | null | undefined, customerStateCode: string | null | undefined,
): string | null {
  const e = (explicit ?? "").trim();
  if (STATE_RE.test(e)) return e;
  const g = stateFromGstin(customerGstin);
  if (g) return g;
  const s = (customerStateCode ?? "").trim();
  return STATE_RE.test(s) ? s : null;
}

/** true = interstate (IGST), false = intrastate (CGST+SGST), null = cannot tell (a state is unknown). */
export function expectedInterstate(companyState: string | null | undefined, placeOfSupply: string | null | undefined): boolean | null {
  const c = (companyState ?? "").trim(), p = (placeOfSupply ?? "").trim();
  if (!STATE_RE.test(c) || !STATE_RE.test(p)) return null;
  return c !== p;
}

/** Message when the Interstate tick contradicts the states (the database refuses to post such an invoice), else null. */
export function supplyTypeMismatch(
  companyState: string | null | undefined, placeOfSupply: string | null | undefined, isInterstate: boolean,
): string | null {
  const exp = expectedInterstate(companyState, placeOfSupply);
  if (exp === null || exp === isInterstate) return null;
  return exp
    ? `Place of supply is state ${placeOfSupply} and the company is in state ${companyState}: this is an interstate sale (IGST). Tick "Interstate".`
    : `Place of supply and the company are both in state ${companyState}: this is an intrastate sale (CGST + SGST). Untick "Interstate".`;
}
