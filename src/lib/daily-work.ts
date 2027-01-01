// Shared by the Daily Work screen and its actions (migration 075).
export const DAILY_TABS = ["checklist", "drafts", "mfms", "orders", "tasks", "export"] as const;
export type DailyTab = (typeof DAILY_TABS)[number];
export type Recurrence = "DAILY" | "WEEKLY" | "MONTHLY" | "QUARTERLY" | "ONCE";
export type TaskPriority = "CRITICAL" | "HIGH" | "MEDIUM" | "LOW";
export type TaskTag = "INVENTORY" | "COMPLIANCE" | "FINANCIAL" | "SALES" | "OTHER";

/** Today in India, whatever the server's clock zone. */
export function istToday(now: Date = new Date()): string {
  return new Date(now.getTime() + 5.5 * 3600_000).toISOString().slice(0, 10);
}
const shift = (iso: string, days: number) => new Date(Date.parse(`${iso}T00:00:00Z`) + days * 864e5).toISOString().slice(0, 10);

/** Suggestions for a task on a sales order (any text can be typed). */
export const ORDER_TASK_IDEAS = ["Collect the payment", "Arrange a vehicle", "Load and deliver the goods", "Enter the MFMS DD number", "Get the MFMS receipt",
  "Send the invoice to the party", "Bring stock from another godown"];
export function dueLabel(due: string, today: string): string {
  const d = Math.round((Date.parse(due) - Date.parse(today)) / 864e5);
  if (d < 0) return d === -1 ? "1 day late" : `${-d} days late`;
  return d === 0 ? "Due today" : d === 1 ? "Due tomorrow" : `Due ${due.split("-").reverse().join("/")}`;
}
/** Mirrors set_order_task_status: the person it is given to, whoever added it, an admin; anyone when given to nobody. */
export function mayCloseTask(t: { assigned_to: string | null; created_by: string | null }, me: { userId: string; isAdmin: boolean; canWrite: boolean }): boolean {
  return me.canWrite && (!t.assigned_to || t.assigned_to === me.userId || t.created_by === me.userId || me.isAdmin);
}

/** Quick ranges for the sales export; weeks run Monday to Sunday. */
export function exportRanges(today: string): { label: string; from: string; to: string }[] {
  const dow = (new Date(`${today}T00:00:00Z`).getUTCDay() + 6) % 7;     // Monday = 0
  const monday = shift(today, -dow);
  const first = `${today.slice(0, 7)}-01`;
  const lastMonthEnd = shift(first, -1);
  return [
    { label: "Today",      from: today, to: today },
    { label: "Yesterday",  from: shift(today, -1), to: shift(today, -1) },
    { label: "This week",  from: monday, to: today },
    { label: "Last week",  from: shift(monday, -7), to: shift(monday, -1) },
    { label: "This month", from: first, to: today },
    { label: "Last month", from: `${lastMonthEnd.slice(0, 7)}-01`, to: lastMonthEnd },
  ];
}

/** The company's existing task calendar (SB-TASK CALENDER), added with one button. */
export const STANDARD_TASKS: { name: string; description: string; recurrence: Recurrence; priority: TaskPriority; tag: TaskTag }[] = [
  { name: "Bank statement entry",                   description: "Import the bank statements",            recurrence: "DAILY",   priority: "HIGH",   tag: "FINANCIAL" },
  { name: "Cash book update",                       description: "",                                      recurrence: "DAILY",   priority: "HIGH",   tag: "FINANCIAL" },
  { name: "Sales submitted to admin",               description: "Send the sales export for the week",    recurrence: "WEEKLY",  priority: "HIGH",   tag: "COMPLIANCE" },
  { name: "Company balance report",                 description: "",                                      recurrence: "WEEKLY",  priority: "MEDIUM", tag: "FINANCIAL" },
  { name: "Purchase match",                         description: "Match purchases with GSTR-2B",          recurrence: "MONTHLY", priority: "HIGH",   tag: "COMPLIANCE" },
  { name: "Purchases submitted to admin",           description: "",                                      recurrence: "MONTHLY", priority: "HIGH",   tag: "COMPLIANCE" },
  { name: "Company statement submitted to admin",   description: "",                                      recurrence: "MONTHLY", priority: "HIGH",   tag: "COMPLIANCE" },
  { name: "Purchase debit / credit notes submitted to admin", description: "",                            recurrence: "MONTHLY", priority: "HIGH",   tag: "COMPLIANCE" },
  { name: "Bank resolution submitted to admin",     description: "",                                      recurrence: "MONTHLY", priority: "HIGH",   tag: "COMPLIANCE" },
];

