// Audit log (migration 082): plain words for what the database recorded.
export type AuditChange = { field: string; old: string | null; new: string | null };
export type AuditRow = {
  id: string; at: string; user_name: string | null; user_email: string | null; user_role: string | null;
  kind: string; action: string; table_name: string; record_id: string | null; record_label: string | null; reason: string | null;
  source: string | null; parent_table: string | null; parent_label: string | null; changes: AuditChange[]; items: number;
};
export type AuditPage = { total: number; counts: Record<string, number>; rows: AuditRow[] };
export type AuditFilter = {
  from?: string; to?: string; kind?: string; type?: string; user?: string; search?: string; record?: string; group?: string; items?: boolean;
};

export const KINDS: Record<string, { label: string; badge: string }> = {
  CREATED:   { label: "Created",        badge: "badge badge-success" },
  EDITED:    { label: "Edited",         badge: "badge badge-info" },
  DELETED:   { label: "Deleted",        badge: "badge badge-danger" },
  CANCELLED: { label: "Cancelled",      badge: "badge badge-danger" },
  POSTED:    { label: "Posted",         badge: "badge badge-navy" },
  APPROVED:  { label: "Approved",       badge: "badge badge-success" },
  REJECTED:  { label: "Rejected",       badge: "badge badge-danger" },
  STATUS:    { label: "Status changed", badge: "badge badge-warning" },
  RESTORED:  { label: "Restored",       badge: "badge badge-success" },
  VIEWED:    { label: "Viewed",         badge: "badge badge-gray" },
  OTHER:     { label: "Other",          badge: "badge badge-gray" },
};
export const kindInfo = (k: string) => KINDS[k] ?? KINDS.OTHER;

/** Record types in menu order: group -> table -> name. */
export const TYPES: Record<string, Record<string, string>> = {
  "Master data": {
    parties: "Party", party_documents: "Party document", farmers: "Farmer", farmer_documents: "Farmer document", farmer_consents: "Farmer consent",
    products: "Product", locations: "Location", licences: "Licence", transporters: "Transporter", tax_profiles: "Tax profile", units_of_measure: "Unit",
  },
  Sales: {
    sales_invoices: "Sales invoice", sales_orders: "Sales order", sales_quotations: "Quotation", credit_notes: "Credit note",
    sales_return_requests: "Sales return", sales_deliveries: "Delivery proof", sales_order_tasks: "Order task", sales_order_carryovers: "Order carry-over",
    credit_approvals: "Credit limit approval", sales_eligibility_overrides: "Licence approval", reinvoice_overrides: "Re-invoice approval",
  },
  Purchases: {
    purchase_invoices: "Purchase invoice", purchase_orders: "Purchase order", purchase_requests: "Purchase request", purchase_returns: "Debit note",
    memo_purchases: "Memo purchase", memo_settlements: "Memo matching", memo_closures: "Memo closed", company_allocations: "Company allocation",
    company_allocation_orders: "Allocation set aside", company_liftings: "Company lifting",
  },
  "Stock and transport": {
    batch_register: "Batch", stock_adjustments: "Stock adjustment", stock_transfers: "Stock transfer", stock_journals: "Stock journal",
    sale_challans: "Delivery on challan", delivery_challans: "Delivery challan", gate_passes: "Gate pass", agri_physical_counts: "Physical count", cf_claims: "C&F claim",
    cf_receipt_acks: "C&F receipt", cf_stock_confirmations: "C&F stock count", cf_monthly_statements: "C&F monthly statement",
  },
  Accounting: {
    payment_receipts: "Receipt / payment", cheque_diary: "Cheque", journal_vouchers: "Journal voucher", chart_of_accounts: "Account",
    bank_accounts: "Bank account", bank_statement_lines: "Bank statement line", company_schemes: "Company scheme", scheme_claims: "Scheme claim",
    scheme_settlements: "Scheme settlement", opening_balances: "Opening balances", gst_return_periods: "GST return", gstr2b_imports: "GSTR-2B import",
  },
  "Farmer sales and FMS": {
    farmer_sales: "Farmer sale", subsidy_claims: "Subsidy claim", subsidy_receipts: "Subsidy receipt", subsidy_period_closures: "Subsidy period",
    subsidy_late_adjustments: "Late subsidy approval", acr_limits: "ACR limit", acr_overrides: "ACR approval", agri_seasons: "Season",
    fms_import_batches: "FMS import", fms_reconciliation: "FMS reconciliation", ifms_stock_statements: "iFMS stock import",
    agri_recon_runs: "Agri reconciliation", agri_recon_exceptions: "Agri difference",
  },
  "Users and settings": {
    user_profiles: "User", user_roles: "User role", entry_rights: "Entry rights", user_invitations: "Invitation", roles: "Role", organisations: "Company", branches: "Branch",
    organisation_settings: "Setting", period_locks: "Period lock", financial_years: "Financial year", work_tasks: "Task", work_task_logs: "Task done",
    approvals: "Approval",
  },
};
const TYPE_LABEL: Record<string, string> = Object.assign({}, ...Object.values(TYPES), {
  sales_invoice_lines: "Item", sales_order_lines: "Item", sales_quotation_lines: "Item", purchase_invoice_lines: "Item", purchase_order_lines: "Item",
  purchase_request_lines: "Item", purchase_return_lines: "Item", credit_note_lines: "Item", sales_return_request_lines: "Item",
  sale_challan_lines: "Item", sale_challan_returns: "Goods came back", delivery_challan_lines: "Item", delivery_challan_items: "Item", stock_transfer_items: "Item", memo_purchase_lines: "Item", memo_settlement_lines: "Item",
  stock_journal_lines: "Item", company_allocation_lines: "Item", company_scheme_products: "Product", journal_voucher_lines: "Ledger line",
  receipt_allocations: "Set against invoice",
});

