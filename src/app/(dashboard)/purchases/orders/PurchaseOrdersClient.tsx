"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { Plus, X, Search, Trash2, Loader2, ShoppingCart } from "lucide-react";
import { toast } from "sonner";
import { createPurchaseOrder, updatePOStatus } from "@/actions/purchase-orders";
import { sendPOWithoutRequest } from "@/actions/purchase-requests";
import { isRequestBlock, type PurchaseRequest } from "@/lib/purchase-requests";
import { istToday } from "@/lib/daily-work";
import { formatDate, formatCurrency } from "@/lib/utils";
import type { FormLookups } from "@/actions/lookups";
import LookupSelect, { partyOptions, locationOptions, productOptions } from "@/components/forms/LookupSelect";
import EntryActions from "@/components/entries/EntryActions";
import { useEntryEdit, correctedToast, EditBanner, EntryNote } from "@/components/entries/useEntryEdit";
import type { EntryForEdit, EntryRight } from "@/lib/entries";
import { useDraftsOnly } from "@/components/layout/StaffRole";

type PO = {
  id: string;
  po_number: string;
  po_date: string;
  status: string;
  reference_no: string | null;
  parties: { name: string } | null;
  locations: { name: string; code: string | null } | null;
  expected_delivery_date: string | null;
  total_taxable_amount: number;
  total_gst_amount: number;
  total_amount: number;
  payment_terms_days: number;
  request_waived_reason: string | null;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
  purchase_order_lines: { purchase_request_lines: { purchase_requests: { request_number: string } | null } | null }[];
};
const requestsOf = (po: PO) => Array.from(new Set(po.purchase_order_lines.map((l) => l.purchase_request_lines?.purchase_requests?.request_number).filter(Boolean)));

type LineItem = {
  id: string; // temp client-side id
  /** the stored item this row corrects */
  row_id?: string;
  product_id: string;
  product_name: string;
  description: string;
  hsn_code: string;
  ordered_qty: number;
  unit_of_measure: string;
  unit_price: number;
  discount_percent: number;
  gst_rate: number;
  /** set when the line comes from an approved purchase request; max = what is left to order on it */
  request_line_id?: string | null;
  max?: number;
};

const STATUS_BADGE: Record<string, string> = {
  DRAFT:              "badge",
  SENT:               "badge-info",
  ACKNOWLEDGED:       "badge-success",
  PARTIALLY_RECEIVED: "badge-warning",
  FULLY_RECEIVED:     "badge-success",
  CLOSED:             "badge",
  CANCELLED:          "badge-danger",
};

const STATUS_ACTIONS: Record<string, { label: string; next: "SENT" | "ACKNOWLEDGED" | "CLOSED" }[]> = {
  DRAFT:        [{ label: "Mark Sent", next: "SENT" }],
  SENT:         [{ label: "Acknowledge", next: "ACKNOWLEDGED" }],
  ACKNOWLEDGED: [{ label: "Close PO", next: "CLOSED" }],
};

