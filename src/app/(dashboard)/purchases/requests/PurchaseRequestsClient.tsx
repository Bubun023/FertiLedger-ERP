"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { Check, ClipboardCheck, Pencil, Plus, ShoppingCart, Trash2, X } from "lucide-react";
import { toast } from "sonner";
import { closePurchaseRequest, decidePurchaseRequest, savePurchaseRequest } from "@/actions/purchase-requests";
import type { FormLookups } from "@/actions/lookups";
import LookupSelect, { locationOptions, partyOptions, productOptions } from "@/components/forms/LookupSelect";
import { istToday } from "@/lib/daily-work";
import { estimate, requestLabel, toOrder, type PurchaseRequest } from "@/lib/purchase-requests";
import { cn, formatCurrency, formatDate } from "@/lib/utils";

const TONE = { warning: "badge-warning", info: "badge-info", success: "badge-success", danger: "badge-danger", plain: "badge" } as const;
const n = (v: number) => v.toLocaleString("en-IN", { maximumFractionDigits: 3 });
type Tab = "waiting" | "order" | "all";

export default function PurchaseRequestsClient({ requests, lookups, userId, canRaise, canDecide }: {
  requests: PurchaseRequest[]; lookups: FormLookups; userId: string; canRaise: boolean; canDecide: boolean;
}) {
  const waiting = requests.filter((r) => r.status === "PENDING");
  const ordering = requests.filter(toOrder);
  const [tab, setTab] = useState<Tab>(waiting.length ? "waiting" : ordering.length ? "order" : "all");
  const [form, setForm] = useState<{ request?: PurchaseRequest } | null>(null);
  const shown = tab === "waiting" ? waiting : tab === "order" ? ordering : requests;

  return (
    <div className="mx-auto max-w-6xl space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Purchase Requests</h1>
          <p className="page-subtitle">Ask for goods, get the owner&apos;s approval, then make the purchase order</p>
        </div>
        {canRaise && <button className="btn btn-primary inline-flex items-center gap-2" onClick={() => setForm({})}><Plus className="h-4 w-4" /> New request</button>}
      </div>

      <div className="flex gap-1 border-b border-surface-border" role="tablist">
        {([["waiting", `Waiting for approval (${waiting.length})`], ["order", `Approved, to order (${ordering.length})`], ["all", `All (${requests.length})`]] as const).map(([k, label]) => (
          <button key={k} role="tab" aria-selected={tab === k} onClick={() => setTab(k)}
            className={cn("px-4 py-2 text-sm font-medium border-b-2 -mb-px", tab === k ? "border-leaf-600 text-leaf-700" : "border-transparent text-ink-muted hover:text-ink")}>{label}</button>
        ))}
      </div>

      {shown.length === 0 && (
        <div className="card flex flex-col items-center gap-3 p-12 text-center text-sm text-ink-muted">
          <ClipboardCheck className="h-8 w-8 text-ink-faint" />
          {tab === "waiting" ? "No request is waiting for approval." : tab === "order" ? "Nothing approved is left to order." : "No purchase requests yet."}
        </div>
      )}
      {/* the line ids change when a request is corrected: the card then starts again with the new quantities */}
      {shown.map((r) => <RequestCard key={r.id + (r.lines[0]?.id ?? "")} r={r} mine={r.created_by === userId} canRaise={canRaise} canDecide={canDecide} onEdit={() => setForm({ request: r })} />)}

      {form && <RequestForm request={form.request} lookups={lookups} onClose={() => setForm(null)} onSaved={() => { setForm(null); setTab("waiting"); }} />}
    </div>
  );
}

