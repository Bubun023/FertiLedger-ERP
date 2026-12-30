import { voucherFilters, voucherQuery, type VoucherFilters, type VoucherStatus } from "./voucher-list";
import type { ChequeStatus, ReceiptPurpose } from "./receipts";

/** Receipts and payments, one page at a time (rpt_receipts); the filters live in the address like those of the vouchers. */
export type ReceiptShow = "UNIDENTIFIED" | "UNUSED";
export type ReceiptFilters = VoucherFilters & { type: "ALL" | "RECEIPT" | "PAYMENT"; show: "ALL" | ReceiptShow };

export type ReceiptRow = {
  id: string; receipt_no: string; receipt_date: string; receipt_type: "RECEIPT" | "PAYMENT"; receipt_purpose: ReceiptPurpose;
  payment_mode: string; amount: number; status: VoucherStatus; cheque_no: string | null; utr_no: string | null; mr_no: string | null;
  party_id: string | null; party_name: string | null; gstin: string | null; sales_order_id: string | null; order_number: string | null;
  cheque_status: ChequeStatus | null;
  /** money from a payer not known yet */
  unidentified: boolean;
  /** the part not yet set against an invoice */
  unused: number;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
};
export type ReceiptList = {
  rows: ReceiptRow[]; total: number; counts: Record<VoucherStatus | ReceiptShow, number>;
  /** over everything that matches, not only this page */
  totals: { received: number; uncleared: number; paid: number };
  filters: ReceiptFilters;
};

export function receiptFilters(raw: Record<string, string | string[] | undefined> = {}): ReceiptFilters {
  const one = (k: string) => { const v = raw[k]; return (Array.isArray(v) ? v[0] : v ?? "").trim().toUpperCase(); };
  const type = one("type"), show = one("show");
  return {
    ...voucherFilters(raw),
    type: type === "RECEIPT" || type === "PAYMENT" ? type : "ALL",
    show: show === "UNIDENTIFIED" || show === "UNUSED" ? show : "ALL",
  };
}

export function receiptQuery(f: ReceiptFilters): string {
  const p = new URLSearchParams(voucherQuery(f));
  if (f.type !== "ALL") p.set("type", f.type.toLowerCase());
  if (f.show !== "ALL") p.set("show", f.show.toLowerCase());
  return p.size ? `?${p}` : "";
}
