"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { signOutAction } from "@/actions/auth";
import { ListChecks, LogOut, ChevronRight, Menu } from "lucide-react";
import { cn } from "@/lib/utils";
import { NAV_GROUPS } from "./Sidebar";

// Build a readable breadcrumb from the URL pathname
function buildBreadcrumbs(pathname: string): string[] {
  const segments = pathname.split("/").filter(Boolean);
  if (segments.length === 0) return ["Dashboard"];

  const labels: Record<string, string> = {
    "master-data":   "Master Data",
    "daily":         "Daily Work",
    "system-check":  "System Check",
    "parties":       "Parties",
    "farmers":       "Farmers",
    "products":      "Products",
    "locations":     "Locations",
    "licences":      "Licences",
    "purchases":     "Purchases",
    "orders":        "Orders",
    "requests":      "Purchase Requests",
    "grn":           "Goods Receipts",
    "invoices":      "Invoices",
    "memo":          "Memo",
    "cf-management": "C&F Management",
    "stock":         "Stock",
    "withdrawals":   "Withdrawals",
    "gate-passes":   "Gate Passes",
    "sales":         "Sales",
    "quotations":    "Quotations",
    "delivery-challans": "Delivery Challans",
    "credit-notes":  "Credit / Debit Notes",
    "inventory":     "Inventory",
    "ledger":        "Ledger",
    "batches":       "Batches",
    "transfers":     "Transfers",
    "adjustments":   "Adjustments",
    "accounting":    "Accounting",
    "accounts":      "Accounts",
    "vouchers":      "Vouchers",
    "receipts":      "Receipts",
    cheques: "Cheque Diary",
    credit: "Credit Control",
    "settlements":   "Settlements",
    "ar":            "AR — Receivables",
    "ap":            "AP — Payables",
    "trial-balance": "Trial Balance",
    "gst":           "GST",
    "sales-register":   "Sales Register",
    "purchase-register":"Purchase Register",
    "gstr1":         "GSTR-1",
    "gstr3b":        "GSTR-3B",
    "gstr2b":        "GSTR-2B Reconciliation",
    "fms":           "FMS Compliance",
    "import":        "Import FMS Data",
    "reconciliation":"Reconciliation",
    "reissue":       "Cancel & Reissue",
    "bank":          "Bank",
    "statements":    "Statements",
    "reports":       "Reports",
    "admin":         "Administration",
    "agri":          "Agri Compliance",
    "logistics":     "Logistics",
    "users":         "Users & Roles",
    "audit":         "Audit Log",
    "periods":       "Period Locks",
    "settings":      "Settings",
  };

  // the page itself is called what the menu calls it
  const item = NAV_GROUPS.flatMap((g) => g.items).find((i) => i.href === pathname);
  return segments.map((s, i) => (i === segments.length - 1 && item ? item.label : labels[s] ?? s));
}

export default function Topbar({ menuOpen, onMenu }: { menuOpen: boolean; onMenu: () => void }) {
  const pathname = usePathname();
  const crumbs = buildBreadcrumbs(pathname);

  return (
    <header
      className={cn(
        "fixed top-0 right-0 left-0 z-30 lg:left-[var(--sidebar-width)]",
        "h-[var(--topbar-height)]",
        "bg-surface-card border-b border-surface-border",
        "flex items-center justify-between gap-2 px-2 sm:px-4 lg:px-6",
        "shadow-[0_1px_0_0_rgba(0,0,0,0.05)]"
      )}
    >
      <button type="button" onClick={onMenu} aria-label="Open menu" aria-expanded={menuOpen} aria-controls="sidebar"
        className="shrink-0 rounded-md p-2.5 text-ink hover:bg-surface-subtle lg:hidden"><Menu className="h-5 w-5" /></button>
      {/* Breadcrumbs: only the page's own name on a phone */}
      <nav aria-label="Breadcrumb" className="min-w-0 flex-1">
        <ol className="flex items-center gap-1.5 text-sm">
          {crumbs.map((crumb, i) => (
            <li key={i} className={cn("items-center gap-1.5", i === crumbs.length - 1 ? "flex min-w-0" : "hidden sm:flex")}>
              {i > 0 && (
                <ChevronRight className="hidden w-3.5 h-3.5 shrink-0 text-ink-faint sm:block" />
              )}
              <span
                className={cn(
                  i === crumbs.length - 1
                    ? "truncate font-medium text-ink"
                    : "text-ink-muted"
                )}
              >
                {crumb}
              </span>
            </li>
          ))}
        </ol>
      </nav>

      {/* Right actions */}
      <div className="flex shrink-0 items-center gap-1 sm:gap-2">
        {/* what is waiting to be done */}
        <Link href="/daily" title="Daily Work" aria-label="Daily Work: what is waiting to be done"
          className="rounded-md p-2 text-ink-muted transition-colors hover:bg-surface-subtle hover:text-ink">
          <ListChecks className="h-5 w-5" strokeWidth={1.75} />
        </Link>

        {/* Divider */}
        <div className="hidden sm:block w-px h-5 bg-surface-border mx-1" />

        {/* Sign out */}
        <form action={signOutAction}>
          <button
            id="btn-signout"
            type="submit"
            aria-label="Sign out"
            className="flex items-center gap-1.5 px-3 py-1.5 text-sm text-ink-muted hover:text-danger-600 hover:bg-danger-50 rounded-md transition-colors"
          >
            <LogOut className="w-4 h-4" strokeWidth={1.75} />
            <span className="hidden sm:inline">Sign out</span>
          </button>
        </form>
      </div>
    </header>
  );
}
