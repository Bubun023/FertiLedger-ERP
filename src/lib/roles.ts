// The roles of the company and what the screens need to know about them (migrations 005 and 089).
// What a role may really do is decided by the database; this only mirrors it.
export type RoleInfo = {
  name: string; label: string; what: string; color: string;
  /** passes the checks for these older roles too (roles.acts_as) */
  actsAs?: string[];
  /** makes drafts only (roles.drafts_only) */
  draftsOnly?: boolean;
  /** menu groups shown; without it, all of them */
  menu?: string[];
};

const COUNTER = ["Overview", "Master Data", "Sales", "Inventory", "Accounting", "Reports"];
const DATA = ["Overview", "Master Data", "Purchases", "C&F Management", "Sales", "Logistics", "Inventory", "Accounting", "Reports"];

export const ROLES: RoleInfo[] = [
  { name: "SUPER_ADMIN",    label: "Super Admin",    color: "bg-purple-100 text-purple-800",   what: "Everything, including users and their rights" },
  { name: "BRANCH_ADMIN",   label: "Branch Admin",   color: "bg-blue-100 text-blue-800",       what: "Everything except users' rights and full Aadhaar numbers" },
  { name: "MANAGER",        label: "Manager",        color: "bg-cyan-100 text-cyan-800",       what: "Posts and approves the daily work, may see full Aadhaar numbers; party, licence and cash-only approvals, users and month locks stay with an admin",
    actsAs: ["ACCOUNTANT", "SALES_MANAGER", "STOCK_MANAGER", "FMS_COMPLIANCE"] },
  { name: "CO_1",           label: "CO-1 (Counter Operator)", color: "bg-lime-100 text-lime-800", what: "Sales, receipts and farmers: posts them, and checks the drafts of CO-2", actsAs: ["SALES_MANAGER"], menu: COUNTER },
  { name: "DO_1",           label: "DO-1 (Data Operator)", color: "bg-yellow-100 text-yellow-800",   what: "Purchases, stock, sales and receipts: posts them, and checks the drafts of DO-2", actsAs: ["SALES_MANAGER", "STOCK_MANAGER"],
    menu: [...DATA, "GST", "FMS Compliance", "Bank"] },
  { name: "CO_2",           label: "CO-2 (new Counter Operator)", color: "bg-orange-100 text-orange-800", what: "Sales side, drafts only: a senior posts them", draftsOnly: true, menu: COUNTER },
  { name: "DO_2",           label: "DO-2 (new Data Operator)", color: "bg-orange-100 text-orange-800", what: "Sales and purchases, drafts only: a senior posts them", draftsOnly: true, menu: DATA.filter((g) => g !== "C&F Management") },
  { name: "ACCOUNTANT",     label: "Accountant",     color: "bg-teal-100 text-teal-700",       what: "Accounts, purchases, GST and bank; posts sales too" },
  { name: "SALES_MANAGER",  label: "Sales Manager",  color: "bg-amber-100 text-amber-800",     what: "Orders, sales and receipts" },
  { name: "STOCK_MANAGER",  label: "Stock Manager",  color: "bg-indigo-100 text-indigo-700",   what: "Stock, transfers, gate passes and goods receipts" },
  { name: "FMS_COMPLIANCE", label: "FMS Compliance", color: "bg-emerald-100 text-emerald-700", what: "FMS imports, reconciliation and subsidy" },
  { name: "VIEWER",         label: "Viewer",         color: "bg-slate-100 text-slate-600",     what: "Reads only" },
];
const info = (role: string | null | undefined) => ROLES.find((r) => r.name === role);

export function roleLabel(role: string | null | undefined): string {
  return !role ? "" : info(role)?.label ?? role.replace(/_/g, " ").toLowerCase().replace(/\b\w/g, (c) => c.toUpperCase());
}
export const roleColor = (role: string) => info(role)?.color ?? "bg-slate-100";
/** Mirrors has_any_role(): the role itself or one it acts as. */
export const hasRole = (role: string | null | undefined, names: string[]) => !!role && (names.includes(role) || !!info(role)?.actsAs?.some((a) => names.includes(a)));
export const isAdminRole = (role: string | null | undefined) => role === "SUPER_ADMIN" || role === "BRANCH_ADMIN";
export const isDraftsOnly = (role: string | null | undefined) => !!info(role)?.draftsOnly;

/** Pages a drafts-only user can do nothing on: they post at once or only move an entry on. */
const NOT_FOR_DRAFTS = ["/sales/counter", "/sales/returns", "/sales/credit", "/purchases/requests", "/purchases/allocations", "/inventory/adjustments", "/inventory/journals", "/accounting/accounts", "/accounting/settlements", "/accounting/cheques",
  "/sales/delivery-challans", "/logistics/challans"];
export function showInMenu(role: string | null | undefined, group: string, href: string): boolean {
  const r = info(role);
  if (r?.menu && !r.menu.includes(group)) return false;
  return !(r?.draftsOnly && NOT_FOR_DRAFTS.includes(href));
}