const sentence = (s: string) => { const t = s.replace(/_/g, " ").trim(); return t.charAt(0).toUpperCase() + t.slice(1); };
export const typeLabel = (table: string) => TYPE_LABEL[table] ?? sentence(table);
/** The tables behind one choice of the "Type" filter ("group:Sales" or a table name). */
export function typeTables(choice: string | undefined): string[] | null {
  if (!choice) return null;
  if (!choice.startsWith("group:")) return [choice];
  return Object.keys(TYPES[choice.slice(6)] ?? {});
}

const FIELD: Record<string, string> = {
  is_active: "Active", hsn_code: "HSN code", gstin: "GSTIN", pan: "PAN", po_id: "Purchase order", so_id: "Sales order", from_location: "From location",
  addr_village: "Village (AT)", upi_id: "UPI ID", utr_no: "UTR no", mr_no: "Money receipt (MR) no",
};
const ABBR = /\b(gst|gstin|hsn|cgst|sgst|igst|itc|mfms|fms|ifms|pos|loa|cf|dd|po|so|utr|tds|kyc|mrp|acr|pan|sms|upi|ref|id)\b/gi;
export function fieldLabel(f: string): string {
  if (FIELD[f]) return FIELD[f];
  const words = f.replace(/([a-z])([A-Z])/g, "$1_$2").toLowerCase().replace(/_id$/, "").replace(/^is_/, "");
  return sentence(words).replace(ABBR, (m) => (/^ref$/i.test(m) ? "ref." : m.toUpperCase())).replace(/^ref\./, "Ref.");
}

