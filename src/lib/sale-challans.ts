// Goods delivered on a handwritten challan and invoiced later (migration 088). Pure helpers shared by screens and actions.
export type ChallanState = "DRAFT" | "PENDING" | "PART_INVOICED" | "INVOICED" | "RETURNED" | "CANCELLED";
export type SaleChallan = {
  id: string; challan_no: string; book_no: string | null; manual_no: string; challan_date: string; party_id: string; party_name: string; party_phone: string | null;
  from_location: string; location_name: string; so_id: string | null; order_number: string | null; vehicle_number: string | null; received_by: string | null; narration: string | null;
  status: "DRAFT" | "POSTED" | "CANCELLED"; state: ChallanState; approval_level: "HOLD" | "BLOCK" | null; approval_reason: string | null;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
  qty: number; billed_qty: number; returned_qty: number; pending_qty: number; pending_value: number; has_fertilizer: boolean;
  invoices: string | null; age_days: number | null; overdue: boolean; earlier_month: boolean;
};
export type ChallanLine = {
  id: string; challan_id: string; line_no: number; so_line_id: string | null; product_id: string; product_name: string; category: string; batch_id: string | null; batch_number: string | null;
  expiry_date: string | null; qty: number; unit_of_measure: string; unit_rate: number; remarks: string | null; billed_qty: number; returned_qty: number; pending_qty: number; pending_value: number; invoices: string | null;
};
/** A challan with what is still to be invoiced of it. */
export type OpenChallan = SaleChallan & { lines: ChallanLine[]; /** invoices made for it that are not posted yet */ draft_invoices: string | null };
export type ChallanReturn = { id: string; challan_line_id: string; return_date: string; qty: number; reason: string; location: string; cancelled_at: string | null; cancel_reason: string | null };
export type BookGap = { fy: string; book_no: string | null; missing_from: number; missing_to: number; missing: number; after_date: string };

export const STATE_LABEL: Record<ChallanState, { text: string; badge: string }> = {
  DRAFT: { text: "Draft", badge: "badge-warning" }, PENDING: { text: "To invoice", badge: "badge-warning" }, PART_INVOICED: { text: "Partly invoiced", badge: "badge-info" },
  INVOICED: { text: "Invoiced", badge: "badge-success" }, RETURNED: { text: "Came back", badge: "badge" }, CANCELLED: { text: "Cancelled", badge: "badge-danger" },
};
/** The number as it stands on the paper: book and number. */
export const paperNo = (c: Pick<SaleChallan, "book_no" | "manual_no">): string => (c.book_no ? `${c.book_no}-${c.manual_no}` : c.manual_no);
export const ageText = (days: number | null): string => (days === null ? "" : days <= 0 ? "today" : days === 1 ? "1 day" : `${days} days`);

/** One invoice has one buyer: why these challans cannot go on one invoice, or null. */
export function cannotInvoiceTogether(challans: (Pick<SaleChallan, "party_id" | "pending_qty"> & { draft_invoices?: string | null })[]): string | null {
  if (!challans.length) return "Choose at least one challan.";
  if (challans.some((c) => c.party_id !== challans[0].party_id)) return "Choose challans of one party only.";
  if (challans.some((c) => c.pending_qty <= 0)) return "Nothing is left to invoice on one of these challans.";
  const draft = challans.find((c) => c.draft_invoices)?.draft_invoices;
  if (draft) return `${draft} is already made for these goods and not posted yet. Post it, or delete it first.`;
  return null;
}

type Product = { id: string; hsn: string; gstRate: number; price: number };
/** The items of an invoice for these challans, oldest delivery first. `header` = the dispatch location of the invoice. */
export function invoiceItems(challans: OpenChallan[], products: Product[]) {
  const sorted = [...challans].sort((a, b) => a.challan_date.localeCompare(b.challan_date) || a.challan_no.localeCompare(b.challan_no));
  const header = sorted[0]?.from_location ?? "";
  const items = sorted.flatMap((c) => c.lines.filter((l) => l.pending_qty > 0).map((l) => {
    const p = products.find((x) => x.id === l.product_id);
    return {
      challan_line_id: l.id, challan: `${paperNo(c)} of ${c.challan_date.split("-").reverse().join("-")}`, product_id: l.product_id, location_id: c.from_location === header ? "" : c.from_location,
      hsn_code: p?.hsn ?? "", batch_id: l.batch_id ?? "", batch_number: l.batch_number ?? "", expiry_date: l.expiry_date ?? "", qty: l.pending_qty, unit_of_measure: l.unit_of_measure,
      unit_price: l.unit_rate || p?.price || 0, gst_rate: p?.gstRate ?? 0,
    };
  }));
  return { header, items };
}

/** The message says that an admin can let the goods go. BLOCK also needs the reference of a written approval. */
export const challanIssue = (error: string | undefined): "HOLD" | "BLOCK" | null =>
  error?.startsWith("Challan blocked:") ? "BLOCK" : error?.startsWith("Challan on hold:") ? "HOLD" : null;
