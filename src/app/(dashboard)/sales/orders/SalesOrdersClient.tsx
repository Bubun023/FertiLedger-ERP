"use client";

import { Fragment, useEffect, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import {
  Plus,
  Search,
  X,
  Trash2,
  CheckCircle,
  XCircle,
  ShoppingCart,
  ChevronDown,
  ChevronRight,
  Lock,
  Unlock,
  Split,
  ReceiptText,
  PackageCheck,
} from "lucide-react";
import { formatDate, formatCurrency } from "@/lib/utils";
import type { FormLookups } from "@/actions/lookups";
import OrderTasks, { type TaskViewer } from "@/components/sales/OrderTasks";
import CreditNotice from "@/components/sales/CreditNotice";
import LookupSelect, { partyOptions, locationOptions, productOptions } from "@/components/forms/LookupSelect";
import EntryActions from "@/components/entries/EntryActions";
import { useEntryEdit, correctedToast, EditBanner, EntryNote } from "@/components/entries/useEntryEdit";
import type { EntryForEdit, EntryRight } from "@/lib/entries";
import { istToday } from "@/lib/daily-work";
import { toast } from "sonner";
import {
  createSalesOrder,
  confirmSalesOrder,
  reserveSalesOrder,
  releaseSalesOrderReservation,
  closeSalesOrder,
  type ReservationResult,
} from "@/actions/sales-orders";
import { describeSplit, needsSplit, splitLine } from "@/lib/case-split";
import { useDraftsOnly } from "@/components/layout/StaffRole";

// ─── Types ────────────────────────────────────────────────────────────────────

type SOStatus =
  | "DRAFT"
  | "CONFIRMED"
  | "PARTIALLY_INVOICED"
  | "FULLY_INVOICED"
  | "PARTIALLY_DELIVERED"
  | "FULLY_DELIVERED"
  | "CLOSED"
  | "CANCELLED";

interface SO {
  id: string;
  order_number: string;
  order_date: string;
  delivery_date: string | null;
  status: SOStatus;
  customer_id: string;
  customer_name: string;
  customer_gstin: string | null;
  customer_phone: string | null;
  parties: { name: string; display_name: string | null } | null;
  from_location: string | null;
  sales_order_lines: SOLine[] | null;
  is_credit_sale: boolean;
  advance_received: number;
  payment_terms_days: number | null;
  total_taxable_amount: number;
  total_gst_amount: number;
  total_amount: number;
  created_at: string;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
}

interface SOLine {
  id: string; line_no: number; product_id: string; description: string | null;
  ordered_qty: number; invoiced_qty: number; pending_qty: number; reserved_qty: number;
  unit_of_measure: string; location_id: string | null; is_closed: boolean;
  products: { name: string; units_per_case: number | null } | null;
  locations: { name: string } | null;
}

interface LineItem {
  /** the stored item this row corrects */
  row_id?: string;
  location_id: string;
  product_id: string;
  description: string;
  ordered_qty: number | "";
  unit_of_measure: string;
  unit_price: number | "";
  discount_percent: number | "";
  gst_rate: number | "";
}

const EMPTY_LINE: LineItem = {
  location_id: "",
  product_id: "",
  description: "",
  ordered_qty: "",
  unit_of_measure: "KG",
  unit_price: "",
  discount_percent: 0,
  gst_rate: 18,
};

// ─── Status config ─────────────────────────────────────────────────────────────

const STATUS_LABELS: Record<SOStatus, string> = {
  DRAFT: "Draft",
  CONFIRMED: "Confirmed",
  PARTIALLY_INVOICED: "Partially Invoiced",
  FULLY_INVOICED: "Fully Invoiced",
  PARTIALLY_DELIVERED: "Partially Delivered",
  FULLY_DELIVERED: "Fully Delivered",
  CLOSED: "Closed",
  CANCELLED: "Cancelled",
};

const statusBadgeClass = (status: SOStatus): string => {
  switch (status) {
    case "DRAFT":
      return "badge badge-warning";
    case "CONFIRMED":
      return "badge badge-info";
    case "PARTIALLY_INVOICED":
      return "badge bg-amber-100 text-amber-700 border border-amber-200";
    case "FULLY_INVOICED":
      return "badge badge-success";
    case "PARTIALLY_DELIVERED":
      return "badge bg-orange-100 text-orange-700 border border-orange-200";
    case "FULLY_DELIVERED":
      return "badge badge-success";
    case "CLOSED":
      return "badge bg-gray-100 text-gray-600 border border-gray-200";
    case "CANCELLED":
      return "badge badge-danger";
    default:
      return "badge";
  }
};

const FILTER_PILLS: { label: string; value: SOStatus | "ALL" }[] = [
  { label: "All", value: "ALL" },
  { label: "Draft", value: "DRAFT" },
  { label: "Confirmed", value: "CONFIRMED" },
  { label: "Partially Invoiced", value: "PARTIALLY_INVOICED" },
  { label: "Fully Invoiced", value: "FULLY_INVOICED" },
  { label: "Closed", value: "CLOSED" },
  { label: "Cancelled", value: "CANCELLED" },
];

// ─── Line item math ────────────────────────────────────────────────────────────

function calcLine(item: LineItem) {
  const qty = Number(item.ordered_qty) || 0;
  const price = Number(item.unit_price) || 0;
  const disc = Number(item.discount_percent) || 0;
  const gst = Number(item.gst_rate) || 0;
  const taxable = qty * price * (1 - disc / 100);
  const gstAmt = taxable * (gst / 100);
  return { taxable, gstAmt, total: taxable + gstAmt };
}

function calcTotals(lines: LineItem[]) {
  return lines.reduce(
    (acc, l) => {
      const { taxable, gstAmt, total } = calcLine(l);
      acc.taxable += taxable;
      acc.gst += gstAmt;
      acc.total += total;
      return acc;
    },
    { taxable: 0, gst: 0, total: 0 }
  );
}

// ─── Main Component ───────────────────────────────────────────────────────────

export default function SalesOrdersClient({
  initialOrders,
  lookups,
  openTasks,
  people,
  me,
  initialOrderId,
  right,
}: {
  initialOrders: SO[];
  lookups: FormLookups;
  openTasks: { so_id: string; late: boolean }[];
  people: { id: string; name: string }[];
  me: TaskViewer;
  /** arriving from a task (?order=<id>): show that order, opened */
  initialOrderId?: string;
  /** may this user edit / cancel / delete orders (migration 084) */
  right: EntryRight;
}) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const [orders, setOrders] = useState<SO[]>(initialOrders);
  useEffect(() => setOrders(initialOrders), [initialOrders]);
  const [expanded, setExpanded] = useState<string | null>(initialOrderId ?? null);
  const [lastResult, setLastResult] = useState<ReservationResult | null>(null);
  const counter = lookups.locations.find((l) => l.isRetailCounter) ?? null;
  const [activeFilter, setActiveFilter] = useState<SOStatus | "ALL">("ALL");
  const [search, setSearch] = useState(initialOrders.find((o) => o.id === initialOrderId)?.order_number ?? "");
  const [slideOpen, setSlideOpen] = useState(false);
  const [isPending, startTransition] = useTransition();

  // ── Form state ──
  const [customerId, setCustomerId] = useState("");
  const [customerName, setCustomerName] = useState("");
  const [customerGstin, setCustomerGstin] = useState("");
  const [customerPhone, setCustomerPhone] = useState("");
  const [orderDate, setOrderDate] = useState(
    istToday()
  );
  const [deliveryDate, setDeliveryDate] = useState("");
  const [fromLocation, setFromLocation] = useState("");
  const [isCreditSale, setIsCreditSale] = useState(false);
  const [paymentTermsDays, setPaymentTermsDays] = useState<number | "">("");
  const [advanceReceived, setAdvanceReceived] = useState<number | "">(0);
  const [referenceNo, setReferenceNo] = useState("");
  const [narration, setNarration] = useState("");
  const [lines, setLines] = useState<LineItem[]>([{ ...EMPTY_LINE }]);
  const edit = useEntryEdit("sales_orders");

  // ── Filter & search ──
  const filtered = orders.filter((o) => {
    const matchStatus = activeFilter === "ALL" || o.status === activeFilter;
    const q = search.toLowerCase();
    const matchSearch =
      !q ||
      o.order_number.toLowerCase().includes(q) ||
      (o.parties?.display_name ?? o.customer_name ?? "").toLowerCase().includes(q);
    return matchStatus && matchSearch;
  });

  // ── Line item helpers ──
  const updateLine = (idx: number, patch: Partial<LineItem>) => {
    setLines((prev) => prev.map((l, i) => (i === idx ? { ...l, ...patch } : l)));
  };
  const pickProduct = (idx: number, productId: string) => {
    const p = lookups.products.find((x) => x.id === productId);
    setLines((prev) => prev.map((l, i) => i !== idx ? l : !p ? { ...l, product_id: productId } : {
      ...l, product_id: productId, description: l.description || p.name, unit_of_measure: p.uom || l.unit_of_measure,
      gst_rate: p.gstRate, unit_price: l.unit_price === "" || l.unit_price === 0 ? p.price : l.unit_price,
    }));
  };
  const pickCustomer = (id: string) => {
    setCustomerId(id);
    const c = lookups.parties.find((x) => x.id === id);
    if (c) { setCustomerName(c.name); setCustomerGstin(c.gstin ?? ""); }
  };
  const addLine = () => setLines((prev) => [...prev, { ...EMPTY_LINE }]);
  // full cases stay at the line's (godown) location, the loose units go to the retail counter
  const splitAt = (idx: number) => {
    const l = lines[idx];
    const p = lookups.products.find((x) => x.id === l.product_id);
    if (!counter || !p) return;
    const parts = splitLine({ ...l, qty: Number(l.ordered_qty) || 0, locationId: l.location_id || fromLocation },
                            p.unitsPerCase, counter.id);
    if (parts.length < 2) return;
    setLines((prev) => [
      ...prev.slice(0, idx),
      ...parts.map(({ qty, locationId, ...rest }, i) => ({ ...rest, row_id: i === 0 ? rest.row_id : undefined, ordered_qty: qty, location_id: locationId === fromLocation ? "" : locationId })),
      ...prev.slice(idx + 1),
    ]);
  };
  const removeLine = (idx: number) =>
    setLines((prev) => prev.filter((_, i) => i !== idx));

  const totals = calcTotals(lines);

  // ── Reset form ──
  const resetForm = () => {
    setCustomerId("");
    setCustomerName("");
    setCustomerGstin("");
    setCustomerPhone("");
    setOrderDate(istToday());
    setDeliveryDate("");
    setFromLocation("");
    setIsCreditSale(false);
    setPaymentTermsDays("");
    setAdvanceReceived(0);
    setReferenceNo("");
    setNarration("");
    setLines([{ ...EMPTY_LINE }]);
    edit.close();
  };
  const closeForm = () => { setSlideOpen(false); if (edit.entry) resetForm(); };

  // ── Correct an order ──
  const fillFrom = (e: EntryForEdit) => {
    const h = e.header, num = (v: unknown) => (v === null || v === undefined ? "" : Number(v));
    setCustomerId(h.customer_id ?? ""); setCustomerName(h.customer_name || lookups.parties.find((p) => p.id === h.customer_id)?.name || ""); setCustomerGstin(h.customer_gstin ?? ""); setCustomerPhone(h.customer_phone ?? "");
    setOrderDate(h.order_date); setDeliveryDate(h.delivery_date ?? ""); setFromLocation(h.from_location ?? "");
    setIsCreditSale(!!h.is_credit_sale); setPaymentTermsDays(num(h.payment_terms_days)); setAdvanceReceived(num(h.advance_received));
    setReferenceNo(h.reference_no ?? ""); setNarration(h.narration ?? "");
    setLines(e.lines.map((l) => ({
      row_id: l.id, location_id: l.location_id ?? "", product_id: l.product_id, description: l.description ?? "", ordered_qty: num(l.ordered_qty),
      unit_of_measure: l.unit_of_measure, unit_price: num(l.unit_price), discount_percent: num(l.discount_percent), gst_rate: num(l.gst_rate),
    })));
    setSlideOpen(true);
  };

  // ── Submit new order ──
  const handleCreate = (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const fd = new FormData();
    fd.append("customer_id", customerId);
    fd.append("customer_name", customerName);
    fd.append("customer_gstin", customerGstin);
    fd.append("customer_phone", customerPhone);
    fd.append("order_date", orderDate);
    fd.append("delivery_date", deliveryDate);
    fd.append("from_location", fromLocation);
    fd.append("is_credit_sale", String(isCreditSale));
    fd.append("payment_terms_days", String(paymentTermsDays));
    fd.append("advance_received", String(advanceReceived));
    fd.append("reference_no", referenceNo);
    fd.append("narration", narration);
    if (!edit.apply(fd)) return;
    fd.append("lines", JSON.stringify(lines.map(({ row_id, ...l }) => ({
      ...l,
      id: row_id,
      ordered_qty: Number(l.ordered_qty) || 0,
      unit_price: Number(l.unit_price) || 0,
      discount_percent: Number(l.discount_percent) || 0,
      gst_rate: Number(l.gst_rate) || 0,
    }))));

    startTransition(async () => {
      const result = await createSalesOrder(undefined as never, fd);
      if (result?.error) {
        toast.error(result.error);
      } else {
        if (result.corrected) correctedToast(result.soNumber);
        else toast.success(`Sales order ${result.soNumber ?? ""} saved as a draft. Confirm it to hold the stock.`);
        setSlideOpen(false);
        resetForm();
        router.refresh();
      }
    });
  };

  // ── Confirm / reserve again: show what could be held ──
  const handleReserve = (id: string, confirmFirst: boolean) => {
    startTransition(async () => {
      const res = confirmFirst ? await confirmSalesOrder(id) : await reserveSalesOrder(id);
      if (!res.success) { toast.error(res.error); return; }
      setLastResult(res.result);
      setExpanded(id);
      if (res.result.fully_reserved) toast.success(`${res.result.order_number}: all stock reserved`);
      else toast.warning(`${res.result.order_number}: some stock is short. See the lines below.`);
      router.refresh();
    });
  };

  const runAndRefresh = (fn: () => Promise<{ success?: boolean; error?: string }>, ok: string, ask?: string) => {
    if (ask && !confirm(ask)) return;
    startTransition(async () => {
      const result = await fn();
      if (result?.error) toast.error(result.error);
      else { toast.success(ok); router.refresh(); }
    });
  };
  const handleRelease = (o: SO) => runAndRefresh(() => releaseSalesOrderReservation(o.id), `${o.order_number}: reservation released`,
    `Release the stock held for ${o.order_number}? Other sales can then use it.`);
  const handleClose = (o: SO) => runAndRefresh(() => closeSalesOrder(o.id), `${o.order_number} closed`,
    `Close ${o.order_number}? Nothing more will be invoiced against it and its reserved stock is released.`);

  // ─────────────────────────────────────────────────────────────────────────────
  return (
    <div className="space-y-6">
      {/* Header */}
      <div className="flex items-center justify-between">
        <div>
          <h1 className="page-title">Sales Orders</h1>
          <p className="page-subtitle">Manage and track all sales orders</p>
        </div>
        <button
          onClick={() => { if (edit.entry) resetForm(); setSlideOpen(true); }}
          className="flex items-center gap-2 rounded-lg bg-navy-950 px-4 py-2 text-sm font-medium text-white hover:bg-navy-900 transition-colors"
        >
          <Plus className="h-4 w-4" />
          New Order
        </button>
      </div>

      {/* Filter pills */}
      <div className="flex flex-wrap gap-2">
        {FILTER_PILLS.map((pill) => (
          <button
            key={pill.value}
            onClick={() => setActiveFilter(pill.value)}
            className={`rounded-full px-3 py-1 text-xs font-medium border transition-colors ${
              activeFilter === pill.value
                ? "bg-navy-950 text-white border-navy-950"
                : "border-surface-border text-ink-muted hover:bg-surface-subtle"
            }`}
          >
            {pill.label}
          </button>
        ))}
      </div>

      {/* Search */}
      <div className="relative w-full max-w-sm">
        <Search className="absolute left-3 top-1/2 -translate-y-1/2 h-4 w-4 text-ink-faint" />
        <input
          type="text"
          placeholder="Search order no. or customer…"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          className="w-full rounded-lg border border-surface-border bg-white py-2 pl-9 pr-4 text-sm text-ink-muted placeholder:text-ink-faint focus:outline-none focus:ring-2 focus:ring-navy-950/20"
        />
      </div>

      {/* Table */}
      <div className="card overflow-hidden p-0">
        {filtered.length === 0 ? (
          <div className="flex flex-col items-center justify-center gap-3 py-20 text-ink-faint">
            <ShoppingCart className="h-10 w-10 opacity-40" />
            <p className="text-sm">No sales orders found</p>
          </div>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-surface-border bg-surface-subtle">
                  <th className="px-4 py-3 text-left font-medium text-ink-muted">Order No.</th>
                  <th className="px-4 py-3 text-left font-medium text-ink-muted">Date</th>
                  <th className="px-4 py-3 text-left font-medium text-ink-muted">Delivery Date</th>
                  <th className="px-4 py-3 text-left font-medium text-ink-muted">Customer</th>
                  <th className="px-4 py-3 text-left font-medium text-ink-muted">GST No.</th>
                  <th className="px-4 py-3 text-center font-medium text-ink-muted">Credit?</th>
                  <th className="px-4 py-3 text-right font-medium text-ink-muted">Total</th>
                  <th className="px-4 py-3 text-center font-medium text-ink-muted">Status</th>
                  <th className="px-4 py-3 text-center font-medium text-ink-muted">Actions</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-surface-border">
                {filtered.map((order) => {
                  const sol = [...(order.sales_order_lines ?? [])].sort((a, b) => a.line_no - b.line_no);
                  const reserved = sol.reduce((t, l) => t + Number(l.reserved_qty), 0);
                  const pending = sol.filter((l) => !l.is_closed).reduce((t, l) => t + Number(l.pending_qty), 0);
                  const open = order.status === "CONFIRMED" || order.status === "PARTIALLY_INVOICED";
                  const isOpen = expanded === order.id;
                  const tasks = openTasks.filter((t) => t.so_id === order.id);
                  const result = lastResult && lastResult.order_number === order.order_number ? lastResult : null;
                  return (
                  <Fragment key={order.id}>
                  <tr className="hover:bg-surface-subtle transition-colors">
                    <td className="px-4 py-3 font-mono text-xs text-leaf-700">
                      <button type="button" onClick={() => setExpanded(isOpen ? null : order.id)} className="inline-flex items-center gap-1"
                        aria-expanded={isOpen} aria-label={`Show lines of ${order.order_number}`}>
                        {isOpen ? <ChevronDown className="h-3.5 w-3.5" /> : <ChevronRight className="h-3.5 w-3.5" />}
                        {order.order_number}
                      </button>
                      {tasks.length > 0 && (
                        <div className={`ml-5 font-sans text-[11px] ${tasks.some((t) => t.late) ? "text-danger-600" : "text-ink-muted"}`}>
                          {tasks.length} open {tasks.length === 1 ? "task" : "tasks"}{tasks.some((t) => t.late) ? ", late" : ""}
                        </div>
                      )}
                    </td>
                    <td className="px-4 py-3 text-ink-muted">{formatDate(order.order_date)}</td>
                    <td className="px-4 py-3 text-ink-muted">
                      {order.delivery_date ? formatDate(order.delivery_date) : "—"}
                    </td>
                    <td className="px-4 py-3">
                      <div className="font-medium text-ink-muted">{order.parties?.display_name ?? order.customer_name}</div>
                      {order.customer_phone && (
                        <div className="text-xs text-ink-faint">{order.customer_phone}</div>
                      )}
                    </td>
                    <td className="px-4 py-3 font-mono text-xs text-ink-faint">
                      {order.customer_gstin || "—"}
                    </td>
                    <td className="px-4 py-3 text-center">
                      {order.is_credit_sale ? (
                        <span className="badge badge-warning">Credit</span>
                      ) : (
                        <span className="badge bg-gray-100 text-gray-500 border border-gray-200">Cash</span>
                      )}
                    </td>
                    <td className="px-4 py-3 text-right font-medium text-ink-muted">
                      {formatCurrency(order.total_amount)}
                    </td>
                    <td className="px-4 py-3 text-center">
                      <span className={statusBadgeClass(order.status)}>
                        {STATUS_LABELS[order.status]}
                      </span>
                      <EntryNote row={order} />
                      {open && (
                        <div className={`mt-1 text-[11px] ${reserved + 1e-9 < pending ? "text-amber-700" : "text-leaf-700"}`}>
                          {reserved.toLocaleString("en-IN")} of {pending.toLocaleString("en-IN")} held
                        </div>
                      )}
                    </td>
                    <td className="px-4 py-3">
                      <div className="flex items-center justify-center gap-2">
                        {order.status === "DRAFT" && !draftsOnly && (
                          <button
                            onClick={() => handleReserve(order.id, true)}
                            disabled={isPending}
                            title="Confirm the order and reserve its stock"
                            className="flex items-center gap-1 rounded px-2 py-1 text-xs font-medium text-leaf-700 hover:bg-leaf-50 border border-leaf-200 transition-colors disabled:opacity-50"
                          >
                            <CheckCircle className="h-3.5 w-3.5" />
                            Confirm &amp; reserve
                          </button>
                        )}
                        {open && (
                          <>
                            <Link href={`/sales/invoices?order=${order.id}`} title="Make a tax invoice from this order"
                              className="flex items-center gap-1 rounded px-2 py-1 text-xs font-medium text-navy-950 hover:bg-surface-subtle border border-surface-border">
                              <ReceiptText className="h-3.5 w-3.5" /> Invoice
                            </Link>
                            <Link href={`/sales/challans?order=${order.id}`} title="Deliver on a handwritten challan, invoice later"
                              className="flex items-center gap-1 rounded px-2 py-1 text-xs font-medium text-navy-950 hover:bg-surface-subtle border border-surface-border">
                              <PackageCheck className="h-3.5 w-3.5" /> Challan
                            </Link>
                            {reserved + 1e-9 < pending && !draftsOnly && (
                              <button onClick={() => handleReserve(order.id, false)} disabled={isPending} title="Reserve what is short, if stock has come in"
                                className="flex items-center gap-1 rounded px-2 py-1 text-xs font-medium text-leaf-700 hover:bg-leaf-50 border border-leaf-200 disabled:opacity-50">
                                <Lock className="h-3.5 w-3.5" /> Reserve
                              </button>
                            )}
                            {reserved > 0 && !draftsOnly && (
                              <button onClick={() => handleRelease(order)} disabled={isPending} title="Let other sales use the held stock"
                                className="flex items-center gap-1 rounded px-2 py-1 text-xs font-medium text-ink-muted hover:bg-surface-subtle border border-surface-border disabled:opacity-50">
                                <Unlock className="h-3.5 w-3.5" /> Release
                              </button>
                            )}
                          </>
                        )}
                        {order.status === "PARTIALLY_INVOICED" && !draftsOnly && (
                          <button onClick={() => handleClose(order)} disabled={isPending} title="No more invoices against this order"
                            className="flex items-center gap-1 rounded px-2 py-1 text-xs font-medium text-red-600 hover:bg-red-50 border border-red-200 disabled:opacity-50">
                            <XCircle className="h-3.5 w-3.5" /> Close
                          </button>
                        )}
                        <EntryActions type="sales_orders" id={order.id} number={order.order_number} status={order.status} right={right}
                          busy={edit.opening} onEdit={() => edit.open(order.id, fillFrom)} />
                      </div>
                    </td>
                  </tr>
                  {isOpen && (
                    <tr className="bg-surface-subtle/60">
                      <td colSpan={9} className="px-6 py-3">
                        <table className="w-full text-xs">
                          <thead>
                            <tr className="text-ink-faint">
                              <th className="py-1 text-left font-medium">#</th>
                              <th className="py-1 text-left font-medium">Product</th>
                              <th className="py-1 text-left font-medium">From</th>
                              <th className="py-1 text-right font-medium">Ordered</th>
                              <th className="py-1 text-right font-medium">Invoiced</th>
                              <th className="py-1 text-right font-medium">Pending</th>
                              <th className="py-1 text-right font-medium">Reserved</th>
                              <th className="py-1 text-right font-medium">Short</th>
                            </tr>
                          </thead>
                          <tbody>
                            {sol.map((l) => {
                              const short = open && !l.is_closed ? Math.max(0, Number(l.pending_qty) - Number(l.reserved_qty)) : 0;
                              const loc = l.locations?.name ?? lookups.locations.find((x) => x.id === order.from_location)?.name ?? "—";
                              return (
                                <tr key={l.id} className="border-t border-surface-border">
                                  <td className="py-1">{l.line_no}</td>
                                  <td className="py-1">{l.products?.name ?? l.description}
                                    {l.products?.units_per_case && (
                                      <span className="ml-1 text-ink-faint">({describeSplit(Number(l.ordered_qty), l.products.units_per_case)})</span>
                                    )}
                                  </td>
                                  <td className="py-1">{loc}</td>
                                  <td className="py-1 text-right tabular-nums">{Number(l.ordered_qty).toLocaleString("en-IN")} {l.unit_of_measure}</td>
                                  <td className="py-1 text-right tabular-nums">{Number(l.invoiced_qty).toLocaleString("en-IN")}</td>
                                  <td className="py-1 text-right tabular-nums">{Number(l.pending_qty).toLocaleString("en-IN")}</td>
                                  <td className="py-1 text-right tabular-nums text-leaf-700">{Number(l.reserved_qty).toLocaleString("en-IN")}</td>
                                  <td className={`py-1 text-right tabular-nums ${short > 0 ? "font-semibold text-amber-700" : "text-ink-faint"}`}>
                                    {short > 0 ? short.toLocaleString("en-IN") : "—"}
                                  </td>
                                </tr>
                              );
                            })}
                          </tbody>
                        </table>
                        {result && !result.fully_reserved && (
                          <p className="mt-2 text-xs text-amber-800">
                            Not enough free stock for every line. Bring stock in (purchase or transfer from another branch), then press Reserve;
                            or invoice what is held and close the order.
                          </p>
                        )}
                        <OrderTasks orderId={order.id} cancelled={order.status === "CANCELLED"} me={me} people={people} />
                      </td>
                    </tr>
                  )}
                  </Fragment>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {/* ── Slide-over ── */}
      {/* Backdrop */}
      {slideOpen && (
        <div
          className="fixed inset-0 z-40 bg-black/30 backdrop-blur-sm"
          onClick={closeForm}
        />
      )}

      {/* Panel */}
      <aside
        className={`fixed right-0 top-0 z-50 h-full w-[680px] max-w-full bg-white shadow-xl flex flex-col transform transition-transform duration-300 ${
          slideOpen ? "translate-x-0" : "translate-x-full"
        }`}
      >
        {/* Panel header */}
        <div className="flex items-center justify-between border-b border-surface-border px-6 py-4">
          <h2 className="text-base font-semibold text-ink-muted">{edit.entry ? "Edit Sales Order" : "New Sales Order"}</h2>
          <button
            onClick={() => { setSlideOpen(false); resetForm(); }}
            className="rounded p-1 hover:bg-surface-subtle transition-colors"
          >
            <X className="h-5 w-5 text-ink-faint" />
          </button>
        </div>

        {/* Scrollable form body */}
        <div className="flex-1 overflow-y-auto px-6 py-4">
          <form id="so-form" onSubmit={handleCreate} className="space-y-6">
            <EditBanner edit={edit} />

            {/* Customer */}
            <section>
              <h3 className="mb-3 text-xs font-semibold uppercase tracking-wider text-ink-faint">
                Customer Details
              </h3>
              <div className="grid grid-cols-2 gap-4">
                <div>
                  <label className="form-label">Customer *</label>
                  <LookupSelect required value={customerId} onChange={pickCustomer}
                    options={partyOptions(lookups.parties.filter((p) => p.isCustomer))} placeholder="Choose customer…" />
                </div>
                {customerId && <div className="col-span-2"><CreditNotice partyId={customerId} amount={totals.total} what="order" /></div>}
                <div>
                  <label className="form-label">Customer Name</label>
                  <input
                    type="text"
                    required
                    placeholder="Full name"
                    value={customerName}
                    onChange={(e) => setCustomerName(e.target.value)}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
                <div>
                  <label className="form-label">GST No.</label>
                  <input
                    type="text"
                    placeholder="22AAAAA0000A1Z5"
                    value={customerGstin}
                    onChange={(e) => setCustomerGstin(e.target.value.toUpperCase())}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm font-mono focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
                <div>
                  <label className="form-label">Phone</label>
                  <input
                    type="tel"
                    placeholder="+91 9876543210"
                    value={customerPhone}
                    onChange={(e) => setCustomerPhone(e.target.value)}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
              </div>
            </section>

            {/* Order details */}
            <section>
              <h3 className="mb-3 text-xs font-semibold uppercase tracking-wider text-ink-faint">
                Order Details
              </h3>
              <div className="grid grid-cols-2 gap-4">
                <div>
                  <label className="form-label">Order Date</label>
                  <input
                    type="date"
                    required
                    value={orderDate}
                    onChange={(e) => setOrderDate(e.target.value)}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
                <div>
                  <label className="form-label">Delivery Date</label>
                  <input
                    type="date"
                    value={deliveryDate}
                    onChange={(e) => setDeliveryDate(e.target.value)}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
                <div className="col-span-2">
                  <label className="form-label">From Location</label>
                  <LookupSelect value={fromLocation} onChange={setFromLocation} options={locationOptions(lookups.locations)}
                    placeholder="Choose godown / depot…" />
                </div>
                <div>
                  <label className="form-label">Reference No.</label>
                  <input
                    type="text"
                    value={referenceNo}
                    onChange={(e) => setReferenceNo(e.target.value)}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
                <div>
                  <label className="form-label">Narration</label>
                  <input
                    type="text"
                    value={narration}
                    onChange={(e) => setNarration(e.target.value)}
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
              </div>
            </section>

            {/* Payment */}
            <section>
              <h3 className="mb-3 text-xs font-semibold uppercase tracking-wider text-ink-faint">
                Payment Terms
              </h3>
              <div className="grid grid-cols-3 gap-4">
                <div className="col-span-1 flex items-center gap-3 pt-5">
                  <button
                    type="button"
                    role="switch"
                    aria-checked={isCreditSale}
                    onClick={() => setIsCreditSale((v) => !v)}
                    className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${
                      isCreditSale ? "bg-navy-950" : "bg-gray-200"
                    }`}
                  >
                    <span
                      className={`inline-block h-4 w-4 transform rounded-full bg-white shadow transition-transform ${
                        isCreditSale ? "translate-x-6" : "translate-x-1"
                      }`}
                    />
                  </button>
                  <span className="text-sm text-ink-muted">Credit Sale</span>
                </div>
                {isCreditSale && (
                  <div>
                    <label className="form-label">Payment Terms (days)</label>
                    <input
                      type="number"
                      min={0}
                      placeholder="30"
                      value={paymentTermsDays}
                      onChange={(e) =>
                        setPaymentTermsDays(e.target.value === "" ? "" : Number(e.target.value))
                      }
                      className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                    />
                  </div>
                )}
                <div>
                  <label className="form-label">Advance Received (₹)</label>
                  <input
                    type="number"
                    min={0}
                    step="0.01"
                    value={advanceReceived}
                    onChange={(e) =>
                      setAdvanceReceived(e.target.value === "" ? "" : Number(e.target.value))
                    }
                    className="mt-1 w-full rounded-lg border border-surface-border px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-950/20"
                  />
                </div>
              </div>
            </section>

            {/* Line items */}
            <section>
              <div className="mb-3 flex items-center justify-between">
                <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-faint">
                  Line Items
                </h3>
                <button
                  type="button"
                  onClick={addLine}
                  className="flex items-center gap-1 text-xs font-medium text-leaf-700 hover:text-leaf-600"
                >
                  <Plus className="h-3.5 w-3.5" /> Add Line
                </button>
              </div>

              <div className="space-y-3">
                {lines.map((line, idx) => {
                  const { taxable, gstAmt, total } = calcLine(line);
                  return (
                    <div
                      key={idx}
                      className="rounded-lg border border-surface-border bg-surface-subtle p-3"
                    >
                      <div className="mb-2 grid grid-cols-3 gap-2">
                        <div>
                          <label className="form-label text-[10px]">Product *</label>
                          <LookupSelect required value={line.product_id} onChange={(v) => pickProduct(idx, v)}
                            options={productOptions(lookups.products)} placeholder="Choose product…"
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs" />
                        </div>
                        <div>
                          <label className="form-label text-[10px]">Description</label>
                          <input
                            type="text"
                            placeholder="Product description"
                            value={line.description}
                            onChange={(e) => updateLine(idx, { description: e.target.value })}
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-950/20"
                          />
                        </div>
                        <div>
                          <label className="form-label text-[10px]">Stock from</label>
                          <LookupSelect value={line.location_id} onChange={(v) => updateLine(idx, { location_id: v })}
                            options={locationOptions(lookups.locations)} placeholder="Same as the order"
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs" />
                        </div>
                      </div>
                      <div className="grid grid-cols-5 gap-2">
                        <div>
                          <label className="form-label text-[10px]">Qty</label>
                          <input
                            type="number"
                            required
                            min={0}
                            step="0.001"
                            value={line.ordered_qty}
                            onChange={(e) =>
                              updateLine(idx, {
                                ordered_qty: e.target.value === "" ? "" : Number(e.target.value),
                              })
                            }
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-950/20"
                          />
                        </div>
                        <div>
                          <label className="form-label text-[10px]">UOM</label>
                          <input
                            type="text"
                            value={line.unit_of_measure}
                            onChange={(e) => updateLine(idx, { unit_of_measure: e.target.value })}
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-950/20"
                          />
                        </div>
                        <div>
                          <label className="form-label text-[10px]">Unit Price (₹)</label>
                          <input
                            type="number"
                            required
                            min={0}
                            step="0.01"
                            value={line.unit_price}
                            onChange={(e) =>
                              updateLine(idx, {
                                unit_price: e.target.value === "" ? "" : Number(e.target.value),
                              })
                            }
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-950/20"
                          />
                        </div>
                        <div>
                          <label className="form-label text-[10px]">Disc %</label>
                          <input
                            type="number"
                            min={0}
                            max={100}
                            step="0.01"
                            value={line.discount_percent}
                            onChange={(e) =>
                              updateLine(idx, {
                                discount_percent: e.target.value === "" ? "" : Number(e.target.value),
                              })
                            }
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-950/20"
                          />
                        </div>
                        <div>
                          <label className="form-label text-[10px]">GST %</label>
                          <input
                            type="number"
                            min={0}
                            max={100}
                            step="0.01"
                            value={line.gst_rate}
                            onChange={(e) =>
                              updateLine(idx, {
                                gst_rate: e.target.value === "" ? "" : Number(e.target.value),
                              })
                            }
                            className="mt-0.5 w-full rounded border border-surface-border bg-white px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-950/20"
                          />
                        </div>
                      </div>
                      <div className="mt-2 flex items-center justify-between">
                        <div className="flex flex-wrap items-center gap-4 text-[11px] text-ink-faint">
                          {(() => {
                            const p = lookups.products.find((x) => x.id === line.product_id);
                            const q = Number(line.ordered_qty) || 0;
                            const hint = p ? describeSplit(q, p.unitsPerCase) : null;
                            if (!hint) return null;
                            return (
                              <span className="flex items-center gap-1">
                                {hint}
                                {counter && p && needsSplit(q, p.unitsPerCase) && (
                                  <button type="button" onClick={() => splitAt(idx)}
                                    title={`Full cases from the line's location, loose units from ${counter.name}`}
                                    className="inline-flex items-center gap-0.5 rounded border border-leaf-200 px-1.5 py-0.5 font-medium text-leaf-700 hover:bg-leaf-50">
                                    <Split className="h-3 w-3" /> Loose from counter
                                  </button>
                                )}
                              </span>
                            );
                          })()}
                          <span>Taxable: <span className="font-medium text-ink-muted">{formatCurrency(taxable)}</span></span>
                          <span>GST: <span className="font-medium text-ink-muted">{formatCurrency(gstAmt)}</span></span>
                          <span>Line Total: <span className="font-semibold text-leaf-700">{formatCurrency(total)}</span></span>
                        </div>
                        {lines.length > 1 && (
                          <button
                            type="button"
                            onClick={() => removeLine(idx)}
                            className="text-red-400 hover:text-red-600 transition-colors"
                          >
                            <Trash2 className="h-4 w-4" />
                          </button>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            </section>

            {/* Live totals */}
            <section className="rounded-lg border border-surface-border bg-navy-950/5 px-4 py-3">
              <div className="flex items-center justify-between text-sm">
                <span className="text-ink-faint">Taxable Amount</span>
                <span className="font-medium text-ink-muted">{formatCurrency(totals.taxable)}</span>
              </div>
              <div className="mt-1 flex items-center justify-between text-sm">
                <span className="text-ink-faint">Total GST</span>
                <span className="font-medium text-ink-muted">{formatCurrency(totals.gst)}</span>
              </div>
              <div className="mt-2 flex items-center justify-between border-t border-surface-border pt-2">
                <span className="font-semibold text-ink-muted">Order Total</span>
                <span className="text-lg font-bold text-leaf-700">{formatCurrency(totals.total)}</span>
              </div>
            </section>

          </form>
        </div>

        {/* Panel footer */}
        <div className="flex items-center justify-end gap-3 border-t border-surface-border px-6 py-4">
          <button
            type="button"
            onClick={() => { setSlideOpen(false); resetForm(); }}
            className="rounded-lg border border-surface-border px-4 py-2 text-sm font-medium text-ink-muted hover:bg-surface-subtle transition-colors"
          >
            Cancel
          </button>
          <button
            type="submit"
            form="so-form"
            disabled={isPending}
            className="rounded-lg bg-navy-950 px-5 py-2 text-sm font-medium text-white hover:bg-navy-900 transition-colors disabled:opacity-50"
          >
            {isPending ? "Saving…" : edit.entry ? "Save correction" : "Create Order"}
          </button>
        </div>
      </aside>
    </div>
  );
}
