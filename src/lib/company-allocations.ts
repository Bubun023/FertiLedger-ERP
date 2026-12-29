// Shared by the company allocation screen and its actions (migration 081).
import { hasRole } from "./roles";
export type SourceType = "RAIL_RACK" | "COMPANY_GODOWN";
export const SOURCE_LABEL: Record<SourceType, string> = { RAIL_RACK: "Rail-rack point", COMPANY_GODOWN: "Company godown" };

export type AllocationOrder = { so_line_id: string; order_number: string; customer: string | null; qty: number; lifted_qty: number };
export type AllocationLine = {
  id: string; product_id: string; product: string; uom: string; qty: number; rate: number | null; lifted_qty: number; orders: AllocationOrder[];
};
export type Lifting = {
  id: string; lift_date: string; dispatch_ref: string; vehicle_number: string; transporter: string | null; location: string; memo_id: string; memo_no: string;
  mfms_ref: string | null; invoice_pending: boolean; mfms_pending: boolean; invoices: string | null;
  items: { product: string; uom: string; qty: number; billed: number; returned: number; waived: number; pending: number }[];
};
export type CompanyAllocation = {
  id: string; allocation_number: string; supplier_id: string; supplier_name: string; company_ref: string; allocation_date: string; valid_until: string | null;
  source_type: SourceType; source_name: string; note: string | null; version: number; status: "PENDING" | "APPROVED" | "REJECTED" | "CANCELLED" | "CLOSED";
  created_by: string | null; created_by_name: string | null; decided_by_name: string | null; decision_note: string | null; close_reason: string | null;
  lines: AllocationLine[]; liftings: Lifting[];
};
/** A confirmed fertilizer order line with no stock reserved and nothing set aside for part of it. */
export type ShortOrder = {
  so_line_id: string; so_id: string; order_number: string; order_date: string; customer: string | null; product_id: string; product: string; uom: string;
  pending_qty: number; reserved_qty: number; allocated_qty: number; short_qty: number;
  /** free stock where the order is served from / at other places */
  in_stock: number; elsewhere: number;
};

/** Mirror _require_allocation_role / decide_company_allocation / set_allocation_order / set_lifting_mfms_ref. */
const oneOf = (roles: string[]) => (role: string | null) => hasRole(role, roles);
export const mayEnterAllocation = oneOf(["SUPER_ADMIN", "BRANCH_ADMIN", "ACCOUNTANT", "STOCK_MANAGER"]);
export const mayDecideAllocation = oneOf(["SUPER_ADMIN", "BRANCH_ADMIN"]);
export const maySetAside = oneOf(["SUPER_ADMIN", "BRANCH_ADMIN", "ACCOUNTANT", "STOCK_MANAGER", "SALES_MANAGER"]);
export const mayEnterMfmsRef = oneOf(["SUPER_ADMIN", "BRANCH_ADMIN", "ACCOUNTANT", "STOCK_MANAGER", "FMS_COMPLIANCE"]);

const r3 = (n: number) => Math.round(n * 1000) / 1000;
export const toLift = (l: Pick<AllocationLine, "qty" | "lifted_qty">) => r3(l.qty - l.lifted_qty);
/** To lift and not set aside for any order. */
export const freeQty = (l: Pick<AllocationLine, "qty" | "lifted_qty" | "orders">) =>
  r3(Math.max(0, toLift(l) - l.orders.reduce((s, o) => s + o.qty - o.lifted_qty, 0)));
export const canLift = (a: Pick<CompanyAllocation, "status" | "lines">) => a.status === "APPROVED" && a.lines.some((l) => toLift(l) > 0);
export const papersPending = (a: Pick<CompanyAllocation, "liftings">) => a.liftings.some((f) => f.invoice_pending || f.mfms_pending);

export function allocationLabel(a: Pick<CompanyAllocation, "status" | "lines" | "valid_until">, today: string): { text: string; tone: "warning" | "info" | "success" | "danger" | "plain" } {
  if (a.status === "PENDING") return { text: "Waiting for approval", tone: "warning" };
  if (a.status === "REJECTED") return { text: "Rejected", tone: "danger" };
  if (a.status === "CANCELLED") return { text: "Cancelled", tone: "plain" };
  if (a.status === "CLOSED") return { text: "Closed", tone: "plain" };
  if (!canLift(a)) return { text: "Fully lifted", tone: "success" };
  if (a.valid_until && a.valid_until < today) return { text: "Last lifting date has passed", tone: "danger" };
  return { text: a.lines.some((l) => l.lifted_qty > 0) ? "Partly lifted" : "To lift", tone: "info" };
}
