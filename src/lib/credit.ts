// Credit limit at posting (migrations 078, 087): over the limit is posted, warned about and recorded; cash-only customers need an approval.
import { formatCurrency } from "@/lib/utils";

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
/** A customer over the limit: how much extra credit is in use and since when. */
export type CreditExcess = {
  party_id: string; party_name: string; phone: string | null; credit_limit: number; cash_only: boolean; used: number; over_by: number;
  over_since: string; days_over: number; sales_over: number; sales_extra: number;
};
/** A posted invoice that went over the limit. */
export type CreditExcessSale = {
  invoice_id: string; invoice_number: string; invoice_date: string; amount: number; party_id: string; party_name: string; credit_limit: number; cash_only: boolean;
  dues_before: number; dues_after: number; extra_credit: number; posted_by_name: string | null; posted_at: string; approval_reason: string | null; approved_by_name: string | null;
};
export type CreditOver = { dues_after: number; credit_limit: number; cash_only: boolean };
export function creditOverText(name: string, c: CreditOver): string {
  const over = formatCurrency(c.dues_after - c.credit_limit);
  return `${name} owes ${formatCurrency(c.dues_after)} with this invoice, ${over} over ${c.cash_only ? "cash-only terms" : `the limit of ${formatCurrency(c.credit_limit)}`}.`;
}
/** Extra credit as a share of the limit; null for cash-only customers. */
export const extraPercent = (e: Pick<CreditExcess, "over_by" | "credit_limit">) => (e.credit_limit > 0 ? Math.round((e.over_by / e.credit_limit) * 100) : null);
/** Only a cash-only customer's sale is refused. */
export const isCreditBlock = (message: string | undefined) => !!message?.startsWith("Credit limit: ");
