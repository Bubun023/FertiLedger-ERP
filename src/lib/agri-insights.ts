// Shared constants/types for the agri dashboard and anomaly reports (Phase F, migration 063).
// Kept out of the "use server" action file, which may only export async functions.

export const BREAKDOWN_DIMENSIONS = ["DISTRICT", "BLOCK", "VILLAGE", "PRODUCT", "CROP", "SEASON"] as const;
export type BreakdownDimension = (typeof BREAKDOWN_DIMENSIONS)[number];

export const SUBSIDY_TYPES = ["NEEM_COATED_UREA", "NBS_FERTILIZER", "STATE_SUBSIDY"] as const;
export type SubsidyType = (typeof SUBSIDY_TYPES)[number];

export const SUBSIDY_TYPE_LABEL: Record<SubsidyType, string> = {
  NEEM_COATED_UREA: "Neem-coated urea",
  NBS_FERTILIZER: "NBS (P&K) fertilizer",
  STATE_SUBSIDY: "State subsidy",
};

export const DUPLICATE_MATCH_LABEL: Record<string, string> = {
  SAME_NAME_FATHER_VILLAGE: "Same name, father/spouse and village",
  SAME_NAME_AADHAAR_LAST4: "Same name and Aadhaar last 4",
  SHARED_MOBILE: "Shared mobile number",
  SAME_KCC: "Same Kisan Credit Card",
  SAME_REGISTRATION_NO: "Same farmer registration no.",
  SAME_LAND_RECORD: "Same land record",
};

export interface AnomalySettings { qty_per_acre: number; high_qty: number; frequent_count: number; frequent_days: number }

/** First day of the current month and today, as ISO dates (local time). */
export function defaultPeriod(now = new Date()): { from: string; to: string } {
  const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  return { from: iso(new Date(now.getFullYear(), now.getMonth(), 1)), to: iso(now) };
}

export const isIsoDate = (s: unknown): s is string => typeof s === "string" && /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(s));
