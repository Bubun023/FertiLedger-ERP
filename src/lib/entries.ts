// Edit / cancel / delete of entries by user rights (migration 084). Pure helpers shared by screens and actions.
export const ENTRY_TYPES = [
  { type: "sales_invoices",    name: "Sales invoices and counter memos", one: "invoice",          edit: true },
  { type: "sales_orders",      name: "Sales orders",                     one: "order",            edit: true },
  { type: "sales_quotations",  name: "Quotations",                       one: "quotation",        edit: true },
  { type: "credit_notes",      name: "Credit notes",                     one: "credit note",      edit: false },
  { type: "purchase_invoices", name: "Purchase invoices",                one: "purchase invoice", edit: true },
  { type: "purchase_orders",   name: "Purchase orders",                  one: "purchase order",   edit: true },
  { type: "purchase_returns",  name: "Debit notes",                      one: "debit note",       edit: false },
  { type: "payment_receipts",  name: "Receipts and payments",            one: "entry",            edit: true },
  { type: "journal_vouchers",  name: "Journal vouchers",                 one: "voucher",          edit: true },
] as const;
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

const ENDED = ["CANCELLED", "CONVERTED", "FULLY_RECEIVED", "FULLY_INVOICED", "CLOSED"];
/** What the row's buttons may offer: the user's right and the state of the entry. */
export function entryChoices(type: EntryType, status: string, right: EntryRight | undefined): EntryRight {
  const r = right ?? NO_RIGHT, live = !ENDED.includes(status);
  return {
    edit: r.edit && live && ENTRY_TYPES.some((t) => t.type === type && t.edit),
    cancel: r.cancel && live,
    delete: r.delete && status === "DRAFT",
  };
}

/** Rights a user has when nobody set anything: the same rule as entry_right() in the database. */
export function defaultRight(role: string, type: EntryType): EntryRight {
  const all = role === "SUPER_ADMIN" || role === "BRANCH_ADMIN";
  return { edit: all && !!ENTRY_TYPES.find((t) => t.type === type)?.edit, cancel: all, delete: all };
}

/** "cancelled by Ravi on 26-12-2026: entered twice" */
export function cancelledText(row: { cancelled_by_name?: string | null; cancelled_at?: string | null; cancel_reason?: string | null }): string | null {
  if (!row.cancelled_at && !row.cancel_reason) return null;
  const on = row.cancelled_at ? new Date(row.cancelled_at).toLocaleDateString("en-GB", { timeZone: "Asia/Kolkata" }).replace(/\//g, "-") : null;
  return ["Cancelled", row.cancelled_by_name ? `by ${row.cancelled_by_name}` : null, on ? `on ${on}` : null].filter(Boolean).join(" ")
    + (row.cancel_reason ? `: ${row.cancel_reason}` : "");
}
