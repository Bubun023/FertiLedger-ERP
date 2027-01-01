"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Plus, X, Trash2, Loader2, FileText, AlertTriangle, CheckCircle } from "lucide-react";
import { toast } from "sonner";
import { createPurchaseInvoice, postPurchaseInvoice } from "@/actions/purchase-invoices";
import { formatDate, formatCurrency } from "@/lib/utils";
import type { FormLookups } from "@/actions/lookups";
import LookupSelect, { partyOptions, locationOptions, productOptions } from "@/components/forms/LookupSelect";
import EntryActions from "@/components/entries/EntryActions";
import { useEntryEdit, correctedToast, EditBanner, EntryNote } from "@/components/entries/useEntryEdit";
import type { EntryForEdit, EntryRight } from "@/lib/entries";
import { istToday } from "@/lib/daily-work";
import NumBox from "@/components/forms/NumBox";
import { addDays, computePurchaseLine, daysBetween, MAX_TERMS_DAYS, purchaseTotals, type DiscountType, type RoundMode, type TaxBasis } from "@/lib/purchase-line";
import { orderQuery } from "@/lib/order-list";
import { type BillFilters, type BillList } from "@/lib/purchase-list";
import { VOUCHER_PAGE_SIZE } from "@/lib/voucher-list";
import { useListFilters } from "@/components/lists/useListFilters";
import ListFilterBar from "@/components/lists/ListFilterBar";
import ListPager from "@/components/lists/ListPager";
import ListTotals from "@/components/lists/ListTotals";
import { useDraftsOnly } from "@/components/layout/StaffRole";

type Payable = {
  supplier_id: string;
  supplier_name: string;
  invoice_count: number;
  total_invoiced: number;
  total_paid: number;
  total_outstanding: number;
  earliest_overdue_date: string | null;
};

type InvLine = {
  id: string;
  /** the stored item this row corrects */
  row_id?: string;
  product_id: string;
  description: string;
  hsn_code: string;
  batch_number: string;
  manufacture_date: string;
  expiry_date: string;
  received_qty: number;
  free_qty: number;
  unit_of_measure: string;
  unit_price: number;
  gst_rate: number;
  discount_type: DiscountType;
  discount_value: number;
  /** amount typed instead of the rate (null = the rate was typed) */
  entered_total: number | null;
  total_basis: TaxBasis;
  round_mode: RoundMode;
  round_off: number;
};

const round = (n: number, d: number) => Number((n || 0).toFixed(d));
const ROUND_MODES: [RoundMode, string][] = [["NONE", "No"], ["AUTO", "Automatic"], ["MANUAL", "Type it"]];
const SMALL = "w-full border border-surface-border rounded px-2 py-1.5 text-xs bg-white focus:outline-none focus:ring-1 focus:ring-navy-500/20";
const roundMode = (auto: unknown, amount: number): RoundMode => (auto ? "AUTO" : amount ? "MANUAL" : "NONE");

const STATUS_BADGE: Record<string, string> = {
  DRAFT:     "badge-warning",
  POSTED:    "badge-success",
  CANCELLED: "badge-danger",
};

