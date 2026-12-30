import { oneOf, voucherFilters, voucherQuery, type RawFilters, type VoucherFilters } from "./voucher-list";

/** Sales orders and quotations, one page at a time (rpt_sales_orders, rpt_sales_quotations); the filters live in the address. */
export const ORDER_STATUSES = ["DRAFT", "CONFIRMED", "PARTIALLY_INVOICED", "FULLY_INVOICED", "PARTIALLY_DELIVERED", "FULLY_DELIVERED", "CLOSED", "CANCELLED"] as const;
export const QUOTATION_STATUSES = ["DRAFT", "SENT", "ACCEPTED", "REJECTED", "EXPIRED", "CONVERTED", "CANCELLED"] as const;
export const ORDER_SHOWS = ["OPEN", "SHORT"] as const;
export const QUOTATION_SHOWS = ["LAPSED"] as const;
export type OrderStatus = (typeof ORDER_STATUSES)[number];
export type QuotationStatus = (typeof QUOTATION_STATUSES)[number];

export type ListFilters<S extends string, W extends string> = Omit<VoucherFilters, "status"> & { status: "ALL" | S; show: "ALL" | W };
export type OrderFilters = ListFilters<OrderStatus, (typeof ORDER_SHOWS)[number]>;
export type QuotationFilters = ListFilters<QuotationStatus, (typeof QUOTATION_SHOWS)[number]>;

export type Changed = { cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null };
export type OrderLine = {
  id: string; line_no: number; product: string | null; units_per_case: number | null; location: string | null;
  ordered_qty: number; invoiced_qty: number; pending_qty: number; reserved_qty: number; unit_of_measure: string; is_closed: boolean;
};
export type OrderRow = Changed & {
  id: string; order_number: string; order_date: string; delivery_date: string | null; status: OrderStatus;
  customer_id: string | null; customer: string | null; customer_gstin: string | null; customer_phone: string | null;
  location: string | null; is_credit_sale: boolean; total_amount: number;
  /** confirmed and not fully invoiced; `pending` is 0 otherwise */
  is_open: boolean; pending: number; reserved: number; lines: OrderLine[];
};
export type QuotationRow = Changed & {
  id: string; quotation_number: string; quotation_date: string; valid_until: string | null; status: QuotationStatus;
  customer_id: string | null; customer: string | null; customer_phone: string | null; total_amount: number;
};
/** counts hold only what occurs; totals are over everything that matches, not only this page */
export type PagedList<R, T, F> = { rows: R[]; total: number; counts: Record<string, number>; totals: T; filters: F };
export type OrderList = PagedList<OrderRow, { value: number; to_invoice: number }, OrderFilters>;
export type QuotationList = PagedList<QuotationRow, { value: number; waiting: number }, QuotationFilters>;

export const readFilters = <S extends string, W extends string>(raw: RawFilters, statuses: readonly S[], shows: readonly W[]): ListFilters<S, W> =>
  ({ ...voucherFilters(raw), status: oneOf(raw, "status", statuses), show: oneOf(raw, "show", shows) });
export const orderFilters = (raw: RawFilters = {}): OrderFilters => readFilters(raw, ORDER_STATUSES, ORDER_SHOWS);
export const quotationFilters = (raw: RawFilters = {}): QuotationFilters => readFilters(raw, QUOTATION_STATUSES, QUOTATION_SHOWS);

/** The address of a list with these filters. */
export function orderQuery(f: ListFilters<string, string>): string {
  const p = new URLSearchParams(voucherQuery({ ...f, status: "ALL" }));
  if (f.status !== "ALL") p.set("status", f.status);
  if (f.show !== "ALL") p.set("show", f.show.toLowerCase());
  return p.size ? `?${p}` : "";
}
