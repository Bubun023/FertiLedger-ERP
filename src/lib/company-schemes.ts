// Company scheme settlements (migration 065): constants and the arithmetic the screens preview.
// The database (calc_scheme_entitlement / record_scheme_settlement) is the authority; these mirror it for display.

export const SCHEME_TYPES = ["REBATE", "SCHEME_DISCOUNT", "TURNOVER_INCENTIVE", "FREIGHT", "OTHER"] as const;
export type SchemeType = (typeof SCHEME_TYPES)[number];
export const SCHEME_TYPE_LABEL: Record<SchemeType, string> = {
  REBATE: "Rebate",
  SCHEME_DISCOUNT: "Scheme discount",
  TURNOVER_INCENTIVE: "Turnover incentive",
  FREIGHT: "Freight claim",
  OTHER: "Other",
};

export const SCHEME_BASES = ["PER_UNIT", "PERCENT_OF_VALUE", "FIXED"] as const;
export type SchemeBasis = (typeof SCHEME_BASES)[number];
export const SCHEME_BASIS_LABEL: Record<SchemeBasis, string> = {
  PER_UNIT: "Rs per unit bought",
  PERCENT_OF_VALUE: "% of purchase value",
  FIXED: "Fixed amount",
};

export const SETTLEMENT_MODES = ["CREDIT_NOTE", "GST_CREDIT_NOTE", "BANK_RECEIPT"] as const;
export type SettlementMode = (typeof SETTLEMENT_MODES)[number];
export const SETTLEMENT_MODE_LABEL: Record<SettlementMode, string> = {
  CREDIT_NOTE: "Credit note (no GST)",
  GST_CREDIT_NOTE: "Credit note with GST",
  BANK_RECEIPT: "Bank / cash receipt",
};

export type SchemeClaimStatus =
  | "DRAFT" | "SUBMITTED" | "ACCEPTED" | "PARTLY_SETTLED" | "SETTLED" | "CLOSED" | "REJECTED" | "CANCELLED";
export const CLAIM_STATUS_BADGE: Record<SchemeClaimStatus, string> = {
  DRAFT: "badge-gray", SUBMITTED: "badge-info", ACCEPTED: "badge-warning", PARTLY_SETTLED: "badge-warning",
  SETTLED: "badge-success", CLOSED: "badge-gray", REJECTED: "badge-danger", CANCELLED: "badge-gray",
};

const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;

/** Entitlement for a scheme, given the qualifying qty and taxable value (same rule as calc_scheme_entitlement). */
export function schemeEntitlement(basis: SchemeBasis, rate: number, fixedAmount: number, qty: number, value: number): number {
  const q = Math.max(qty, 0);
  const v = Math.max(value, 0);
  if (basis === "PER_UNIT") return r2(q * rate);
  if (basis === "PERCENT_OF_VALUE") return r2((v * rate) / 100);
  return r2(fixedAmount);
}

/** What a settlement does to the supplier's account: value plus any GST on a GST credit note. */
export function settlementSupplierDebit(mode: SettlementMode, amount: number, cgst = 0, sgst = 0, igst = 0): number {
  if (mode === "BANK_RECEIPT") return 0;
  return r2(amount + (mode === "GST_CREDIT_NOTE" ? cgst + sgst + igst : 0));
}

export function claimOutstanding(c: { accepted_amount: number; settled_amount: number; written_off_amount: number }): number {
  return r2(Number(c.accepted_amount) - Number(c.settled_amount) - Number(c.written_off_amount));
}
