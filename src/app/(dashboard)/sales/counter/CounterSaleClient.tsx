"use client";

import { istToday } from "@/lib/ist";
import { useMemo, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { toast } from "sonner";
import { Plus, Printer, ReceiptText, Store, Trash2 } from "lucide-react";
import type { FormLookups } from "@/actions/lookups";
import { createCounterMemo } from "@/actions/sales-invoices";
import SendInvoice from "@/components/sales/SendInvoice";
import LookupSelect, { productOptions } from "@/components/forms/LookupSelect";
import { describeSplit } from "@/lib/case-split";
import { formatCurrency } from "@/lib/utils";

export type RecentMemo = {
  id: string; invoice_number: string; invoice_date: string; customer_name: string | null; net_receivable: number; status: string;
};
type Line = { key: number; product_id: string; qty: string; unit_price: string; discount_percent: string };

const blank = (key: number): Line => ({ key, product_id: "", qty: "", unit_price: "", discount_percent: "0" });

export default function CounterSaleClient({ lookups, recent }: { lookups: FormLookups; recent: RecentMemo[] }) {
  const router = useRouter();
  const counters = lookups.locations.filter((l) => l.isRetailCounter);
  const [locationId, setLocationId] = useState(counters[0]?.id ?? "");
  const [buyer, setBuyer] = useState({ name: "", phone: "", place: "" });
  const [lines, setLines] = useState<Line[]>([blank(1)]);
  const [isPending, startTransition] = useTransition();

  // fertilizer goes to farmers through Farmer Sales (PoS), never on a counter memo
  const products = useMemo(() => lookups.products.filter((p) => p.category !== "FERTILIZER"), [lookups.products]);
  const onHand = (productId: string) => lookups.batches
    .filter((b) => b.productId === productId && b.locationId === locationId && (!b.expiry || b.expiry >= istToday()))
    .reduce((t, b) => t + b.qty, 0);

  const totals = useMemo(() => {
    let taxable = 0, gst = 0;
    for (const l of lines) {
      const p = products.find((x) => x.id === l.product_id);
      const t = Math.round((parseFloat(l.qty) || 0) * (parseFloat(l.unit_price) || 0) * (1 - (parseFloat(l.discount_percent) || 0) / 100) * 100) / 100;
      taxable += t;
      gst += Math.round(t * (p?.gstRate ?? 0)) / 100;
    }
    return { taxable, gst, total: taxable + gst };
  }, [lines, products]);

  const update = (key: number, patch: Partial<Line>) => setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)));
  const pickProduct = (key: number, id: string) => {
    const p = products.find((x) => x.id === id);
    update(key, { product_id: id, unit_price: p ? String(p.price || p.mrp || "") : "" });
  };

  function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!locationId) { toast.error("Choose the counter"); return; }
    const filled = lines.filter((l) => l.product_id);
    if (filled.length === 0) { toast.error("Add at least one item"); return; }
    for (const l of filled) {
      const q = parseFloat(l.qty) || 0;
      const name = products.find((p) => p.id === l.product_id)?.name ?? "item";
      if (q <= 0) { toast.error(`${name}: enter the quantity`); return; }
      if (q > onHand(l.product_id) + 1e-9) { toast.error(`${name}: only ${onHand(l.product_id)} at the counter`); return; }
    }
    startTransition(async () => {
      const res = await createCounterMemo({
        location_id: locationId, buyer_name: buyer.name, buyer_phone: buyer.phone, buyer_place: buyer.place,
        lines: filled.map((l) => ({ product_id: l.product_id, qty: parseFloat(l.qty) || 0,
          unit_price: parseFloat(l.unit_price) || 0, discount_percent: parseFloat(l.discount_percent) || 0 })),
      });
      if (res.success && res.invoiceId) {
        toast.success(`Memo ${res.invoiceNumber} posted`);
        setLines([blank(1)]); setBuyer({ name: "", phone: "", place: "" });
        router.refresh();
        window.open(`/sales/invoices/${res.invoiceId}/print?auto=1`, "_blank");
      } else toast.error(res.error ?? "Could not save the memo");
    });
  }

  if (counters.length === 0) {
    return (
      <div className="max-w-3xl mx-auto card p-10 text-center space-y-3">
        <Store className="mx-auto h-8 w-8 text-ink-faint" />
        <h1 className="text-lg font-semibold text-ink">No retail counter set up</h1>
        <p className="text-sm text-ink-muted">
          Open <Link className="text-leaf-700 underline" href="/master-data/locations">Master Data → Locations</Link>, edit the
          location the counter sells from and tick <b>Retail counter</b>.
        </p>
      </div>
    );
  }

  return (
    <div className="max-w-5xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Counter Sale</h1>
          <p className="page-subtitle">Cash memo for walk-in buyers: pesticides, seeds and other goods. Batches are taken earliest-expiry first.</p>
        </div>
      </div>

      <form onSubmit={submit} className="card p-5 space-y-5">
        <div className="grid grid-cols-1 gap-4 sm:grid-cols-4">
          <div>
            <label className="form-label" htmlFor="cs-loc">Counter</label>
            <select id="cs-loc" value={locationId} onChange={(e) => setLocationId(e.target.value)} className="input w-full">
              {counters.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </div>
          <div>
            <label className="form-label" htmlFor="cs-name">Buyer name</label>
            <input id="cs-name" value={buyer.name} onChange={(e) => setBuyer({ ...buyer, name: e.target.value })} className="input w-full" placeholder="Optional" />
          </div>
          <div>
            <label className="form-label" htmlFor="cs-phone">Mobile</label>
            <input id="cs-phone" value={buyer.phone} inputMode="numeric" maxLength={10}
              onChange={(e) => setBuyer({ ...buyer, phone: e.target.value.replace(/\D/g, "") })} className="input w-full" placeholder="Optional" />
          </div>
          <div>
            <label className="form-label" htmlFor="cs-place">Village / place</label>
            <input id="cs-place" value={buyer.place} onChange={(e) => setBuyer({ ...buyer, place: e.target.value })} className="input w-full" placeholder="Optional" />
          </div>
        </div>

        <table className="stack-phone w-full text-sm">
          <thead>
            <tr className="text-left text-xs text-ink-muted">
              <th className="pb-1 font-medium">Item</th>
              <th className="pb-1 font-medium text-right w-28">Qty</th>
              <th className="pb-1 font-medium text-right w-28">Rate</th>
              <th className="pb-1 font-medium text-right w-20">Disc %</th>
              <th className="pb-1 font-medium text-right w-28">Amount</th>
              <th className="w-8" />
            </tr>
          </thead>
          <tbody>
            {lines.map((l) => {
              const p = products.find((x) => x.id === l.product_id);
              const q = parseFloat(l.qty) || 0;
              const have = l.product_id ? onHand(l.product_id) : null;
              const amt = q * (parseFloat(l.unit_price) || 0) * (1 - (parseFloat(l.discount_percent) || 0) / 100);
              return (
                <tr key={l.key} className="border-t border-surface-border align-top">
                  <td className="py-2 pr-2">
                    <LookupSelect value={l.product_id} onChange={(v) => pickProduct(l.key, v)} options={productOptions(products)}
                      placeholder="Choose an item…" className="input w-full" />
                    {p && (
                      <p className={`mt-0.5 text-[11px] ${have !== null && q > have ? "text-red-600" : "text-ink-faint"}`}>
                        {have} {p.uom} at the counter · GST {p.gstRate}%{p.mrp ? ` · MRP ${formatCurrency(p.mrp)}` : ""}
                        {describeSplit(q, p.unitsPerCase) ? ` · ${describeSplit(q, p.unitsPerCase)}` : ""}
                      </p>
                    )}
                  </td>
                  <td data-label="Qty" className="py-2 pr-2">
                    <input aria-label="Quantity" type="number" min={0} step="any" value={l.qty} onChange={(e) => update(l.key, { qty: e.target.value })}
                      className="input w-full text-right" />
                  </td>
                  <td data-label="Rate" className="py-2 pr-2">
                    <input aria-label="Rate" type="number" min={0} step="any" value={l.unit_price} onChange={(e) => update(l.key, { unit_price: e.target.value })}
                      className="input w-full text-right" />
                  </td>
                  <td data-label="Disc %" className="py-2 pr-2">
                    <input aria-label="Discount percent" type="number" min={0} max={100} step="any" value={l.discount_percent}
                      onChange={(e) => update(l.key, { discount_percent: e.target.value })} className="input w-full text-right" />
                  </td>
                  <td data-label="Amount" className="py-2 pr-2 text-right tabular-nums">{formatCurrency(amt)}</td>
                  <td className="py-2">
                    {lines.length > 1 && (
                      <button type="button" aria-label="Remove item" onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))}
                        className="text-red-500 hover:text-red-700"><Trash2 className="h-4 w-4" /></button>
                    )}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
        <button type="button" onClick={() => setLines((ls) => [...ls, blank(Math.max(...ls.map((x) => x.key)) + 1)])}
          className="inline-flex items-center gap-1 text-xs font-medium text-leaf-700 hover:underline">
          <Plus className="h-3.5 w-3.5" /> Add item
        </button>

        <div className="flex flex-wrap items-center justify-between gap-4 border-t border-surface-border pt-4">
          <div className="text-sm text-ink-muted space-x-4">
            <span>Taxable {formatCurrency(totals.taxable)}</span>
            <span>GST {formatCurrency(totals.gst)}</span>
            <span className="text-base font-semibold text-ink">Total {formatCurrency(totals.total)}</span>
          </div>
          <button type="submit" disabled={isPending} className="btn btn-primary flex items-center gap-2 disabled:opacity-50">
            <ReceiptText className="h-4 w-4" /> {isPending ? "Saving…" : "Save & print memo"}
          </button>
        </div>
      </form>

      <div className="card overflow-x-auto">
        <p className="px-4 pt-4 text-sm font-semibold text-ink">Today&apos;s memos ({recent.length})</p>
        {recent.length === 0 ? <p className="p-4 text-sm text-ink-muted">None yet.</p> : (
          <table className="data-table w-full text-sm">
            <thead><tr><th>Memo No</th><th>Buyer</th><th>Total</th><th>Status</th><th></th></tr></thead>
            <tbody>
              {recent.map((r) => (
                <tr key={r.id}>
                  <td className="font-mono text-xs text-leaf-700">{r.invoice_number}</td>
                  <td>{r.customer_name ?? "—"}</td>
                  <td className="text-right">{formatCurrency(r.net_receivable)}</td>
                  <td><span className={r.status === "POSTED" ? "badge-success badge text-xs" : "badge-warning badge text-xs"}>{r.status}</span></td>
                  <td>
                    <Link href={`/sales/invoices/${r.id}/print`} target="_blank" aria-label={`Print ${r.invoice_number}`}
                      className="inline-flex rounded p-1 text-ink-muted hover:bg-surface-subtle hover:text-ink"><Printer className="h-4 w-4" /></Link>
                    {r.status === "POSTED" && <SendInvoice invoiceId={r.id} invoiceNumber={r.invoice_number} />}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
