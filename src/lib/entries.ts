// Edit / cancel / delete of entries (migration 084) and of stock documents and master data (085), gate passes, claims, return requests and licences (086) by user rights. Pure helpers shared by screens and actions.
type Kind = { type: string; name: string; one: string; edit: boolean; group: "Sales and accounts" | "Stock and transport" | "Master data"; master?: true;
  /** never a draft, so there is nothing to delete */ keep?: true };
export const ENTRY_TYPES = [
  { type: "sales_invoices",    name: "Sales invoices and counter memos", one: "invoice",          edit: true, group: "Sales and accounts" },
  { type: "sales_orders",      name: "Sales orders",                     one: "order",            edit: true, group: "Sales and accounts" },
  { type: "sales_quotations",  name: "Quotations",                       one: "quotation",        edit: true, group: "Sales and accounts" },
  { type: "credit_notes",      name: "Credit notes",                     one: "credit note",      edit: false, group: "Sales and accounts" },
  { type: "purchase_invoices", name: "Purchase invoices",                one: "purchase invoice", edit: true, group: "Sales and accounts" },
  { type: "purchase_orders",   name: "Purchase orders",                  one: "purchase order",   edit: true, group: "Sales and accounts" },
  { type: "purchase_returns",  name: "Debit notes",                      one: "debit note",       edit: false, group: "Sales and accounts" },
  { type: "payment_receipts",  name: "Receipts and payments",            one: "entry",            edit: true, group: "Sales and accounts" },
  { type: "journal_vouchers",  name: "Journal vouchers",                 one: "voucher",          edit: true, group: "Sales and accounts" },
  { type: "sales_return_requests", name: "Sales return requests",         one: "return request",   edit: true, group: "Sales and accounts", keep: true },
  { type: "memo_purchases",    name: "Memo purchases",                   one: "memo",             edit: true,  group: "Stock and transport" },
  { type: "stock_transfers",   name: "Stock transfers",                  one: "transfer",         edit: true,  group: "Stock and transport" },
  { type: "stock_adjustments", name: "Stock adjustments",                one: "adjustment",       edit: true,  group: "Stock and transport" },
  { type: "stock_journals",    name: "Stock journals",                   one: "stock journal",    edit: true,  group: "Stock and transport" },
  { type: "sale_challans",     name: "Deliveries on challan",            one: "challan",          edit: true,  group: "Stock and transport" },
  { type: "delivery_challans", name: "Delivery challans",                one: "challan",          edit: true,  group: "Stock and transport" },
  { type: "gate_passes",       name: "Gate passes",                      one: "gate pass",        edit: true,  group: "Stock and transport", keep: true },
  { type: "cf_claims",         name: "C&F claims",                       one: "claim",            edit: true,  group: "Stock and transport", keep: true },
  { type: "parties",           name: "Parties",                          one: "party",            edit: true,  group: "Master data", master: true },
  { type: "farmers",           name: "Farmers",                          one: "farmer",           edit: true,  group: "Master data", master: true },
  { type: "products",          name: "Products",                         one: "product",          edit: true,  group: "Master data", master: true },
  { type: "locations",         name: "Locations",                        one: "location",         edit: true,  group: "Master data", master: true },
  { type: "transporters",      name: "Transporters",                     one: "transporter",      edit: true,  group: "Master data", master: true },
  { type: "licences",          name: "Licences",                         one: "licence",          edit: true,  group: "Master data", master: true },
] as const satisfies readonly Kind[];
export type EntryType = (typeof ENTRY_TYPES)[number]["type"];
export type EntryRight = { edit: boolean; cancel: boolean; delete: boolean };
export type EntryRights = Record<EntryType, EntryRight>;
export const NO_RIGHT: EntryRight = { edit: false, cancel: false, delete: false };

/** The document an open form corrects. `seen` = updated_at when it was opened: somebody else's change in between is noticed. */
export type EntryForEdit = {
  id: string; number: string; status: string; seen: string;
  /** why stock, amounts and party can no longer be changed (only remarks, terms and the like) */
  blocker: string | null;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  header: Record<string, any>; lines: Record<string, any>[];
};

/** Entries that are cancelled but never deleted. */
export const isKept = (type: EntryType): boolean => (ENTRY_TYPES as readonly Kind[]).some((t) => t.type === type && t.keep);
export const isMaster = (type: EntryType): boolean => (ENTRY_TYPES as readonly Kind[]).some((t) => t.type === type && t.master);
/** Whoever added a record may finish it for half an hour without the edit right (the database checks who it was). */
export const justAdded = (createdAt: string | null | undefined, now = Date.now()): boolean => !!createdAt && now - Date.parse(createdAt) < 30 * 60_000;

const ENDED = ["CANCELLED", "CONVERTED", "FULLY_RECEIVED", "FULLY_INVOICED", "CLOSED", "DELIVERED", "RETURNED", "INVOICED"];
/** What the row's buttons may offer: the user's right and the state of the entry. Master data: "cancel" = archive, status ACTIVE / ARCHIVED. */
export function entryChoices(type: EntryType, status: string, right: EntryRight | undefined): EntryRight & { restore?: boolean } {
  const r = right ?? NO_RIGHT, live = !ENDED.includes(status) && !(type === "sales_return_requests" && status === "REJECTED");
  if (isMaster(type)) {
    const active = status !== "ARCHIVED";
    return { edit: r.edit && active, cancel: r.cancel && active, delete: r.delete, restore: r.cancel && !active };
  }
  return {
    edit: r.edit && live && ENTRY_TYPES.some((t) => t.type === type && t.edit),
    cancel: r.cancel && live,
    delete: r.delete && status === "DRAFT",
  };
}

/** Rights a user has when nobody set anything: the same rule as entry_right() in the database. */
export function defaultRight(role: string, type: EntryType): EntryRight {
  const all = role === "SUPER_ADMIN" || role === "BRANCH_ADMIN";
  return { edit: all && !!ENTRY_TYPES.find((t) => t.type === type)?.edit, cancel: all, delete: all && !isKept(type) };
}

/** "cancelled by Ravi on 26-12-2026: entered twice" */
export function cancelledText(row: { cancelled_by_name?: string | null; cancelled_at?: string | null; cancel_reason?: string | null }): string | null {
  if (!row.cancelled_at && !row.cancel_reason) return null;
  const on = row.cancelled_at ? new Date(row.cancelled_at).toLocaleDateString("en-GB", { timeZone: "Asia/Kolkata" }).replace(/\//g, "-") : null;
  return ["Cancelled", row.cancelled_by_name ? `by ${row.cancelled_by_name}` : null, on ? `on ${on}` : null].filter(Boolean).join(" ")
    + (row.cancel_reason ? `: ${row.cancel_reason}` : "");
}
