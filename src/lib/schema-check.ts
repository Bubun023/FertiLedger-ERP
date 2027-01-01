// One column (or table) that each recent migration added. System Check asks the live database for each of them, so a
// migration that was run on a different project, or not at all, shows up by name.
// A migration that adds only a read-only function: `rpc` = its name, callable without arguments.
export type SchemaProbe = { migration: string; what: string } & ({ table: string; column: string; rpc?: undefined } | { rpc: string });

export const SCHEMA_PROBES: SchemaProbe[] = [
  { migration: "061", what: "Sales returns and re-invoicing",            table: "sales_return_requests",      column: "id" },
  { migration: "062", what: "Farmer KYC privacy",                        table: "farmers",                    column: "has_full_aadhaar" },
  { migration: "063", what: "Anomaly reports and subsidy period lock",   table: "subsidy_period_closures",    column: "id" },
  { migration: "064", what: "Farmer KYC documents",                      table: "farmer_documents",           column: "id" },
  { migration: "065", what: "Company scheme settlements",                table: "scheme_claims",              column: "id" },
  { migration: "067", what: "Bank ledger accounts",                      table: "vw_bank_account_balance",    column: "gl_account_code" },
  { migration: "068", what: "GST registers",                             table: "vw_gst_sales_register",      column: "original_invoice_number" },
  { migration: "069", what: "Debit notes",                               table: "vw_purchase_returnable_lines", column: "invoice_id" },
  { migration: "071", what: "Party address, LOAs and MFMS ID",           table: "parties",                    column: "addr_village" },
  { migration: "071", what: "Farmer type and linked retailer",           table: "farmers",                    column: "farmer_type" },
  { migration: "072", what: "Units per case",                            table: "products",                   column: "units_per_case" },
  { migration: "072", what: "MFMS DD number on invoices",                table: "sales_invoices",             column: "mfms_dd_number" },
  { migration: "073", what: "Financial-year document numbers",           table: "document_series",            column: "prefix" },
  { migration: "074", what: "ACR limits",                                table: "acr_limits",                 column: "id" },
  { migration: "075", what: "MFMS receipt on invoices",                  table: "sales_invoices",             column: "mfms_receipt_ref" },
  { migration: "075", what: "Daily work and tasks",                      table: "work_tasks",                 column: "id" },
  { migration: "076", what: "Party approval and GST names",              table: "parties",                    column: "approval_status" },
  { migration: "076", what: "Party documents",                           table: "party_documents",            column: "id" },
  { migration: "077", what: "Receipt series and paper MR numbers",       table: "payment_receipts",           column: "receipt_purpose" },
  { migration: "077", what: "Cheque diary",                              table: "cheque_diary",               column: "id" },
  { migration: "078", what: "Credit limit approvals",                    table: "credit_approvals",           column: "invoice_id" },
  { migration: "079", what: "Tasks on sales orders",                     table: "sales_order_tasks",          column: "id" },
  { migration: "080", what: "Purchase requests",                         table: "purchase_requests",          column: "id" },
  { migration: "081", what: "Company allocations and liftings",          table: "company_allocations",        column: "id" },
  { migration: "082", what: "Full audit log",                            table: "audit_logs",                 column: "record_label" },
  { migration: "084", what: "Rights to edit, cancel and delete entries", table: "entry_rights",               column: "entry_type" },
  { migration: "085", what: "Rights on stock documents and master data", table: "stock_adjustments",          column: "cancel_reason" },
  { migration: "086", what: "Rights on gate passes, claims, returns and licences", table: "gate_passes",   column: "cancel_reason" },
  { migration: "087", what: "Credit warning and extra credit report",    table: "credit_excess",              column: "invoice_id" },
  { migration: "088", what: "Deliveries on challan, invoiced later",    table: "sale_challans",              column: "id" },
  { migration: "089", what: "Staff roles (Manager, CO-1/2, DO-1/2)",   table: "roles",                      column: "drafts_only" },
  { migration: "090", what: "Wholesale and retail licence per party",   table: "licences",                   column: "loa_level" },
  { migration: "091", what: "Wholesale and retail FMS ID",             table: "parties",                    column: "mfms_id_retail" },
  { migration: "093", what: "Receipts and payments in pages",          rpc: "rpt_receipts" },
  { migration: "094", what: "Tax invoices in pages",                  rpc: "rpt_sales_invoices" },
  { migration: "095", what: "Sales orders and quotations in pages",   rpc: "rpt_sales_quotations" },
  { migration: "096", what: "Purchase invoices and orders in pages",  rpc: "rpt_purchase_orders" },
  { migration: "097", what: "Purchase discounts, totals and round-off; accounts set up by themselves", table: "purchase_invoice_lines", column: "entered_total" },
  { migration: "098", what: "Purchase analytics; supplier is a company or a wholesaler", table: "parties", column: "supplier_kind" },
  { migration: "099", what: "Farmer sales and credit notes, page by page", rpc: "rpt_farmer_sales" },
  { migration: "100", what: "Cancel & reissue and sales returns, page by page", rpc: "rpt_return_requests" },
  { migration: "101", what: "Dates follow the Indian clock", rpc: "use_ist_dates" },   // users may not call it: "permission denied" = it is there
  { migration: "102", what: "Other distributors; Manager sees full Aadhaar", table: "parties", column: "is_distributor" },
  { migration: "103", what: "Parties list, page by page", rpc: "rpt_parties" },
  { migration: "104", what: "Farmers list, page by page", rpc: "rpt_farmers" },
  { migration: "105", what: "Search box for a customer on forms", rpc: "rpt_find_parties" },
];

export type ProbeStatus = "OK" | "MISSING" | "ERROR";

/** 42703 / 42P01: the database has no such column / table. PGRST202 / 204 / 205: the API does not know it. 42501: it exists. */
export function probeStatus(error: { code?: string } | null): ProbeStatus {
  if (!error || error.code === "42501") return "OK";
  return ["42703", "42P01", "PGRST202", "PGRST204", "PGRST205"].includes(error.code ?? "") ? "MISSING" : "ERROR";
}

/** "abcd" from https://abcd.supabase.co (the same id as in the Supabase dashboard's address bar). */
export function projectRef(url: string | undefined): string {
  try { return new URL(url ?? "").hostname.split(".")[0]; } catch { return "not set"; }
}