export default function PurchaseInvoicesClient({
  list,
  supplierPayables,
  lookups,
  right,
}: {
  list: BillList;
  supplierPayables: Payable[];
  lookups: FormLookups;
  /** may this user edit / cancel / delete purchase invoices (migration 084) */
  right: EntryRight;
}) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const { rows: invoices, filters } = list;
  const { search, setSearch, loading, go } = useListFilters(filters, (f) => `/purchases/invoices${orderQuery(f)}`);
  const filtering = orderQuery({ ...filters, page: 1 }) !== "";
  const [activeTab, setTab]         = useState<"invoices"|"payables">("invoices");
  const [isOpen, setIsOpen]         = useState(false);
  const [isPending, startTransition] = useTransition();
  const [lines, setLines]           = useState<InvLine[]>([]);
  const [isInterstate, setIsInter]  = useState(false);
  const [isRcm, setRcm]             = useState(false);
  const today = istToday();
  const [invDate, setInvDate]       = useState(today);
  const [days, setDays]             = useState(30);
  const [due, setDue]               = useState(() => addDays(today, 30));
  const [other, setOther]           = useState(0);
  const [roundOff, setRoundOff]           = useState<{ mode: RoundMode; amount: number }>({ mode: "AUTO", amount: 0 });
  const edit = useEntryEdit("purchase_invoices");
  const old = edit.entry?.header;

  const setTerms = (date: string, n: number) => { setInvDate(date); setDays(n); setDue(addDays(date, n)); };
  // a date picked in the calendar counts the days by itself
  const dueDays = daysBetween(invDate, due);
  const dueWrong = dueDays === null ? "Choose the due date." : dueDays < 0 ? "The due date is before the invoice date." : dueDays > MAX_TERMS_DAYS ? `At most ${MAX_TERMS_DAYS} days.` : null;
  const pickDue = (date: string) => {
    setDue(date);
    const n = daysBetween(invDate, date);
    if (n !== null && n >= 0 && n <= MAX_TERMS_DAYS) setDays(n);
  };

  const resetForm = () => { setLines([]); setRcm(false); setIsInter(false); setTerms(today, 30); setOther(0); setRoundOff({ mode: "AUTO", amount: 0 }); edit.close(); };
  const closeForm = () => { setIsOpen(false); if (edit.entry) resetForm(); };
  const fillFrom = (e: EntryForEdit) => {
    setIsInter(!!e.header.is_interstate); setRcm(!!e.header.is_reverse_charge);
    setTerms(e.header.invoice_date, Number(e.header.payment_terms_days ?? 0)); setOther(Number(e.header.other_charges ?? 0));
    const own = Math.round((Number(e.header.round_off ?? 0) - e.lines.reduce((s, l) => s + Number(l.round_off ?? 0), 0)) * 100) / 100;
    setRoundOff({ mode: roundMode(e.header.round_off_auto, own), amount: own });
    setLines(e.lines.map((l) => ({
      id: l.id, row_id: l.id, product_id: l.product_id, description: l.description ?? "", hsn_code: l.hsn_code ?? "", batch_number: l.batch_number ?? "",
      manufacture_date: l.manufacture_date ?? "", expiry_date: l.expiry_date ?? "", received_qty: Number(l.received_qty), free_qty: Number(l.free_qty ?? 0),
      unit_of_measure: l.unit_of_measure, unit_price: Number(l.unit_price), gst_rate: Number(l.gst_rate),
      // an item saved with a discount after GST (possible for a short time) opens with the same amount before GST
      ...(l.discount_basis === "AFTER_TAX" ? { discount_type: "AMOUNT" as const, discount_value: Number(l.discount_amount) }
        : { discount_type: l.discount_type ?? "PERCENT", discount_value: Number(l.discount_value ?? l.discount_percent ?? 0) }),
      entered_total: l.entered_total == null ? null : Number(l.entered_total), total_basis: l.total_basis ?? "AFTER_TAX",
      round_mode: roundMode(l.round_off_auto, Number(l.round_off ?? 0)), round_off: Number(l.round_off ?? 0),
    })));
    setIsOpen(true);
  };

  const addLine = () => setLines((prev) => [...prev, {
    id: crypto.randomUUID(), product_id: "", description: "", hsn_code: "",
    batch_number: "", manufacture_date: "", expiry_date: "",
    received_qty: 1, free_qty: 0, unit_of_measure: "BAG",
    unit_price: 0, gst_rate: 0, discount_type: "PERCENT", discount_value: 0,
    entered_total: null, total_basis: "AFTER_TAX", round_mode: "NONE", round_off: 0,
  }]);
  const removeLine = (id: string) => setLines((prev) => prev.filter((l) => l.id !== id));
  const patchLine = (id: string, patch: Partial<InvLine>) => setLines((prev) => prev.map((l) => l.id === id ? { ...l, ...patch } : l));
  const updateLine = (id: string, field: keyof InvLine, value: string | number) => patchLine(id, { [field]: value });
  // picking a product fills HSN, GST rate, unit and last purchase price
  const pickProduct = (id: string, productId: string) => {
    const p = lookups.products.find((x) => x.id === productId);
    setLines((prev) => prev.map((l) => l.id !== id ? l : !p ? { ...l, product_id: productId } : {
      ...l, product_id: productId, description: l.description || p.name, hsn_code: p.hsn || l.hsn_code, gst_rate: p.gstRate,
      unit_of_measure: p.uom || l.unit_of_measure, unit_price: l.unit_price || p.purchasePrice,
    }));
  };
  const suppliers = partyOptions(lookups.parties.filter((p) => p.isSupplier));
  const locations = locationOptions(lookups.locations);
  const products = productOptions(lookups.products);

  // the same arithmetic as the server's (lib/purchase-line.ts)
  const calcs = lines.map((l) => computePurchaseLine({
    qty: l.received_qty, unitPrice: l.unit_price, gstRate: l.gst_rate, isInterstate, isRcm,
    discountType: l.discount_type, discountValue: l.discount_value,
    enteredTotal: l.entered_total, totalBasis: l.total_basis, roundMode: l.round_mode, roundOff: l.round_off,
  }));
  const totals = purchaseTotals(calcs, { otherCharges: other, isRcm, roundMode: roundOff.mode, roundOff: roundOff.amount });

  const handleCreate = (formData: FormData) => {
    if (lines.length === 0) { toast.error("Add at least one product line."); return; }
    if (dueWrong) { toast.error(dueWrong); return; }
    if (totals.error) { toast.error(totals.error); return; }
    if (!edit.apply(formData)) return;
    const linesPayload = lines.map((l, i) => ({
      id: l.row_id,
      product_id: l.product_id, description: l.description, hsn_code: l.hsn_code,
      batch_number: l.batch_number, manufacture_date: l.manufacture_date, expiry_date: l.expiry_date,
      received_qty: l.received_qty, free_qty: l.free_qty, unit_of_measure: l.unit_of_measure,
      unit_price: calcs[i].unitPrice, gst_rate: l.gst_rate,
      discount_type: l.discount_type, discount_value: l.discount_value,
      entered_total: l.entered_total, total_basis: l.total_basis, round_mode: l.round_mode, round_off: l.round_off,
    }));
    formData.set("lines", JSON.stringify(linesPayload));
    formData.set("is_interstate", isInterstate ? "true" : "false");

    startTransition(async () => {
      const result = await createPurchaseInvoice({}, formData);
      if (result.success) {
        if (result.corrected) correctedToast(result.invoiceNumber, result.freed);
        else toast.success(`Invoice ${result.invoiceNumber} created. Review and Post to update stock.`);
        setIsOpen(false); resetForm();
        router.refresh();
      } else if (result.fieldErrors) {
        toast.error(Object.values(result.fieldErrors).flat()[0] ?? "Validation error.");
      } else {
        toast.error(result.error ?? "Failed.");
      }
    });
  };

  const handlePost = async (invoiceId: string, invoiceNo: string) => {
    const confirmed = window.confirm(
      `POST Invoice ${invoiceNo}?\n\nThis will:\n• Create batch entries\n• Update stock ledger (GRN)\n\nConfirm to proceed.`
    );
    if (!confirmed) return;
    const res = await postPurchaseInvoice(invoiceId);
    if (res.success) { toast.success(`Invoice ${invoiceNo} posted. Stock updated.`); router.refresh(); }
    else toast.error(res.error ?? "Failed to post.");
  };

  const totalOutstanding = supplierPayables.reduce((s, p) => s + p.total_outstanding, 0);

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Purchase Invoices</h1>
          <p className="page-subtitle">Supplier invoices with GRN — posting updates stock ledger</p>
        </div>
        <button className="btn btn-primary inline-flex items-center gap-2" onClick={() => { if (edit.entry) resetForm(); setIsOpen(true); }}>
          <Plus className="w-4 h-4" />New Purchase Invoice
        </button>
      </div>

      {/* Payables summary strip */}
      {totalOutstanding > 0 && (
        <div className="flex items-center gap-3 px-4 py-3 bg-amber-50 border border-amber-200 rounded-lg">
          <AlertTriangle className="w-4 h-4 text-amber-700 shrink-0" />
          <span className="text-sm text-amber-700">
            Total outstanding payables: <strong>{formatCurrency(totalOutstanding)}</strong>
            {" "}across {supplierPayables.length} supplier{supplierPayables.length > 1 ? "s" : ""}.
          </span>
        </div>
      )}

      {/* Tabs */}
      <div className="flex gap-1 border-b border-surface-border">
        {[["invoices","Invoices"],["payables","Supplier Payables"]].map(([t, label]) => (
          <button key={t} onClick={() => setTab(t as "invoices"|"payables")}
            className={`px-4 py-2 text-sm font-medium border-b-2 -mb-px transition-colors ${
              activeTab === t ? "border-leaf-600 text-leaf-700" : "border-transparent text-ink-muted hover:text-ink"
            }`}>{label}</button>
        ))}
      </div>

      {activeTab === "invoices" ? (
        <>
          <ListTotals items={[[filtering ? "Matching invoices" : "Invoices", list.total.toLocaleString("en-IN")], ["Posted value", formatCurrency(list.totals.posted)],
            ["Outstanding", formatCurrency(list.totals.outstanding)], ["Overdue", formatCurrency(list.totals.overdue)]]} />
          <ListFilterBar<BillFilters> filters={filters} counts={list.counts} statuses={[["DRAFT", "Draft"], ["POSTED", "Posted"], ["CANCELLED", "Cancelled"]]}
            shows={[["UNPAID", "Unpaid"], ["OVERDUE", "Overdue"]]} placeholder="Invoice, supplier, supplier's bill no., GSTIN…" search={search} setSearch={setSearch} go={go} />

          {/* Invoice Table */}
          <div className="card overflow-hidden">
            <div className={`overflow-x-auto transition-opacity ${loading ? "opacity-50" : ""}`} aria-busy={loading}>
              <table className="w-full text-sm text-left">
                <thead className="bg-surface-subtle text-ink-muted font-medium border-b border-surface-border">
                  <tr>
                    <th className="px-4 py-3">Invoice No.</th>
                    <th className="px-4 py-3">Date</th>
                    <th className="px-4 py-3">Supplier</th>
                    <th className="px-4 py-3">Supplier Inv.</th>
                    <th className="px-4 py-3">Location</th>
                    <th className="px-4 py-3 text-right">Taxable</th>
                    <th className="px-4 py-3 text-right">GST</th>
                    <th className="px-4 py-3 text-right">Net Payable</th>
                    <th className="px-4 py-3 text-right">Outstanding</th>
                    <th className="px-4 py-3">Due</th>
                    <th className="px-4 py-3">Status</th>
                    <th className="px-4 py-3">Action</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-surface-border text-ink">
                  {invoices.length === 0 ? (
                    <tr><td colSpan={12} className="px-4 py-12 text-center">
                      <FileText className="w-10 h-10 text-ink-faint mx-auto mb-2" strokeWidth={1.5} />
                      <p className="text-ink-muted text-sm">{filtering ? "No invoice matches this search." : "No purchase invoices yet."}</p>
                      {filtering && <button onClick={() => go({ status: "ALL", show: "ALL", q: "", from: "", to: "" })} className="btn btn-secondary btn-sm mt-3">Show all</button>}
                    </td></tr>
                  ) : invoices.map((inv) => {
                    return (
                      <tr key={inv.id} className="hover:bg-surface-subtle/50 transition-colors">
                        <td className="px-4 py-3 font-mono text-xs font-semibold text-leaf-700">{inv.invoice_number}</td>
                        <td className="px-4 py-3 text-xs text-ink-muted whitespace-nowrap">{formatDate(inv.invoice_date)}</td>
                        <td className="px-4 py-3 font-medium text-ink">{inv.supplier ?? "—"}</td>
                        <td className="px-4 py-3 text-xs text-ink-muted">{inv.supplier_invoice_no ?? "—"}</td>
                        <td className="px-4 py-3 text-xs text-ink-muted">{inv.location ?? "—"}</td>
                        <td className="px-4 py-3 text-right text-xs">{formatCurrency(inv.taxable_amount)}</td>
                        <td className="px-4 py-3 text-right text-xs text-ink-muted">{formatCurrency(inv.gst_amount)}</td>
                        <td className="px-4 py-3 text-right font-semibold">{formatCurrency(inv.net_payable)}</td>
                        <td className={`px-4 py-3 text-right font-semibold ${inv.outstanding > 0 ? "text-danger-600" : "text-leaf-600"}`}>
                          {formatCurrency(inv.outstanding)}
                        </td>
                        <td className={`px-4 py-3 text-xs whitespace-nowrap ${inv.overdue ? "text-danger-600 font-medium" : "text-ink-muted"}`}>
                          {inv.due_date ? formatDate(inv.due_date) : "—"}
                        </td>
                        <td className="px-4 py-3"><span className={`${STATUS_BADGE[inv.status] ?? "badge"} text-xs`}>{inv.status}</span><EntryNote row={inv} /></td>
                        <td className="px-4 py-3">
                          {inv.status === "DRAFT" && !draftsOnly && (
                            <button onClick={() => handlePost(inv.id, inv.invoice_number)}
                              className="inline-flex items-center gap-1 text-xs px-2 py-1 bg-leaf-600 text-white rounded hover:bg-leaf-700 transition-colors">
                              <CheckCircle className="w-3 h-3" />Post
                            </button>
                          )}
                          {inv.status === "POSTED" && (
                            <span className="text-xs text-ink-faint">Posted {inv.posted_at ? formatDate(inv.posted_at) : ""}</span>
                          )}
                          <span className="whitespace-nowrap">
                            <EntryActions type="purchase_invoices" id={inv.id} number={inv.invoice_number} status={inv.status} right={right}
                              busy={edit.opening} onEdit={() => edit.open(inv.id, fillFrom)} />
                          </span>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            <ListPager page={filters.page} size={VOUCHER_PAGE_SIZE} shown={invoices.length} total={list.total} noun="invoices" loading={loading} onPage={(page) => go({ page })} />
          </div>
        </>
      ) : (
        /* Payables Tab */
        <div className="card overflow-hidden">
          <table className="w-full text-sm text-left">
            <thead className="bg-surface-subtle text-ink-muted font-medium border-b border-surface-border">
              <tr>
                <th className="px-4 py-3">Supplier</th>
                <th className="px-4 py-3 text-right">Invoices</th>
                <th className="px-4 py-3 text-right">Total Invoiced</th>
                <th className="px-4 py-3 text-right">Total Paid</th>
                <th className="px-4 py-3 text-right">Outstanding</th>
                <th className="px-4 py-3">Earliest Overdue</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-surface-border">
              {supplierPayables.length === 0 ? (
                <tr><td colSpan={6} className="px-4 py-8 text-center text-ink-muted text-sm">No outstanding payables.</td></tr>
              ) : supplierPayables.map((p) => (
                <tr key={p.supplier_id} className="hover:bg-surface-subtle/50">
                  <td className="px-4 py-3 font-medium text-ink">{p.supplier_name}</td>
                  <td className="px-4 py-3 text-right text-ink-muted">{p.invoice_count}</td>
                  <td className="px-4 py-3 text-right">{formatCurrency(p.total_invoiced)}</td>
                  <td className="px-4 py-3 text-right text-leaf-600">{formatCurrency(p.total_paid)}</td>
                  <td className="px-4 py-3 text-right font-semibold text-danger-600">{formatCurrency(p.total_outstanding)}</td>
                  <td className={`px-4 py-3 text-xs ${p.earliest_overdue_date ? "text-danger-600 font-medium" : "text-ink-muted"}`}>
                    {p.earliest_overdue_date ? formatDate(p.earliest_overdue_date) : "—"}
                  </td>
                </tr>
              ))}
            </tbody>
            {supplierPayables.length > 0 && (
              <tfoot className="border-t-2 border-surface-border bg-surface-subtle">
                <tr>
                  <td className="px-4 py-3 font-semibold text-ink">Total</td>
                  <td className="px-4 py-3 text-right text-ink-muted">{supplierPayables.reduce((s,p) => s+p.invoice_count, 0)}</td>
                  <td className="px-4 py-3 text-right font-semibold">{formatCurrency(supplierPayables.reduce((s,p) => s+p.total_invoiced, 0))}</td>
                  <td className="px-4 py-3 text-right font-semibold text-leaf-600">{formatCurrency(supplierPayables.reduce((s,p) => s+p.total_paid, 0))}</td>
                  <td className="px-4 py-3 text-right font-semibold text-danger-600">{formatCurrency(totalOutstanding)}</td>
                  <td />
                </tr>
              </tfoot>
            )}
          </table>
        </div>
      )}

      {/* Create Invoice Slide-over */}
      {isOpen && <div className="fixed inset-0 bg-black/20 z-40" onClick={closeForm} />}
      <div className={`fixed inset-y-0 right-0 w-[720px] bg-white shadow-xl z-50 flex flex-col transform transition-transform duration-300 ${isOpen ? "translate-x-0" : "translate-x-full"}`}>
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border bg-surface-subtle shrink-0">
          <h2 className="text-base font-semibold text-ink">{edit.entry ? "Edit Purchase Invoice" : "New Purchase Invoice"}</h2>
          <button onClick={closeForm} aria-label="Close"><X className="w-5 h-5 text-ink-muted" /></button>
        </div>
        <div className="flex-1 overflow-y-auto">
          <form key={edit.entry?.id ?? "new"} action={handleCreate} className="px-6 py-4 space-y-5">
            <EditBanner edit={edit} />
            {/* GST Type toggle */}
            <div className="flex items-center gap-4 p-3 bg-surface-subtle rounded-lg">
              <label className="flex items-center gap-2 cursor-pointer">
                <input type="checkbox" checked={isInterstate} onChange={(e) => setIsInter(e.target.checked)} className="rounded" />
                <span className="text-sm font-medium text-ink">Interstate Purchase</span>
              </label>
              <span className="text-xs text-ink-muted">
                {isInterstate ? "IGST will apply" : "CGST + SGST will apply"}
              </span>
            </div>

            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className="form-label">Supplier *</label>
                <LookupSelect name="supplier_id" required defaultValue={old?.supplier_id ?? ""} options={suppliers} placeholder="Choose supplier…" />
              </div>
              <div>
                <label className="form-label">Supplier Type</label>
                <select name="supplier_type" defaultValue={old?.supplier_type ?? "REGISTERED"}
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20 bg-white">
                  {["REGISTERED","COMPOSITION","UNREGISTERED","IMPORT","SEZ"].map((t) => (
                    <option key={t} value={t}>{t}</option>
                  ))}
                </select>
              </div>
            </div>
            <div className="grid grid-cols-3 gap-4">
              <div>
                <label className="form-label">Invoice Date *</label>
                <input type="date" name="invoice_date" value={invDate} onChange={(e) => setTerms(e.target.value, days)} required
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
              <div>
                <label className="form-label">Supplier Invoice No.</label>
                <input name="supplier_invoice_no" defaultValue={old?.supplier_invoice_no ?? ""} placeholder="Supplier's inv no."
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
              <div>
                <label className="form-label">Supplier Invoice Date</label>
                <input type="date" name="supplier_invoice_date" defaultValue={old?.supplier_invoice_date ?? ""}
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className="form-label">Receive Location *</label>
                <LookupSelect name="received_at_location" required defaultValue={old?.received_at_location ?? ""} options={locations} placeholder="Choose godown / depot…" />
              </div>
              <div>
                <label className="form-label">Place of Supply (State Code)</label>
                <input name="place_of_supply" defaultValue={old?.place_of_supply ?? ""} maxLength={2} placeholder="e.g. 09"
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
            </div>
            <div className="grid grid-cols-3 gap-4">
              <div>
                <label className="form-label">Payment due in (days)</label>
                <input type="number" name="payment_terms_days" value={Number.isNaN(days) ? "" : days} min="0" max={MAX_TERMS_DAYS} required
                  onChange={(e) => setTerms(invDate, parseInt(e.target.value, 10))}
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
              <div>
                <label className="form-label">Due date</label>
                <input type="date" name="due_date" value={due} min={invDate} onChange={(e) => pickDue(e.target.value)} required
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
                {dueWrong ? <p className="text-xs text-danger-600 mt-1">{dueWrong}</p>
                  : <p className="text-xs text-ink-muted mt-1">{days === 0 ? "Due on the invoice date" : `${days} days after the invoice date`}</p>}
              </div>
              <div>
                <label className="form-label">Other Charges (freight etc.)</label>
                <NumBox name="other_charges" value={other} onChange={(v) => setOther(v ?? 0)} className="!rounded-lg !px-3 !py-2 !text-sm" />
              </div>
            </div>
            <div className="flex gap-4">
              <label className="flex items-center gap-2 cursor-pointer">
                <input type="checkbox" name="is_reverse_charge" value="true" className="rounded"
                  checked={isRcm} onChange={e => setRcm(e.target.checked)} />
                <span className="text-sm text-ink">Reverse Charge (RCM)</span>
                {isRcm && <span className="text-xs text-ink-muted">GST is paid by us to the government, not to the supplier</span>}
              </label>
            </div>

            {/* Line Items */}
            <div>
              <div className="flex items-center justify-between mb-2">
                <label className="form-label mb-0">GRN Line Items *</label>
                <button type="button" onClick={addLine} className="inline-flex items-center gap-1 text-xs text-leaf-600 hover:underline font-medium">
                  <Plus className="w-3.5 h-3.5" />Add Line
                </button>
              </div>
              {lines.length === 0 ? (
                <div className="border border-dashed border-surface-border rounded-lg p-4 text-center">
                  <p className="text-sm text-ink-muted">Add received goods.</p>
                  <button type="button" onClick={addLine} className="mt-1 text-xs text-leaf-600 hover:underline">+ Add first product</button>
                </div>
              ) : (
                <div className="space-y-2">
                  {lines.map((line, i) => {
                    const c = calcs[i];
                    const picked = lookups.products.find((p) => p.id === line.product_id);
                    const kg = picked?.kgPerUnit ?? null, stockUnit = picked?.uom ?? "";
                    return (
                      <div key={line.id} className="border border-surface-border rounded-lg p-3 space-y-2 bg-surface-subtle/30">
                        <div className="flex items-center justify-between">
                          <span className="text-xs font-medium text-ink-muted">Line {i + 1}</span>
                          <button type="button" onClick={() => removeLine(line.id)}><Trash2 className="w-3.5 h-3.5 text-danger-400 hover:text-danger-600" /></button>
                        </div>
                        <div className="grid grid-cols-4 gap-2">
                          <div className="col-span-2">
                            <label className="text-xs text-ink-muted">Product *</label>
                            <LookupSelect value={line.product_id} onChange={(v) => pickProduct(line.id, v)} options={products}
                              placeholder="Choose product…" className="w-full border border-surface-border rounded px-2 py-1.5 text-xs bg-white" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">HSN Code *</label>
                            <input value={line.hsn_code} onChange={(e) => updateLine(line.id, "hsn_code", e.target.value)}
                              placeholder="31021010" className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">GST %</label>
                            <select value={line.gst_rate} onChange={(e) => updateLine(line.id, "gst_rate", parseFloat(e.target.value))}
                              className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none bg-white">
                              {[0,5,12,18,28].map((r) => <option key={r} value={r}>{r}%</option>)}
                            </select>
                          </div>
                        </div>
                        <div className="grid grid-cols-4 gap-2">
                          <div>
                            <label className="text-xs text-ink-muted">Received Qty *</label>
                            <NumBox value={line.received_qty} onChange={(v) => updateLine(line.id, "received_qty", v ?? 0)} aria-label="Received quantity" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">Free Qty</label>
                            <NumBox value={line.free_qty} onChange={(v) => updateLine(line.id, "free_qty", v ?? 0)} aria-label="Free quantity" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">UoM *</label>
                            <input value={line.unit_of_measure} onChange={(e) => updateLine(line.id, "unit_of_measure", e.target.value)}
                              placeholder="BAG / KG" className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                            {picked && line.unit_of_measure.trim().toUpperCase() !== stockUnit.trim().toUpperCase() && <p className="text-[11px] leading-tight text-amber-700 mt-0.5">Stock is kept in {stockUnit}: give the quantity in {stockUnit}.</p>}
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">Rate before GST *</label>
                            <NumBox value={c.unitPrice} onChange={(v) => patchLine(line.id, { unit_price: v ?? 0, entered_total: null })} aria-label="Rate" />
                          </div>
                        </div>
                        {kg === null && picked?.category === "FERTILIZER" && !picked.packSize && /^(bag|bags|pkt|packet)$/i.test(stockUnit.trim()) && (
                          <p className="text-[11px] leading-tight text-ink-muted">Bill in tonnes? Give this product its pack size in KG (Products, Edit), then tonnes can be typed here.</p>
                        )}
                        {kg !== null && (
                          <div className="grid grid-cols-3 gap-2 rounded bg-surface-subtle p-2">
                            <div>
                              <label className="text-xs text-ink-muted">Bill in tonnes: quantity</label>
                              <NumBox value={round(line.received_qty * kg / 1000, 4)} onChange={(v) => updateLine(line.id, "received_qty", round((v ?? 0) * 1000 / kg, 3))} aria-label="Tonnes" />
                            </div>
                            <div>
                              <label className="text-xs text-ink-muted">Rate per tonne</label>
                              <NumBox value={round(c.unitPrice * 1000 / kg, 2)} onChange={(v) => patchLine(line.id, { unit_price: round((v ?? 0) * kg / 1000, 4), entered_total: null })} aria-label="Rate per tonne" />
                            </div>
                            <p className="text-[11px] leading-tight text-ink-muted self-end pb-1">1 {stockUnit} = {kg} kg. Stock is kept in {stockUnit}; tonnes are changed into {stockUnit} here.</p>
                          </div>
                        )}
                        <div className="grid grid-cols-2 gap-2">
                          <div>
                            <label className="text-xs text-ink-muted">Discount before GST</label>
                            <div className="flex gap-1">
                              <NumBox value={line.discount_value} onChange={(v) => updateLine(line.id, "discount_value", v ?? 0)} aria-label="Discount" />
                              <select aria-label="Discount in" value={line.discount_type} onChange={(e) => updateLine(line.id, "discount_type", e.target.value)} className={`${SMALL} !w-14 shrink-0`}>
                                <option value="PERCENT">%</option><option value="AMOUNT">₹</option>
                              </select>
                            </div>
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">Round off item</label>
                            <div className="flex gap-1">
                              <select aria-label="Round off item" value={line.round_mode} onChange={(e) => updateLine(line.id, "round_mode", e.target.value)} className={SMALL}>
                                {ROUND_MODES.map(([v, t]) => <option key={v} value={v}>{t}</option>)}
                              </select>
                              {line.round_mode !== "NONE" && <NumBox negative disabled={line.round_mode === "AUTO"} value={c.roundOff} onChange={(v) => updateLine(line.id, "round_off", v ?? 0)} aria-label="Item round-off amount" />}
                            </div>
                          </div>
                        </div>
                        <div className="grid grid-cols-3 gap-2">
                          <div>
                            <label className="text-xs text-ink-muted">Total amount</label>
                            <NumBox value={line.entered_total ?? (isRcm || line.total_basis === "BEFORE_TAX" ? c.taxable : Math.round((c.lineTotal - c.roundOff) * 100) / 100)}
                              onChange={(v) => updateLine(line.id, "entered_total", v as number)} aria-label="Total amount" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">This total is</label>
                            <select aria-label="This total is" disabled={isRcm} value={isRcm ? "BEFORE_TAX" : line.total_basis} onChange={(e) => updateLine(line.id, "total_basis", e.target.value)} className={SMALL}>
                              <option value="AFTER_TAX">With GST</option><option value="BEFORE_TAX">Before GST</option>
                            </select>
                          </div>
                          <p className="text-[11px] leading-tight text-ink-muted self-end pb-1">
                            {line.entered_total !== null ? "The rate is worked out from this total." : "Type the rate, or type the total after discount and the rate is worked out."}
                          </p>
                        </div>
                        <div className="grid grid-cols-3 gap-2">
                          <div>
                            <label className="text-xs text-ink-muted">Batch No.</label>
                            <input value={line.batch_number} onChange={(e) => updateLine(line.id, "batch_number", e.target.value)}
                              placeholder="Supplier batch" className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">Mfg Date</label>
                            <input type="date" value={line.manufacture_date} onChange={(e) => updateLine(line.id, "manufacture_date", e.target.value)}
                              className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                          </div>
                          <div>
                            <label className="text-xs text-ink-muted">Expiry Date</label>
                            <input type="date" value={line.expiry_date} onChange={(e) => updateLine(line.id, "expiry_date", e.target.value)}
                              className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                          </div>
                        </div>
                        <div className="text-right text-xs text-ink-muted">
                          {c.discount > 0 && <>Discount: {formatCurrency(c.discount)}{" "}|{" "}</>}
                          Taxable: <strong className="text-ink">{formatCurrency(c.taxable)}</strong>
                          {" "}|{" "}
                          {isInterstate ? `IGST: ${formatCurrency(c.igst)}` : `CGST: ${formatCurrency(c.cgst)} + SGST: ${formatCurrency(c.sgst)}`}
                          {c.roundOff !== 0 && <>{" "}|{" "}Round off: {formatCurrency(c.roundOff)}</>}
                          {" "}|{" "}Line Total: <strong className="text-leaf-700">{formatCurrency(c.lineTotal)}</strong>
                          {c.error && <p className="text-danger-600 mt-1">Item {i + 1}: {c.error}.</p>}
                        </div>
                      </div>
                    );
                  })}

                  {/* Grand totals */}
                  <div className="border-t border-surface-border pt-3 space-y-1 text-sm text-right">
                    <div className="flex justify-between text-ink-muted"><span>Taxable Amount</span><span>{formatCurrency(totals.taxable)}</span></div>
                    {isInterstate
                      ? <div className="flex justify-between text-ink-muted"><span>IGST</span><span>{formatCurrency(totals.igst)}</span></div>
                      : <>
                          <div className="flex justify-between text-ink-muted"><span>CGST</span><span>{formatCurrency(totals.cgst)}</span></div>
                          <div className="flex justify-between text-ink-muted"><span>SGST</span><span>{formatCurrency(totals.sgst)}</span></div>
                        </>
                    }
                    {other > 0 && <div className="flex justify-between text-ink-muted"><span>Other Charges</span><span>{formatCurrency(other)}</span></div>}
                    {totals.lineRound !== 0 && <div className="flex justify-between text-ink-muted"><span>Round off of items</span><span>{formatCurrency(totals.lineRound)}</span></div>}
                    <div className="flex justify-between items-center text-ink-muted">
                      <span>Round off invoice</span>
                      <span className="flex gap-1 w-52">
                        <select name="round_mode" aria-label="Round off invoice" value={roundOff.mode} onChange={(e) => setRoundOff((r) => ({ ...r, mode: e.target.value as RoundMode }))} className={SMALL}>
                          {ROUND_MODES.map(([v, t]) => <option key={v} value={v}>{t}</option>)}
                        </select>
                        <NumBox name="round_off" negative disabled={roundOff.mode !== "MANUAL"} value={totals.invoiceRound} onChange={(v) => setRoundOff((r) => ({ ...r, amount: v ?? 0 }))}
                          className="text-right" aria-label="Invoice round-off amount" />
                      </span>
                    </div>
                    <div className="flex justify-between font-semibold text-ink text-base border-t border-surface-border pt-1">
                      <span>{isRcm ? "Net Payable to supplier (GST under RCM excluded)" : "Net Payable"}</span>
                      <span>{formatCurrency(totals.net)}</span>
                    </div>
                    {totals.error && <p className="text-xs text-danger-600">{totals.error}</p>}
                  </div>
                </div>
              )}
            </div>

            <div>
              <label className="form-label">Narration</label>
              <textarea name="narration" rows={2} defaultValue={old?.narration ?? ""} placeholder="Notes for this invoice…"
                className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20 resize-none" />
            </div>

            <div className="flex gap-3 pt-4 border-t border-surface-border sticky bottom-0 bg-white pb-2">
              <button type="submit" disabled={isPending}
                className="flex-1 bg-navy-950 text-white py-2 rounded-lg text-sm font-medium hover:bg-navy-800 disabled:opacity-60 inline-flex items-center justify-center gap-2">
                {isPending && <Loader2 className="w-4 h-4 animate-spin" />}
                {edit.entry ? "Save correction" : "Save as Draft"}
              </button>
              <button type="button" onClick={() => { setIsOpen(false); resetForm(); }}
                className="px-4 py-2 rounded-lg border border-surface-border text-sm text-ink-muted hover:bg-surface-subtle">
                Cancel
              </button>
            </div>
          </form>
        </div>
      </div>
    </div>
  );
}
