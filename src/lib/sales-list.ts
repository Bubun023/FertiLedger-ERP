import { readFilters, type ListFilters, type PagedList } from "./order-list";
import { VOUCHER_STATUSES, type RawFilters, type VoucherStatus } from "./voucher-list";

/** Farmer sales and credit notes, one page at a time (rpt_farmer_sales, rpt_credit_notes, migration 099); address: orderQuery. */
export const FARMER_SALE_STATUSES = ["DRAFT", "POS_PENDING", "POS_RECORDED", "POSTED", "SUBSIDY_CLAIMED", "SUBSIDY_RECEIVED", "CANCELLED"] as const;
export const FARMER_SALE_SHOWS = ["WAITING", "UNCLAIMED"] as const;
export const CREDIT_NOTE_SHOWS = ["RETURNS", "VALUE"] as const;
export type FarmerSaleStatus = (typeof FARMER_SALE_STATUSES)[number];
export type FarmerSaleFilters = ListFilters<FarmerSaleStatus, (typeof FARMER_SALE_SHOWS)[number]>;
export type CreditNoteFilters = ListFilters<VoucherStatus, (typeof CREDIT_NOTE_SHOWS)[number]>;

export type FarmerSaleRow = {
  id: string; sale_number: string; sale_date: string; status: FarmerSaleStatus; farmer_id: string; farmer_name: string; farmer_phone: string | null;
  farmer_village: string | null; farmer_aadhaar_last4: string | null; product: string | null; product_code: string | null; qty_sold: number;
  unit_of_measure: string; selling_price_per_unit: number; subsidy_per_unit: number; farmer_payable_amount: number; net_amount: number;
  pos_transaction_id: string | null; cancelled_at: string | null; cancel_reason: string | null;
};
export type CreditNoteRow = {
  id: string; credit_note_number: string; credit_note_date: string; status: VoucherStatus; reason: string; customer: string | null;
  customer_gstin: string | null; invoice_number: string | null; goods_returned: boolean; taxable_amount: number; gst_amount: number; total_amount: number;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null;
};
/** sold: what farmers pay, with GST; subsidy: on those sales; unclaimed: the part that is on no claim yet */
export type FarmerSaleList = PagedList<FarmerSaleRow, { sold: number; subsidy: number; unclaimed: number }, FarmerSaleFilters>;
export type CreditNoteList = PagedList<CreditNoteRow, { posted: number; gst: number; draft: number }, CreditNoteFilters>;

export const farmerSaleFilters = (raw: RawFilters = {}): FarmerSaleFilters => readFilters(raw, FARMER_SALE_STATUSES, FARMER_SALE_SHOWS);
export const creditNoteFilters = (raw: RawFilters = {}): CreditNoteFilters => readFilters(raw, VOUCHER_STATUSES, CREDIT_NOTE_SHOWS);