/** Where each kind of draft is checked and posted (rpt_open_drafts). */
export const DRAFT_KINDS: Record<string, { name: string; href: string }> = {
  sales_invoices:    { name: "Sales invoice",     href: "/sales/invoices?status=DRAFT" },
  sales_orders:      { name: "Sales order",       href: "/sales/orders?status=DRAFT" },
  sales_quotations:  { name: "Quotation",         href: "/sales/quotations?status=DRAFT" },
  farmer_sales:      { name: "Farmer sale",       href: "/sales/memo?show=waiting" },
  credit_notes:      { name: "Credit note",       href: "/sales/credit-notes?status=DRAFT" },
  sale_challans:     { name: "Challan",           href: "/sales/challans?tab=drafts" },
  payment_receipts:  { name: "Receipt / payment", href: "/accounting/receipts?status=DRAFT" },
  journal_vouchers:  { name: "Journal voucher",   href: "/accounting/vouchers?status=DRAFT" },
  purchase_invoices: { name: "Purchase invoice",  href: "/purchases/invoices?status=DRAFT" },
  purchase_orders:   { name: "Purchase order",    href: "/purchases/orders?status=DRAFT" },
  memo_purchases:    { name: "Memo purchase",     href: "/purchases/memo" },
  purchase_returns:  { name: "Debit note",        href: "/purchases/returns" },
  stock_transfers:   { name: "Stock transfer",    href: "/logistics/transfers" },
  delivery_challans: { name: "Delivery challan",  href: "/logistics/challans" },
};

export const CHECKLIST: { item: string; label: string; href: string; tab?: "drafts" | "mfms" | "orders" | "tasks"; urgent?: boolean }[] = [
  { item: "ORDERS_OVERDUE",     label: "Orders past their date, not invoiced or carried over", href: "/daily?tab=orders", tab: "orders", urgent: true },
  { item: "STAFF_DRAFTS",       label: "Drafts of CO-2 / DO-2 to check and post",               href: "/daily?tab=drafts", tab: "drafts", urgent: true },
  { item: "ORDER_TASKS",        label: "Order tasks due today or late",                        href: "/daily?tab=tasks",  tab: "tasks",  urgent: true },
  { item: "CHALLANS_TO_INVOICE", label: "Goods delivered on challan, not invoiced yet",       href: "/sales/challans", urgent: true },
  { item: "DRAFT_CHALLANS",     label: "Challans entered but not taken out of stock",          href: "/sales/challans?tab=drafts", urgent: true },
  { item: "MFMS_DD",            label: "Fertilizer invoices without an MFMS DD number",        href: "/daily?tab=mfms",   tab: "mfms",   urgent: true },
  { item: "MFMS_RECEIPT",       label: "Dealer sales waiting for the MFMS receipt",            href: "/daily?tab=mfms",   tab: "mfms" },
  { item: "PURCHASE_REQUESTS",  label: "Purchase requests waiting for approval",               href: "/purchases/requests", urgent: true },
  { item: "REQUESTS_TO_ORDER",  label: "Approved purchase requests not ordered yet",           href: "/purchases/requests" },
  { item: "ORDERS_SHORT",       label: "Fertilizer orders without enough stock or allocation", href: "/purchases/allocations?tab=short", urgent: true },
  { item: "ALLOCATIONS_TO_APPROVE", label: "Company allocations waiting for approval",         href: "/purchases/allocations?tab=approve", urgent: true },
  { item: "ALLOCATIONS_TO_LIFT", label: "Company allocations still to be lifted",              href: "/purchases/allocations?tab=lift" },
  { item: "COMPANY_DOCS",       label: "Lifted goods without the company's invoice or MFMS reference", href: "/purchases/allocations?tab=papers" },
  { item: "DRAFT_SALES",        label: "Sales invoices from earlier days still in draft",      href: "/sales/invoices?status=DRAFT" },
  { item: "DRAFT_FARMER_SALES", label: "Farmer sales from earlier days not posted yet",        href: "/sales/memo?show=waiting" },
  { item: "DRAFT_PURCHASES",    label: "Purchase invoices from earlier days still in draft",   href: "/purchases/invoices?status=DRAFT" },
  { item: "DRAFT_RECEIPTS",     label: "Receipts and payments from earlier days still in draft", href: "/accounting/receipts?status=DRAFT" },
  { item: "CREDIT_HOLDS",       label: "Invoices of cash-only customers, to approve",          href: "/sales/credit", urgent: true },
  { item: "CHEQUES_TO_DEPOSIT", label: "Cheques in hand to deposit",                         href: "/accounting/cheques", urgent: true },
  { item: "CHEQUES_UNCLEARED",  label: "Deposited cheques not marked cleared or returned",    href: "/accounting/cheques?tab=deposited" },
  { item: "RECEIPTS_UNIDENTIFIED", label: "Money received from a payer not known yet",         href: "/accounting/receipts?show=unidentified" },
  { item: "BANK_UNMATCHED",     label: "Bank statement lines not matched",                     href: "/bank/reconciliation" },
  { item: "IN_TRANSIT",         label: "Stock transfers on the road",                          href: "/logistics/transfers" },
  { item: "MEMO_UNBILLED",      label: "Memo purchases with no invoice after 30 days",         href: "/purchases/memo" },
  { item: "LOA_EXPIRED",        label: "Party LOAs that have expired",                         href: "/reports/licence-check", urgent: true },
  { item: "LOA_EXPIRING",       label: "Party LOAs expiring in the next 30 days",              href: "/reports/licence-check" },
];
