import { readFilters, type Changed, type ListFilters, type PagedList } from "./order-list";
import { VOUCHER_STATUSES, type RawFilters, type VoucherStatus } from "./voucher-list";

/** Purchase invoices and purchase orders, one page at a time (rpt_purchase_invoices, rpt_purchase_orders); address: orderQuery. */
export const PO_STATUSES = ["DRAFT", "SENT", "ACKNOWLEDGED", "PARTIALLY_RECEIVED", "FULLY_RECEIVED", "CLOSED", "CANCELLED"] as const;
export const PO_SHOWS = ["OPEN", "LATE"] as const;
export const BILL_SHOWS = ["UNPAID", "OVERDUE"] as const;
export type PoStatus = (typeof PO_STATUSES)[number];
export type BillFilters = ListFilters<VoucherStatus, (typeof BILL_SHOWS)[number]>;
export type PoFilters = ListFilters<PoStatus, (typeof PO_SHOWS)[number]>;

export type BillRow = Changed & {
  id: string; invoice_number: string; invoice_date: string; status: VoucherStatus; supplier_id: string; supplier: string | null;
  supplier_invoice_no: string | null; location: string | null; taxable_amount: number; gst_amount: number; net_payable: number;
  /** still to be paid; 0 unless posted */
  outstanding: number; overdue: boolean; due_date: string | null; posted_at: string | null;
};
export type PoRow = Changed & {
  id: string; po_number: string; po_date: string; status: PoStatus; supplier_id: string; supplier: string | null; reference_no: string | null;
  expected_delivery_date: string | null; late: boolean; total_taxable_amount: number; total_gst_amount: number; total_amount: number;
  /** numbers of the purchase requests it stands on */
  requests: string[]; request_waived_reason: string | null;
};
export type BillList = PagedList<BillRow, { posted: number; outstanding: number; overdue: number }, BillFilters>;
export type PoList = PagedList<PoRow, { value: number; open: number }, PoFilters>;

export const billFilters = (raw: RawFilters = {}): BillFilters => readFilters(raw, VOUCHER_STATUSES, BILL_SHOWS);
export const poFilters = (raw: RawFilters = {}): PoFilters => readFilters(raw, PO_STATUSES, PO_SHOWS);
