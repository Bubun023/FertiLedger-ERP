// Shared constants for sales returns (migration 061). Kept out of the "use server" actions file,
// which may only export async functions.

export const RETURN_REASONS = [
  "NOT_SOLD", "DAMAGED", "QUALITY", "WRONG_PRODUCT", "EXCESS_SUPPLY", "SUBSIDY_NOT_COMPLETED", "PRICE_DISPUTE", "OTHER",
] as const;

export const ACTUAL_STATUSES = ["RETURNED_PHYSICALLY", "NEVER_DISPATCHED", "HELD_BY_BUYER", "PARTLY_SOLD", "REVERSAL_ONLY"] as const;

export const IFMS_STATUSES = ["NOT_APPLICABLE", "NOT_ACKNOWLEDGED", "CORRECTION_REQUESTED", "CORRECTED"] as const;

/** Actual statuses where the goods are physically back with us (the credit note takes them into stock). */
export const GOODS_BACK_STATUSES: readonly string[] = ["RETURNED_PHYSICALLY", "NEVER_DISPATCHED", "PARTLY_SOLD"];

export const REASON_LABEL: Record<string, string> = {
  NOT_SOLD: "Not sold by buyer", DAMAGED: "Damaged", QUALITY: "Quality complaint", WRONG_PRODUCT: "Wrong product",
  EXCESS_SUPPLY: "Excess supply", SUBSIDY_NOT_COMPLETED: "Subsidy / PoS sale not completed", PRICE_DISPUTE: "Price dispute", OTHER: "Other",
};

export const ACTUAL_LABEL: Record<string, string> = {
  RETURNED_PHYSICALLY: "Returned physically", NEVER_DISPATCHED: "Never dispatched", HELD_BY_BUYER: "Still with buyer (no goods back)",
  PARTLY_SOLD: "Partly sold, rest returned", REVERSAL_ONLY: "Invoice reversal only (no goods)",
};

/**
 * Quantity of each credited line still open for a fresh invoice: quantities already re-invoiced for a
 * product are absorbed by that product's credited lines in order.
 */
export function remainingToReinvoice<T extends { product_id: string; return_qty: number }>(
  credited: T[], alreadyReinvoiced: Map<string, number>,
): { line: T; qty: number }[] {
  const toAbsorb = new Map(alreadyReinvoiced);
  const out: { line: T; qty: number }[] = [];
  for (const c of credited) {
    const q = Number(c.return_qty);
    const absorbed = Math.min(q, toAbsorb.get(c.product_id) ?? 0);
    toAbsorb.set(c.product_id, (toAbsorb.get(c.product_id) ?? 0) - absorbed);
    if (q - absorbed > 0) out.push({ line: c, qty: Math.round((q - absorbed) * 1000) / 1000 });
  }
  return out;
}
