// Shared by the purchase request and purchase order screens and their actions (migration 080).
import { hasRole } from "./roles";
export type RequestStatus = "PENDING" | "APPROVED" | "REJECTED" | "CANCELLED" | "CLOSED";
export type RequestLine = {
  id: string; product_id: string; product: string; uom: string; qty: number; est_rate: number | null; note: string | null;
  approved_qty: number | null;
  /** on orders already sent / on orders still in draft / approved and on no order yet */
  ordered_qty: number; draft_qty: number; remaining_qty: number;
  stock: number;
  /** rate on the last posted purchase invoice */
  last_rate: number | null;
};
export type PurchaseRequest = {
  id: string; request_number: string; request_date: string; needed_by: string | null; supplier_id: string | null; supplier_name: string | null;
  location_id: string | null; location_name: string | null; reason: string; status: RequestStatus; created_by: string | null; created_by_name: string | null;
  decided_by_name: string | null; decided_at: string | null; decision_note: string | null; closed_by_name: string | null; close_reason: string | null;
  lines: RequestLine[]; orders: { po_number: string; status: string }[];
};

/** Mirror save_purchase_request / decide_purchase_request. */
export const mayRaiseRequest = (role: string | null) => hasRole(role, ["SUPER_ADMIN", "BRANCH_ADMIN", "ACCOUNTANT", "STOCK_MANAGER"]);
export const mayDecideRequest = (role: string | null) => ["SUPER_ADMIN", "BRANCH_ADMIN"].includes(role ?? "");

export const toOrder = (r: Pick<PurchaseRequest, "status" | "lines">) => r.status === "APPROVED" && r.lines.some((l) => l.remaining_qty > 0);

export function requestLabel(r: Pick<PurchaseRequest, "status" | "lines">): { text: string; tone: "warning" | "info" | "success" | "danger" | "plain" } {
  switch (r.status) {
    case "PENDING":   return { text: "Waiting for approval", tone: "warning" };
    case "REJECTED":  return { text: "Rejected", tone: "danger" };
    case "CANCELLED": return { text: "Cancelled", tone: "plain" };
    case "CLOSED":    return { text: "Closed", tone: "plain" };
    case "APPROVED": {
      if (!toOrder(r)) return r.lines.some((l) => l.draft_qty > 0) ? { text: "Order in draft", tone: "info" } : { text: "Ordered", tone: "success" };
      return { text: r.lines.some((l) => l.ordered_qty + l.draft_qty > 0) ? "Approved, partly ordered" : "Approved, to order", tone: "info" };
    }
  }
}

/** Value without GST at the expected rates; `missing` = products with no rate, so the total is not complete. */
export function estimate(lines: { qty: number; est_rate: number | null }[]): { total: number; missing: number } {
  return {
    total: Math.round(lines.reduce((s, l) => s + l.qty * (l.est_rate ?? 0), 0) * 100) / 100,
    missing: lines.filter((l) => l.qty > 0 && !l.est_rate).length,
  };
}

/** The database refused to send an order for want of an approved request: an admin may give a reason instead. */
export const isRequestBlock = (error: string | undefined) => /purchase request/i.test(error ?? "");