function RequestCard({ r, mine, canRaise, canDecide, onEdit }: { r: PurchaseRequest; mine: boolean; canRaise: boolean; canDecide: boolean; onEdit: () => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [qty, setQty] = useState<Record<string, string>>(() => Object.fromEntries(r.lines.map((l) => [l.id, String(l.qty)])));
  const deciding = canDecide && r.status === "PENDING";
  const decided = r.lines.some((l) => l.approved_qty != null);
  const label = requestLabel(r);
  const est = estimate(r.lines.map((l) => ({ qty: deciding ? Number(qty[l.id]) || 0 : l.approved_qty ?? l.qty, est_rate: l.est_rate })));

  const run = (what: () => Promise<{ success: boolean; error?: string }>, done: string) => start(async () => {
    const res = await what();
    if (res.success) toast.success(done); else toast.error(res.error ?? "Could not save.", { duration: 10000 });
    router.refresh();
  });
  const approve = () => {
    if (r.lines.some((l) => qty[l.id].trim() === "")) { toast.error("Enter the approved quantity of every product (0 = not approved)."); return; }
    run(() => decidePurchaseRequest(r.id, true, Object.fromEntries(r.lines.map((l) => [l.id, Number(qty[l.id])]))), `${r.request_number} approved`);
  };
  const reject = () => {
    const why = window.prompt(`Why is ${r.request_number} rejected?`)?.trim();
    if (why) run(() => decidePurchaseRequest(r.id, false, {}, why), `${r.request_number} rejected`);
  };
  const close = () => {
    const why = window.prompt(r.orders.length ? `Why will the rest of ${r.request_number} not be bought?` : `Why is ${r.request_number} not needed any more?`)?.trim();
    if (why) run(() => closePurchaseRequest(r.id, why), `${r.request_number} closed`);
  };

  return (
    <section className="card p-0" aria-label={r.request_number}>
      <div className="flex flex-wrap items-start justify-between gap-3 px-5 pt-4">
        <div className="min-w-0">
          <p className="flex flex-wrap items-center gap-2">
            <span className="font-mono text-sm font-semibold text-ink">{r.request_number}</span>
            <span className={cn("badge text-xs", TONE[label.tone])}>{label.text}</span>
          </p>
          <p className="mt-1 text-sm text-ink">{r.reason}</p>
          <p className="mt-0.5 text-xs text-ink-muted">
            {formatDate(r.request_date)} by {r.created_by_name ?? "—"}
            {r.needed_by && <> · needed by <span className={cn(r.needed_by < istToday() && ["PENDING", "APPROVED"].includes(r.status) && "font-medium text-red-600")}>{formatDate(r.needed_by)}</span></>}
            {r.supplier_name && <> · from {r.supplier_name}</>}
            {r.location_name && <> · to {r.location_name}</>}
          </p>
          {r.decided_by_name && <p className="mt-0.5 text-xs text-ink-muted">{r.status === "REJECTED" ? "Rejected" : "Approved"} by {r.decided_by_name}{r.decision_note && <>: {r.decision_note}</>}</p>}
          {r.close_reason && <p className="mt-0.5 text-xs text-ink-muted">Closed by {r.closed_by_name ?? "—"}: {r.close_reason}</p>}
          {r.orders.length > 0 && <p className="mt-0.5 text-xs text-ink-muted">Orders: {r.orders.map((o) => `${o.po_number} (${o.status.toLowerCase().replace(/_/g, " ")})`).join(", ")}</p>}
        </div>
        <div className="flex flex-wrap gap-2">
          {deciding && <>
            <button disabled={pending} onClick={approve} className="btn btn-primary btn-sm inline-flex items-center gap-1"><Check className="h-4 w-4" /> Approve</button>
            <button disabled={pending} onClick={reject} className="btn btn-secondary btn-sm inline-flex items-center gap-1 text-red-700"><X className="h-4 w-4" /> Reject</button>
          </>}
          {canRaise && toOrder(r) && <Link href={`/purchases/orders?request=${r.id}`} className="btn btn-primary btn-sm inline-flex items-center gap-1"><ShoppingCart className="h-4 w-4" /> Make purchase order</Link>}
          {canRaise && (mine || canDecide) && ["PENDING", "REJECTED"].includes(r.status) && (
            <button disabled={pending} onClick={onEdit} className="btn btn-secondary btn-sm inline-flex items-center gap-1"><Pencil className="h-3.5 w-3.5" /> {r.status === "REJECTED" ? "Correct and send again" : "Change"}</button>
          )}
          {canRaise && (mine || canDecide) && (r.status === "PENDING" || toOrder(r)) && <button disabled={pending} onClick={close} className="btn btn-ghost btn-sm">{r.orders.length ? "Close the rest" : "Not needed"}</button>}
        </div>
      </div>
      <div className="mt-3 overflow-x-auto">
        <table className="stack-phone w-full text-sm">
          <thead className="border-y border-surface-border bg-surface-subtle text-xs text-ink-muted">
            <tr>
              <th className="px-5 py-2 text-left font-medium">Product</th>
              <th className="px-3 py-2 text-right font-medium">Stock now</th>
              <th className="px-3 py-2 text-right font-medium">Asked</th>
              {(deciding || decided) && <th className="px-3 py-2 text-right font-medium">Approved</th>}
              {decided && !deciding && <th className="px-3 py-2 text-right font-medium">Ordered</th>}
              <th className="px-3 py-2 text-right font-medium">Expected rate</th>
              <th className="px-5 py-2 text-right font-medium">Last bought at</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-surface-border">
            {r.lines.map((l) => (
              <tr key={l.id}>
                <td className="px-5 py-2 font-medium sm:font-normal">{l.product}{l.note && <span className="block text-xs text-ink-muted">{l.note}</span>}</td>
                <td data-label="Stock now" className="whitespace-nowrap px-3 py-2 text-right text-ink-muted">{n(l.stock)}</td>
                <td data-label="Asked" className="whitespace-nowrap px-3 py-2 text-right">{n(l.qty)} {l.uom}</td>
                {deciding ? (
                  <td data-label="Approved" className="px-3 py-1 text-right">
                    <input type="number" min={0} step="any" value={qty[l.id]} aria-label={`Approved quantity of ${l.product}`} disabled={pending}
                      onChange={(e) => setQty((q) => ({ ...q, [l.id]: e.target.value }))} className="input w-28 py-1 text-right" />
                  </td>
                ) : decided && <td data-label="Approved" className={cn("px-3 py-2 text-right font-medium", l.approved_qty !== l.qty && "text-amber-700")}>{l.approved_qty == null ? "—" : n(l.approved_qty)}</td>}
                {decided && !deciding && <td data-label="Ordered" className="whitespace-nowrap px-3 py-2 text-right"><div>{n(l.ordered_qty)}{l.draft_qty > 0 && <span className="block text-xs text-ink-muted">+{n(l.draft_qty)} in draft</span>}</div></td>}
                <td data-label="Expected rate" className="px-3 py-2 text-right">{l.est_rate == null ? "—" : formatCurrency(l.est_rate)}</td>
                <td data-label="Last bought at" className={cn("px-5 py-2 text-right", l.est_rate != null && l.last_rate != null && l.est_rate > l.last_rate ? "text-amber-700" : "text-ink-muted")}>{l.last_rate == null ? "—" : formatCurrency(l.last_rate)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="border-t border-surface-border px-5 py-2 text-right text-sm text-ink-muted">
        Expected value without GST <b className="text-ink">{formatCurrency(est.total)}</b>{est.missing > 0 && <> ({est.missing} without a rate)</>}
      </p>
    </section>
  );
}

type FormLine = { key: number; product_id: string; qty: string; est_rate: string; note: string };
let nextKey = 1;
const blank = (): FormLine => ({ key: nextKey++, product_id: "", qty: "", est_rate: "", note: "" });

function RequestForm({ request, lookups, onClose, onSaved }: { request?: PurchaseRequest; lookups: FormLookups; onClose: () => void; onSaved: () => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [reason, setReason] = useState(request?.reason ?? "");
  const [neededBy, setNeededBy] = useState(request?.needed_by ?? "");
  const [supplier, setSupplier] = useState(request?.supplier_id ?? "");
  const [location, setLocation] = useState(request?.location_id ?? "");
  const [lines, setLines] = useState<FormLine[]>(() => request
    ? request.lines.map((l) => ({ key: nextKey++, product_id: l.product_id, qty: String(l.qty), est_rate: l.est_rate == null ? "" : String(l.est_rate), note: l.note ?? "" }))
    : [blank()]);
  const set = (key: number, patch: Partial<FormLine>) => setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)));
  const pick = (key: number, id: string) => {
    const p = lookups.products.find((x) => x.id === id);
    set(key, { product_id: id, est_rate: p?.purchasePrice ? String(p.purchasePrice) : "" });
  };
  const est = estimate(lines.map((l) => ({ qty: Number(l.qty) || 0, est_rate: l.est_rate === "" ? null : Number(l.est_rate) })));

  const submit = (e: React.FormEvent) => {
    e.preventDefault();
    start(async () => {
      const res = await savePurchaseRequest({
        id: request?.id, reason, needed_by: neededBy, supplier_id: supplier, location_id: location,
        lines: lines.map((l) => ({ product_id: l.product_id, qty: Number(l.qty), est_rate: l.est_rate === "" ? null : Number(l.est_rate), note: l.note })),
      });
      if (res.success) { toast.success(`${res.number} is waiting for approval`); onSaved(); router.refresh(); }
      else toast.error(res.error, { duration: 10000 });
    });
  };

  return (
    <>
      <div className="fixed inset-0 z-40 bg-black/30" onClick={onClose} />
      <form onSubmit={submit} role="dialog" aria-modal="true" aria-label="Purchase request" className="fixed inset-y-0 right-0 z-50 flex w-full max-w-2xl flex-col bg-white shadow-xl">
        <div className="flex items-center justify-between border-b border-surface-border px-6 py-4">
          <h2 className="font-semibold text-ink">{request ? `Change ${request.request_number}` : "New purchase request"}</h2>
          <button type="button" onClick={onClose} aria-label="Close"><X className="h-5 w-5 text-ink-muted" /></button>
        </div>
        <div className="flex-1 space-y-5 overflow-y-auto px-6 py-4">
          <div>
            <label className="form-label" htmlFor="rq-reason">What is it for? *</label>
            <input id="rq-reason" required minLength={5} maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Stock for the potato season" className="input w-full" />
          </div>
          <div className="grid gap-4 sm:grid-cols-2">
            <div>
              <label className="form-label" htmlFor="rq-supplier">Supplier, if known</label>
              <LookupSelect id="rq-supplier" value={supplier} onChange={setSupplier} options={partyOptions(lookups.parties.filter((p) => p.isSupplier && p.approval !== "REJECTED"))} placeholder="Not decided" />
            </div>
            <div>
              <label className="form-label" htmlFor="rq-location">Deliver to</label>
              <LookupSelect id="rq-location" value={location} onChange={setLocation} options={locationOptions(lookups.locations)} placeholder="Not decided" />
            </div>
            <div>
              <label className="form-label" htmlFor="rq-needed">Needed by</label>
              <input id="rq-needed" type="date" min={istToday()} value={neededBy} onChange={(e) => setNeededBy(e.target.value)} className="input w-full" />
            </div>
          </div>
          <div className="space-y-3">
            <p className="form-label mb-0">Products *</p>
            {lines.map((l, i) => {
              const p = lookups.products.find((x) => x.id === l.product_id);
              return (
                <div key={l.key} className="space-y-2 rounded-lg border border-surface-border p-3">
                  <div className="flex items-start gap-2">
                    <div className="min-w-0 flex-1">
                      <LookupSelect aria-label={`Product ${i + 1}`} required value={l.product_id} onChange={(v) => pick(l.key, v)} options={productOptions(lookups.products)} placeholder="Choose product…" />
                    </div>
                    {lines.length > 1 && <button type="button" aria-label={`Remove product ${i + 1}`} onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))} className="p-2 text-ink-muted hover:text-red-600"><Trash2 className="h-4 w-4" /></button>}
                  </div>
                  <div className="grid gap-2 sm:grid-cols-3">
                    <label className="text-xs text-ink-muted">Quantity{p && ` (${p.uom})`} *
                      <input type="number" required min="0.001" step="any" value={l.qty} onChange={(e) => set(l.key, { qty: e.target.value })} className="input mt-1 w-full" /></label>
                    <label className="text-xs text-ink-muted">Expected rate without GST
                      <input type="number" min={0} step="any" value={l.est_rate} onChange={(e) => set(l.key, { est_rate: e.target.value })} className="input mt-1 w-full" /></label>
                    <label className="text-xs text-ink-muted">Note
                      <input maxLength={200} value={l.note} onChange={(e) => set(l.key, { note: e.target.value })} className="input mt-1 w-full" /></label>
                  </div>
                </div>
              );
            })}
            <button type="button" onClick={() => setLines((ls) => [...ls, blank()])} className="inline-flex items-center gap-1 text-sm font-medium text-leaf-700 hover:underline"><Plus className="h-4 w-4" /> Add product</button>
          </div>
        </div>
        <div className="flex items-center justify-between gap-3 border-t border-surface-border px-6 py-4">
          <span className="text-sm text-ink-muted">Expected value <b className="text-ink">{formatCurrency(est.total)}</b></span>
          <div className="flex gap-2">
            <button type="button" onClick={onClose} className="btn btn-secondary">Cancel</button>
            <button type="submit" disabled={pending} className="btn btn-primary disabled:opacity-50">{pending ? "Saving…" : "Send for approval"}</button>
          </div>
        </div>
      </form>
    </>
  );
}
