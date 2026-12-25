// Credit limit at posting (migration 078). Shared by the invoice / order forms and the Credit Control screen.
export type CreditPosition = {
  party_id: string; party_name: string; phone: string | null; credit_limit: number; cash_only: boolean; credit_days: number;
  balance: number; uncleared: number; used: number; available: number | null; overdue: number; oldest_due: string | null;
  status: "NO_LIMIT" | "WITHIN" | "NEAR" | "OVER";
};
export const CREDIT_LABEL: Record<CreditPosition["status"], string> = { NO_LIMIT: "No limit set", WITHIN: "Within limit", NEAR: "Near the limit", OVER: "Over the limit" };

/** How much a new sale would go over the limit; 0 = fits, or no limit is set, or a cash sale. */
export function overBy(p: Pick<CreditPosition, "available">, amount: number, saleType = "CREDIT"): number {
  if (p.available === null || saleType === "CASH") return 0;
  return Math.max(0, Math.round((amount - p.available) * 100) / 100);
}
export const isCreditBlock = (message: string | undefined) => !!message?.startsWith("Credit limit: ");
