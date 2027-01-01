"use client";

import { useState, useTransition } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { X, AlertCircle, Undo2 } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { cancelFarmerSale, reissueFarmerSale } from "@/actions/fms";
import ListFilterBar from "@/components/lists/ListFilterBar";
import ListPager from "@/components/lists/ListPager";
import { useListFilters } from "@/components/lists/useListFilters";
import { orderQuery } from "@/lib/order-list";
import type { FarmerSaleRow, ReissueFilters, ReissueList } from "@/lib/sales-list";
import { VOUCHER_PAGE_SIZE } from "@/lib/voucher-list";

const n = (v: number | undefined) => (v ?? 0).toLocaleString("en-IN");

export default function FmsReissueClient({ list }: { list: ReissueList }) {
  const router = useRouter();
  const { rows: sales, filters } = list, done = filters.show === "DONE";
  const { search, setSearch, loading, go } = useListFilters(filters, (f) => `/fms/reissue${orderQuery(f)}`);
  const [target, setTarget] = useState<FarmerSaleRow | null>(null);
  const [reason, setReason] = useState("");
  const [newPos, setNewPos] = useState("");
  const [qty, setQty] = useState("");
  const [price, setPrice] = useState("");
  const [subsidy, setSubsidy] = useState("");
  const [pending, start] = useTransition();

  const posted = target?.status === "POSTED";

  function open(r: FarmerSaleRow) {
    setTarget(r);
    setReason("");
    setNewPos("");
    setQty(String(Number(r.qty_sold)));
    setPrice(String(Number(r.selling_price_per_unit)));
    setSubsidy(String(Number(r.subsidy_per_unit)));
  }

  function run(reissue: boolean) {
    if (!target) return;
    start(async () => {
      if (reissue) {
        const res = await reissueFarmerSale({
          saleId: target.id,
          reason,
          newPosId: newPos,
          qty: Number(qty),
          sellingPrice: Number(price),
          subsidyPerUnit: Number(subsidy),
        });
        if (!res.success) { toast.error(res.error ?? "Reissue failed"); return; }
        toast.success(`Cancelled ${target.sale_number}; reissued as ${res.newSaleNumber}. Post it from Sales → Memo Sales.`);
      } else {
        const res = await cancelFarmerSale(target.id, reason);
        if (!res.success) { toast.error(res.error ?? "Cancel failed"); return; }
        toast.success(`${target.sale_number} cancelled.`);
      }
      setTarget(null);
      router.refresh();
    });
  }

  return (
    <div className="space-y-6">
      <div className="border border-gold-200 bg-gold-50 rounded-lg px-4 py-3 text-sm text-gold-800 flex items-start gap-2">
        <AlertCircle className="w-4 h-4 mt-0.5 shrink-0" />
        <span>
          Cancelling a <strong>posted</strong> sale returns the stock and reverses the accounting entry (dated today). A cancelled sale&apos;s PoS ID can
          never be used again, so a reissue needs a <strong>new PoS transaction ID</strong>. Remember to reverse the original transaction on the
          FMS portal as well.
        </span>
      </div>

      <ListFilterBar<ReissueFilters> filters={filters} counts={list.counts} statuses={[]} shows={[]}
        first={[{ label: `Can be cancelled (${n(list.counts.CANCELLABLE)})`, on: !done, change: { show: "ALL" } }, { label: `Cancelled (${n(list.counts.DONE)})`, on: done, change: { show: "DONE" } }]}
        placeholder="Farmer, phone, sale no., PoS ID, product…" search={search} setSearch={setSearch} go={go} />

      <div className="card overflow-hidden">
        <div className={cn("overflow-x-auto transition-opacity", loading && "opacity-50")} aria-busy={loading}>
          {sales.length === 0 ? (
            <p className="p-10 text-center text-sm text-ink-muted">{done ? "No cancelled sale found." : "No sale that can be cancelled found. A sale whose subsidy is already claimed cannot be cancelled here."}</p>
          ) : done ? (
            <table className="data-table">
              <thead><tr><th>Sale No</th><th>Sale date</th><th>Cancelled</th><th>Farmer</th><th>Product</th><th>PoS ID (used up)</th><th>Reason</th><th>Reissued as</th></tr></thead>
              <tbody>
                {sales.map((r) => (
                  <tr key={r.id}>
                    <td className="font-mono text-sm whitespace-nowrap">{r.sale_number}</td>
                    <td className="text-sm">{formatDate(r.sale_date)}</td>
                    <td className="text-sm">{r.cancelled_at ? formatDate(r.cancelled_at) : "—"}</td>
                    <td className="text-sm">{r.farmer_name}</td>
                    <td className="text-sm">{r.product}<span className="block text-xs text-ink-muted">{r.qty_sold} {r.unit_of_measure}</span></td>
                    <td className="font-mono text-xs">{r.pos_transaction_id ?? "—"}</td>
                    <td className="text-sm max-w-[260px]">{r.cancel_reason}</td>
                    <td className="font-mono text-sm whitespace-nowrap">{r.reissued_as ? <Link href={`/sales/memo?q=${encodeURIComponent(r.reissued_as)}`} className="text-leaf-700 hover:underline">{r.reissued_as}</Link> : "—"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : (
            <table className="data-table">
              <thead><tr><th>Sale No</th><th>Date</th><th>Farmer</th><th>Product</th><th>Qty</th><th>Subsidy</th><th>PoS ID</th><th>Status</th><th></th></tr></thead>
              <tbody>
                {sales.map((r) => (
                  <tr key={r.id}>
                    <td className="font-mono text-sm text-leaf-700 whitespace-nowrap">{r.sale_number}</td>
                    <td className="text-sm">{formatDate(r.sale_date)}</td>
                    <td className="text-sm">{r.farmer_name}<span className="block text-xs text-ink-muted">{[r.farmer_village, r.farmer_phone].filter(Boolean).join(" · ")}</span></td>
                    <td className="text-sm">{r.product}</td>
                    <td className="font-mono text-sm whitespace-nowrap">{r.qty_sold} {r.unit_of_measure}</td>
                    <td className="font-mono text-sm">{formatCurrency(r.total_subsidy_amount)}</td>
                    <td className="font-mono text-xs">{r.pos_transaction_id ?? "—"}</td>
                    <td><span className={cn("badge text-2xs", r.status === "POSTED" ? "badge-success" : "badge-warning")}>{r.status.replace(/_/g, " ")}</span></td>
                    <td><button onClick={() => open(r)} className="btn-ghost text-xs flex items-center gap-1 whitespace-nowrap"><Undo2 className="w-3 h-3" />Cancel / Reissue</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
        <ListPager page={filters.page} size={VOUCHER_PAGE_SIZE} shown={sales.length} total={list.total} noun="sales" loading={loading} onPage={(page) => go({ page })} />
      </div>

      {target && (
        <>
          <div className="fixed inset-0 bg-black/50 z-40" onClick={() => setTarget(null)} aria-hidden />
          <div className="fixed z-50 left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2 w-full max-w-lg max-h-[90vh] overflow-y-auto bg-white rounded-xl shadow-xl p-6 space-y-4">
            <div className="flex items-center justify-between">
              <h2 className="text-lg font-semibold">Cancel {target.sale_number}</h2>
              <button onClick={() => setTarget(null)} className="p-1.5 hover:bg-surface-border rounded-lg" aria-label="Close"><X className="w-5 h-5" /></button>
            </div>
            <p className="text-sm text-ink-muted">
              {target.farmer_name} · {Number(target.qty_sold)} {target.unit_of_measure} of {target.product} · PoS {target.pos_transaction_id ?? "none"}
              {posted ? " · stock and accounts will be reversed" : " · not yet posted, so no accounting effect"}
            </p>
            <label className="text-xs text-ink-muted block">Reason for cancelling *
              <textarea className="form-input w-full" rows={2} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. Wrong quantity keyed at the PoS machine" /></label>

            <div className="border-t border-surface-border pt-3 space-y-3">
              <p className="text-sm font-medium">Reissue (optional)</p>
              <label className="text-xs text-ink-muted block">New PoS transaction ID *
                <input className="form-input w-full font-mono" value={newPos} onChange={(e) => setNewPos(e.target.value)} placeholder="Must differ from every earlier PoS ID" /></label>
              <div className="grid grid-cols-3 gap-3">
                <label className="text-xs text-ink-muted">Qty<input type="number" step="0.001" min="0" className="form-input w-full" value={qty} onChange={(e) => setQty(e.target.value)} /></label>
                <label className="text-xs text-ink-muted">Selling price<input type="number" step="0.01" min="0" className="form-input w-full" value={price} onChange={(e) => setPrice(e.target.value)} /></label>
                <label className="text-xs text-ink-muted">Subsidy / unit<input type="number" step="0.01" min="0" className="form-input w-full" value={subsidy} onChange={(e) => setSubsidy(e.target.value)} /></label>
              </div>
              <p className="text-xs text-ink-faint">The replacement is dated today and starts as &quot;PoS recorded&quot;; amounts are recomputed by the system. Post it afterwards to move stock.</p>
            </div>

            <div className="flex flex-wrap gap-2 justify-end pt-2">
              <button onClick={() => setTarget(null)} className="btn-ghost">Close</button>
              <button onClick={() => run(false)} disabled={pending || reason.trim().length < 3} className="btn-ghost text-danger-600 disabled:opacity-50">Cancel only</button>
              <button onClick={() => run(true)} disabled={pending || reason.trim().length < 3 || !newPos.trim()} className="btn-primary disabled:opacity-50">
                {pending ? "Working…" : "Cancel & reissue"}
              </button>
            </div>
          </div>
        </>
      )}
    </div>
  );
}