const pad = (n: number) => String(n).padStart(2, "0");
/** Date and time in India, whatever the server or browser clock is set to. */
export function istParts(at: string): { date: string; time: string } {
  const d = new Date(new Date(at).getTime() + 330 * 60000);
  const h = d.getUTCHours();
  return { date: `${pad(d.getUTCDate())}-${pad(d.getUTCMonth() + 1)}-${d.getUTCFullYear()}`,
           time: `${pad(h % 12 || 12)}:${pad(d.getUTCMinutes())}:${pad(d.getUTCSeconds())} ${h < 12 ? "AM" : "PM"}` };
}
export function showValue(v: string | null, field = ""): string {
  if (v === null || v === "") return "(empty)";
  if (v === "true") return "Yes";
  if (v === "false") return "No";
  if (/^\d{4}-\d{2}-\d{2}$/.test(v)) return v.split("-").reverse().join("-");
  if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(v)) { const p = istParts(v); return `${p.date} ${p.time}`; }
  if (/^[A-Z][A-Z0-9]*(_[A-Z0-9]+)+$/.test(v) || (/(status|type|mode|category)$/.test(field) && /^[A-Z]{3,}$/.test(v) && v !== "RTGS" && v !== "NEFT")) return /\d/.test(v) ? v.replace(/_/g, " ") : sentence(v.toLowerCase());
  if (/(amount|value|rate|price|limit|balance|payable|receivable|charges|discount|round_off|total)/.test(field) && /^-?\d+(\.\d+)?$/.test(v)) return Number(v).toLocaleString("en-IN", { maximumFractionDigits: 4 });
  return v;
}

/** What an entry changed, in a few words per field. Created: the value; deleted: the last value; edited: before and after. */
export function changeText(c: AuditChange, kind: string): string {
  const f = fieldLabel(c.field);
  if (c.old === "[not shown]" || c.new === "[not shown]") return `${f}: changed (the value is never shown)`;
  if (kind === "DELETED" && c.new === null) return `${f}: ${showValue(c.old, c.field)}`;
  if (c.old === null && ["CREATED", "APPROVED", "VIEWED", "OTHER"].includes(kind)) return `${f}: ${showValue(c.new, c.field)}`;
  return `${f}: ${showValue(c.old, c.field)} → ${showValue(c.new, c.field)}`;
}
// earlier in the list = shown first
const LEAD = [/^(status|\w+_status)$/, /^(net_|total_amount|line_total|amount$|credit_limit)/, /(qty|unit_price|^rate$|_rate$)/, /(party|customer|supplier|product|location|farmer)_id$/,
  /_date$/, /(^name|number|phone|email|role|type)/];
const rank = (f: string) => { const i = LEAD.findIndex((re) => re.test(f)); return i < 0 ? LEAD.length : i; };
/** The fields shown without opening an entry: those that matter most first, zero and "No" left out of new entries. */
export function leadChanges(r: Pick<AuditRow, "changes" | "kind">, max = 4): AuditChange[] {
  const list = r.kind === "CREATED" ? r.changes.filter((c) => !["0", "0.00", "false"].includes(c.new ?? "")) : r.changes;
  return [...list].sort((a, b) => rank(a.field) - rank(b.field)).slice(0, max);
}
export const roleLabel = (r: string | null) => (r ? sentence(r.toLowerCase()) : "");

/** Entries from before migration 082 carry no old and new values. */
export const isOld = (r: Pick<AuditRow, "source">) => r.source !== "db";

export const CSV_HEADER = ["Date", "Time", "User", "Email", "Role", "What happened", "Type", "Entry", "Item of", "Details (before → after)", "Reason"];
export function csvRow(r: AuditRow): string[] {
  const t = istParts(r.at);
  return [t.date, t.time, r.user_name ?? "", r.user_email ?? "", roleLabel(r.user_role), kindInfo(r.kind).label, typeLabel(r.table_name), r.record_label ?? "",
          r.parent_table ? `${typeLabel(r.parent_table)} ${r.parent_label ?? ""}`.trim() : "", r.changes.map((c) => changeText(c, r.kind)).join("; "), r.reason ?? ""];
}

/** "Created by A on ...", "Last edited by B on ...": the answer in one line each, from the whole history of one record (newest first). */
export function lifeSummary(rows: AuditRow[]): { kind: string; label: string; row: AuditRow; times: number }[] {
  const order = ["CREATED", "EDITED", "APPROVED", "REJECTED", "POSTED", "CANCELLED", "DELETED", "RESTORED"];
  return order.flatMap((k) => {
    const hits = rows.filter((r) => r.kind === k);
    if (!hits.length) return [];
    return [{ kind: k, label: k === "EDITED" && hits.length > 1 ? "Last edited" : kindInfo(k).label, row: hits[0], times: hits.length }];
  });
}