export default function PurchaseOrdersClient({ initialOrders: orders, lookups, request, isAdmin, right }: {
  initialOrders: PO[]; lookups: FormLookups;
  /** approved request to make an order from (?request=<id>) */
  request?: PurchaseRequest; isAdmin: boolean;
  /** may this user edit / cancel / delete purchase orders (migration 084) */
  right: EntryRight;
}) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const [search, setSearch]           = useState("");
  const [statusFilter, setStatus]     = useState("ALL");
  const [isOpen, setIsOpen]           = useState(!!request);
  const [isPending, startTransition]  = useTransition();

  // Line items state
  const [lines, setLines] = useState<LineItem[]>(() => (request?.lines ?? []).filter((l) => l.remaining_qty > 0).map((l) => {
    const p = lookups.products.find((x) => x.id === l.product_id);
    return { id: l.id, product_id: l.product_id, product_name: l.product, description: l.product, hsn_code: p?.hsn ?? "", ordered_qty: l.remaining_qty,
             unit_of_measure: l.uom, unit_price: l.est_rate ?? p?.purchasePrice ?? 0, discount_percent: 0, gst_rate: p?.gstRate ?? 0,
             request_line_id: l.id, max: l.remaining_qty };
  }));
  const edit = useEntryEdit("purchase_orders");
  const old = edit.entry?.header;
  const fillFrom = (e: EntryForEdit) => {
    setLines(e.lines.map((l) => ({
      id: l.id, row_id: l.id, product_id: l.product_id, product_name: l.description ?? "", description: l.description ?? "",
      hsn_code: lookups.products.find((p) => p.id === l.product_id)?.hsn ?? "", ordered_qty: Number(l.ordered_qty), unit_of_measure: l.unit_of_measure,
      unit_price: Number(l.unit_price), discount_percent: Number(l.discount_percent), gst_rate: Number(l.gst_rate), request_line_id: l.request_line_id,
    })));
    setIsOpen(true);
  };
  const closeForm = () => { setIsOpen(false); if (edit.entry) { setLines([]); edit.close(); } if (request) router.replace("/purchases/orders"); };
  const addLine = () => setLines((prev) => [...prev, {
    id: crypto.randomUUID(), product_id: "", product_name: "", description: "",
    hsn_code: "", ordered_qty: 1, unit_of_measure: "BAG",
    unit_price: 0, discount_percent: 0, gst_rate: 0,
  }]);
  const removeLine = (id: string) => setLines((prev) => prev.filter((l) => l.id !== id));
  const updateLine = (id: string, field: keyof LineItem, value: string | number) =>
    setLines((prev) => prev.map((l) => l.id === id ? { ...l, [field]: value } : l));
  const pickProduct = (id: string, productId: string) => {
    const p = lookups.products.find((x) => x.id === productId);
    setLines((prev) => prev.map((l) => l.id !== id ? l : !p ? { ...l, product_id: productId, request_line_id: null, max: undefined } : {
      ...l, request_line_id: null, max: undefined, product_id: productId, product_name: p.name, description: l.description || p.name, hsn_code: p.hsn || l.hsn_code,
      gst_rate: p.gstRate, unit_of_measure: p.uom || l.unit_of_measure, unit_price: l.unit_price || p.purchasePrice,
    }));
  };

  // Computed totals
  const totals = lines.reduce((acc, l) => {
    const taxable = l.ordered_qty * l.unit_price * (1 - l.discount_percent / 100);
    const gst = taxable * l.gst_rate / 100;
    return { taxable: acc.taxable + taxable, gst: acc.gst + gst };
  }, { taxable: 0, gst: 0 });

  const filteredOrders = orders.filter((o) => {
    const q = search.toLowerCase();
    const matchSearch = o.po_number.toLowerCase().includes(q)
      || (o.parties?.name ?? "").toLowerCase().includes(q)
      || (o.reference_no ?? "").toLowerCase().includes(q);
    const matchStatus = statusFilter === "ALL" || o.status === statusFilter;
    return matchSearch && matchStatus;
  });

  const handleCreate = (formData: FormData) => {
    if (lines.length === 0) { toast.error("Add at least one product line."); return; }

    if (!edit.apply(formData)) return;
    const linesPayload = lines.map((l) => ({
      id:              l.row_id,
      product_id:      l.product_id,
      description:     l.description,
      ordered_qty:     l.ordered_qty,
      unit_of_measure: l.unit_of_measure,
      unit_price:      l.unit_price,
      discount_percent:l.discount_percent,
      gst_rate:        l.gst_rate,
      request_line_id: l.request_line_id ?? null,
    }));
    formData.set("lines", JSON.stringify(linesPayload));

    startTransition(async () => {
      const result = await createPurchaseOrder({}, formData);
      if (result.success) {
        if (result.corrected) correctedToast(result.poNumber);
        else toast.success(`Purchase Order ${result.poNumber} created.`);
        setLines([]);
        closeForm();
        router.refresh();
      } else if (result.fieldErrors) {
        toast.error(Object.values(result.fieldErrors).flat()[0] ?? "Validation error.");
      } else {
        toast.error(result.error ?? "Failed to create PO.");
      }
    });
  };

  const handleStatusUpdate = async (poId: string, next: "SENT" | "ACKNOWLEDGED" | "CLOSED") => {
    const res = await updatePOStatus(poId, next);
    if (res.success) { toast.success("PO status updated."); router.refresh(); }
    else if (isAdmin && next === "SENT" && isRequestBlock(res.error)) {
      const reason = window.prompt(`${res.error}\n\nAs an admin you can send it without. Reason (at least 10 letters):`)?.trim();
      if (!reason) return;
      const sent = await sendPOWithoutRequest(poId, reason);
      if (sent.success) { toast.success("Order sent without a purchase request; your reason is recorded."); router.refresh(); }
      else toast.error(sent.error, { duration: 10000 });
    }
    else toast.error(res.error ?? "Failed.", { duration: 10000 });
  };

  const today = istToday();

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Purchase Orders</h1>
          <p className="page-subtitle">Manage supplier procurement commitments</p>
        </div>
        <button className="btn btn-primary inline-flex items-center gap-2" onClick={() => { if (edit.entry) closeForm(); setIsOpen(true); }}>
          <Plus className="w-4 h-4" />New Purchase Order
        </button>
      </div>

      {/* Filters */}
      <div className="flex items-center gap-4 flex-wrap">
        <div className="relative flex-1 max-w-sm">
          <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-ink-muted" />
          <input type="text" value={search} onChange={(e) => setSearch(e.target.value)}
            placeholder="Search PO no., supplier, reference…"
            className="w-full pl-9 pr-4 py-2 bg-white border border-surface-border rounded-lg text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20 shadow-sm" />
        </div>
        <div className="flex gap-2 flex-wrap">
          {["ALL","DRAFT","SENT","ACKNOWLEDGED","PARTIALLY_RECEIVED","FULLY_RECEIVED","CLOSED","CANCELLED"].map((s) => (
            <button key={s} onClick={() => setStatus(s)}
              className={`px-3 py-1.5 rounded-lg text-xs font-medium border transition-colors ${
                statusFilter === s ? "bg-navy-950 text-white border-navy-950" : "border-surface-border text-ink-muted hover:bg-surface-subtle"
              }`}>
              {s === "ALL" ? "All" : s.replace(/_/g," ")}
            </button>
          ))}
        </div>
      </div>

      {/* Table */}
      <div className="card overflow-hidden">
        <div className="overflow-x-auto">
          <table className="w-full text-sm text-left">
            <thead className="bg-surface-subtle text-ink-muted font-medium border-b border-surface-border">
              <tr>
                <th className="px-4 py-3">PO No.</th>
                <th className="px-4 py-3">Date</th>
                <th className="px-4 py-3">Supplier</th>
                <th className="px-4 py-3">Reference</th>
                <th className="px-4 py-3">Exp. Delivery</th>
                <th className="px-4 py-3 text-right">Taxable</th>
                <th className="px-4 py-3 text-right">GST</th>
                <th className="px-4 py-3 text-right">Total</th>
                <th className="px-4 py-3">Status</th>
                <th className="px-4 py-3">Actions</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-surface-border text-ink">
              {filteredOrders.length === 0 ? (
                <tr><td colSpan={10} className="px-4 py-12 text-center">
                  <ShoppingCart className="w-10 h-10 text-ink-faint mx-auto mb-2" strokeWidth={1.5} />
                  <p className="text-ink-muted text-sm">{search ? "No POs match." : "No purchase orders yet."}</p>
                  {!search && <button onClick={() => setIsOpen(true)} className="mt-3 text-sm text-leaf-600 hover:underline">Create your first PO →</button>}
                </td></tr>
              ) : filteredOrders.map((po) => (
                <tr key={po.id} className="hover:bg-surface-subtle/50 transition-colors">
                  <td className="px-4 py-3 font-mono text-xs font-semibold text-leaf-700">{po.po_number}
                    {requestsOf(po).map((r) => <span key={r} className="block font-normal text-ink-muted">{r}</span>)}
                    {po.request_waived_reason && <span className="block max-w-[180px] font-sans font-normal text-amber-700">No request: {po.request_waived_reason}</span>}
                  </td>
                  <td className="px-4 py-3 text-xs text-ink-muted whitespace-nowrap">{formatDate(po.po_date)}</td>
                  <td className="px-4 py-3 font-medium text-ink">{po.parties?.name ?? "—"}</td>
                  <td className="px-4 py-3 text-xs text-ink-muted">{po.reference_no ?? "—"}</td>
                  <td className="px-4 py-3 text-xs text-ink-muted whitespace-nowrap">{po.expected_delivery_date ? formatDate(po.expected_delivery_date) : "—"}</td>
                  <td className="px-4 py-3 text-right text-xs">{formatCurrency(po.total_taxable_amount)}</td>
                  <td className="px-4 py-3 text-right text-xs text-ink-muted">{formatCurrency(po.total_gst_amount)}</td>
                  <td className="px-4 py-3 text-right font-semibold">{formatCurrency(po.total_amount)}</td>
                  <td className="px-4 py-3"><span className={`${STATUS_BADGE[po.status] ?? "badge"} text-xs`}>{po.status.replace(/_/g," ")}</span><EntryNote row={po} /></td>
                  <td className="px-4 py-3">
                    <div className="flex gap-1">
                      {!draftsOnly && (STATUS_ACTIONS[po.status] ?? []).map((a) => (
                        <button key={a.next} onClick={() => handleStatusUpdate(po.id, a.next)}
                          className="text-xs px-2 py-1 rounded border transition-colors border-surface-border text-ink-muted hover:bg-surface-subtle">{a.label}</button>
                      ))}
                      <EntryActions type="purchase_orders" id={po.id} number={po.po_number} status={po.status} right={right}
                        busy={edit.opening} onEdit={() => edit.open(po.id, fillFrom)} />
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      {/* Create PO Slide-over */}
      {isOpen && <div className="fixed inset-0 bg-black/20 z-40" onClick={closeForm} />}
      <div className={`fixed inset-y-0 right-0 w-[680px] bg-white shadow-xl z-50 flex flex-col transform transition-transform duration-300 ${isOpen ? "translate-x-0" : "translate-x-full"}`}>
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border bg-surface-subtle shrink-0">
          <h2 className="text-base font-semibold text-ink">{edit.entry ? "Edit Purchase Order" : "New Purchase Order"}</h2>
          <button onClick={closeForm} aria-label="Close"><X className="w-5 h-5 text-ink-muted" /></button>
        </div>
        <div className="flex-1 overflow-y-auto">
          <form key={edit.entry?.id ?? "new"} action={handleCreate} className="px-6 py-4 space-y-5">
            <EditBanner edit={edit} />
            <input type="hidden" name="terms_and_conditions" value={old?.terms_and_conditions ?? ""} />
            {edit.entry ? null : request
              ? <p className="rounded-lg border border-leaf-600/30 bg-leaf-50 p-3 text-sm text-ink">From purchase request <b>{request.request_number}</b>: {request.reason}. Remove a product to buy it on another order.</p>
              : <p className="rounded-lg border border-amber-300 bg-amber-50 p-3 text-sm text-amber-900">An order can only be sent on an approved request. Start from <Link href="/purchases/requests" className="font-medium underline">Purchase Requests</Link>{isAdmin ? ", or give your reason when you mark this order as sent." : "; an admin can send this one without."}</p>}
            {/* Header */}
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className="form-label">Supplier *</label>
                <LookupSelect name="supplier_id" required defaultValue={old?.supplier_id ?? request?.supplier_id ?? ""} options={partyOptions(lookups.parties.filter((p) => p.isSupplier))} placeholder="Choose supplier…" />
              </div>
              <div>
                <label className="form-label">PO Date *</label>
                <input type="date" name="po_date" defaultValue={old?.po_date ?? today} required
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className="form-label">Expected Delivery</label>
                <input type="date" name="expected_delivery_date" defaultValue={old?.expected_delivery_date ?? ""}
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
              <div>
                <label className="form-label">Deliver To Location</label>
                <LookupSelect name="deliver_to_location" defaultValue={old?.deliver_to_location ?? request?.location_id ?? ""} options={locationOptions(lookups.locations)} placeholder="Choose godown / depot…" />
              </div>
            </div>
            <div className="grid grid-cols-3 gap-4">
              <div>
                <label className="form-label">Payment Terms (days)</label>
                <input type="number" name="payment_terms_days" defaultValue={old?.payment_terms_days ?? 30} min="0" max="365"
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
              <div>
                <label className="form-label">Discount %</label>
                <input type="number" name="discount_percent" defaultValue={old?.discount_percent ?? 0} min="0" max="100" step="0.01"
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
              <div>
                <label className="form-label">Reference No.</label>
                <input name="reference_no" defaultValue={old?.reference_no ?? ""} placeholder="Your ref / supplier ref"
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20" />
              </div>
            </div>
            <div>
              <label className="form-label">Narration</label>
              <textarea name="narration" rows={2} defaultValue={old?.narration ?? ""} placeholder="Purchase order remarks…"
                className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-navy-500/20 resize-none" />
            </div>

            {/* Line Items */}
            <div>
              <div className="flex items-center justify-between mb-2">
                <label className="form-label mb-0">Line Items *</label>
                <button type="button" onClick={addLine}
                  className="inline-flex items-center gap-1 text-xs text-leaf-600 hover:underline font-medium">
                  <Plus className="w-3.5 h-3.5" />Add Line
                </button>
              </div>
              {lines.length === 0 ? (
                <div className="border border-dashed border-surface-border rounded-lg p-6 text-center">
                  <p className="text-sm text-ink-muted">No lines added yet.</p>
                  <button type="button" onClick={addLine} className="mt-2 text-xs text-leaf-600 hover:underline">+ Add first product</button>
                </div>
              ) : (
                <div className="space-y-2">
                  {lines.map((line, i) => (
                    <div key={line.id} className="border border-surface-border rounded-lg p-3 space-y-2 bg-surface-subtle/30">
                      <div className="flex items-center justify-between">
                        <span className="text-xs font-medium text-ink-muted">Line {i + 1}
                          {line.max !== undefined && <span className={line.ordered_qty > line.max ? "ml-2 text-red-600" : "ml-2 font-normal"}>approved and not yet ordered: {line.max.toLocaleString("en-IN")} {line.unit_of_measure}</span>}
                        </span>
                        <button type="button" onClick={() => removeLine(line.id)}>
                          <Trash2 className="w-3.5 h-3.5 text-danger-400 hover:text-danger-600" />
                        </button>
                      </div>
                      <div className="grid grid-cols-3 gap-2">
                        <div>
                          <label className="text-xs text-ink-muted">Product *</label>
                          <LookupSelect value={line.product_id} onChange={(v) => pickProduct(line.id, v)} options={productOptions(lookups.products)}
                            placeholder="Choose product…" className="w-full border border-surface-border rounded px-2 py-1.5 text-xs bg-white" />
                        </div>
                        <div>
                          <label className="text-xs text-ink-muted">Qty *</label>
                          <input type="number" value={line.ordered_qty} min={0.001} step={0.001}
                            onChange={(e) => updateLine(line.id, "ordered_qty", parseFloat(e.target.value))}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                        </div>
                        <div>
                          <label className="text-xs text-ink-muted">UoM *</label>
                          <input value={line.unit_of_measure} onChange={(e) => updateLine(line.id, "unit_of_measure", e.target.value)}
                            placeholder="BAG / KG / MT" className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                        </div>
                      </div>
                      <div className="grid grid-cols-3 gap-2">
                        <div>
                          <label className="text-xs text-ink-muted">Unit Price (ex-GST) *</label>
                          <input type="number" value={line.unit_price} min={0} step={0.01}
                            onChange={(e) => updateLine(line.id, "unit_price", parseFloat(e.target.value))}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                        </div>
                        <div>
                          <label className="text-xs text-ink-muted">Discount %</label>
                          <input type="number" value={line.discount_percent} min={0} max={100} step={0.01}
                            onChange={(e) => updateLine(line.id, "discount_percent", parseFloat(e.target.value))}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20" />
                        </div>
                        <div>
                          <label className="text-xs text-ink-muted">GST %</label>
                          <select value={line.gst_rate} onChange={(e) => updateLine(line.id, "gst_rate", parseFloat(e.target.value))}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-navy-500/20 bg-white">
                            {[0,5,12,18,28].map((r) => <option key={r} value={r}>{r}%</option>)}
                          </select>
                        </div>
                      </div>
                      <div className="text-right text-xs text-ink-muted">
                        Taxable: <span className="font-medium text-ink">
                          {formatCurrency(line.ordered_qty * line.unit_price * (1 - line.discount_percent / 100))}
                        </span>
                        {" "} + GST: <span className="font-medium text-ink">
                          {formatCurrency(line.ordered_qty * line.unit_price * (1 - line.discount_percent / 100) * line.gst_rate / 100)}
                        </span>
                      </div>
                    </div>
                  ))}
                  {/* Footer totals */}
                  <div className="border-t border-surface-border pt-3 space-y-1 text-sm text-right">
                    <div className="flex justify-between text-ink-muted"><span>Taxable Amount</span><span>{formatCurrency(totals.taxable)}</span></div>
                    <div className="flex justify-between text-ink-muted"><span>GST</span><span>{formatCurrency(totals.gst)}</span></div>
                    <div className="flex justify-between font-semibold text-ink text-base"><span>Total</span><span>{formatCurrency(totals.taxable + totals.gst)}</span></div>
                  </div>
                </div>
              )}
            </div>

            {/* Submit */}
            <div className="flex gap-3 pt-4 border-t border-surface-border sticky bottom-0 bg-white pb-2">
              <button type="submit" disabled={isPending}
                className="flex-1 bg-navy-950 text-white py-2 rounded-lg text-sm font-medium hover:bg-navy-800 disabled:opacity-60 inline-flex items-center justify-center gap-2">
                {isPending && <Loader2 className="w-4 h-4 animate-spin" />}
                {edit.entry ? "Save correction" : "Create Purchase Order"}
              </button>
              <button type="button" onClick={() => { setLines([]); closeForm(); }}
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
