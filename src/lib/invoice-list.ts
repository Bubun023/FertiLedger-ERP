import { voucherFilters, voucherQuery, type VoucherFilters, type VoucherStatus } from "./voucher-list";

/** Tax invoices and counter memos, one page at a time (rpt_sales_invoices); the filters live in the address. */
export const INVOICE_TYPES = ["B2B", "B2C_LARGE", "B2C_SMALL", "EXPORT"] as const;
export const INVOICE_SHOWS = ["UNPAID", "OVERDUE", "COUNTER"] as const;
export type InvoiceShow = (typeof INVOICE_SHOWS)[number];
export type InvoiceFilters = VoucherFilters & { type: "ALL" | (typeof INVOICE_TYPES)[number]; show: "ALL" | InvoiceShow };

export type InvoiceRow = {
  id: string; invoice_number: string; invoice_date: string; invoice_type: string; sale_type: string; status: VoucherStatus;
  customer_id: string | null; customer: string | null; customer_gstin: string | null; location: string | null;
  is_interstate: boolean; taxable_amount: number; cgst_amount: number; sgst_amount: number; igst_amount: number; net_receivable: number;
  /** still to be paid; 0 unless posted */
  outstanding: number; overdue: boolean; due_date: string | null;
  is_counter_memo: boolean; mfms_dd_number: string | null; mfms_receipt_ref: string | null; mfms_receipt_date: string | null;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
};
export type InvoiceList = {
  rows: InvoiceRow[]; total: number; counts: Record<VoucherStatus | InvoiceShow, number>;
  /** over everything that matches, not only this page */
  totals: { posted: number; outstanding: number; overdue: number };
  filters: InvoiceFilters;
};

export function invoiceFilters(raw: Record<string, string | string[] | undefined> = {}): InvoiceFilters {
  const pick = <T extends string>(k: string, allowed: readonly T[]): T | "ALL" => {
    const v = raw[k], s = (Array.isArray(v) ? v[0] : v ?? "").trim().toUpperCase();
    return allowed.find((a) => a === s) ?? "ALL";
  };
  return { ...voucherFilters(raw), type: pick("type", INVOICE_TYPES), show: pick("show", INVOICE_SHOWS) };
}

export function invoiceQuery(f: InvoiceFilters): string {
  const p = new URLSearchParams(voucherQuery(f));
  if (f.type !== "ALL") p.set("type", f.type.toLowerCase());
  if (f.show !== "ALL") p.set("show", f.show.toLowerCase());
  return p.size ? `?${p}` : "";
}
