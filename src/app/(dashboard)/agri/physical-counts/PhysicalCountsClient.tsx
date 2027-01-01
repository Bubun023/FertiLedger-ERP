"use client";

import { istToday } from "@/lib/ist";
import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { ClipboardList } from "lucide-react";
import { cn, formatDate, formatDateTime } from "@/lib/utils";
import { recordPhysicalCount, type PhysicalCount } from "@/actions/agri";

const today = istToday;
const q = (n: number) => Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 });

export default function PhysicalCountsClient({
  initialCounts, locations, products,
}: {
  initialCounts: PhysicalCount[];
  locations: { id: string; name: string }[];
  products: { id: string; name: string; uom: string }[];
}) {
  const router = useRouter();
  const [locationId, setLocationId] = useState("");
  const [productId, setProductId] = useState("");
  const [countDate, setCountDate] = useState(today());
  const [counted, setCounted] = useState("");
  const [remarks, setRemarks] = useState("");
  const [pending, start] = useTransition();

  const uom = products.find((p) => p.id === productId)?.uom ?? "";

  function save() {
    const n = Number(counted);
    if (counted.trim() === "" || Number.isNaN(n)) { toast.error("Enter the counted quantity"); return; }
    start(async () => {
      const res = await recordPhysicalCount({ locationId, productId, countDate, counted: n, remarks: remarks.trim() || undefined });
      if (!res.success) { toast.error(res.error); return; }
      if (res.variance === 0) toast.success(`Count saved: agrees with the books (${q(res.bookQty)}).`);
      else toast.warning(`Count saved: books show ${q(res.bookQty)}, difference ${res.variance > 0 ? "+" : ""}${q(res.variance)}.`);
      setCounted(""); setRemarks("");
      router.refresh();
    });
  }

  return (
    <div className="space-y-6">
      <div className="card p-5 space-y-4">
        <h2 className="text-sm font-semibold flex items-center gap-2"><ClipboardList className="w-4 h-4" />Record a count</h2>
        <div className="grid grid-cols-1 sm:grid-cols-5 gap-3">
          <label className="text-xs text-ink-muted">Location *
            <select className="form-input w-full" value={locationId} onChange={(e) => setLocationId(e.target.value)}>
              <option value="">Choose…</option>
              {locations.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted sm:col-span-2">Product *
            <select className="form-input w-full" value={productId} onChange={(e) => setProductId(e.target.value)}>
              <option value="">Choose…</option>
              {products.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted">Count date *
            <input type="date" max={today()} className="form-input w-full" value={countDate} onChange={(e) => setCountDate(e.target.value)} />
          </label>
          <label className="text-xs text-ink-muted">Counted quantity * {uom && <span className="text-ink-faint">({uom})</span>}
            <input type="number" min={0} step="0.001" className="form-input w-full" value={counted} onChange={(e) => setCounted(e.target.value)} />
          </label>
        </div>
        <label className="text-xs text-ink-muted block">Remarks (required when the count differs from the books)
          <input className="form-input w-full" maxLength={500} value={remarks} onChange={(e) => setRemarks(e.target.value)}
            placeholder="e.g. 3 bags torn, kept aside" />
        </label>
        <button onClick={save} disabled={pending || !locationId || !productId || !counted} className="btn-primary disabled:opacity-50">
          {pending ? "Saving…" : "Save count"}
        </button>
      </div>

      <div className="card overflow-x-auto">
        {initialCounts.length === 0 ? (
          <p className="p-10 text-center text-sm text-ink-muted">No counts recorded yet.</p>
        ) : (
          <table className="data-table">
            <thead><tr><th>Count date</th><th>Location</th><th>Product</th><th>Batch</th><th className="text-right">Counted</th><th className="text-right">Books</th><th className="text-right">Difference</th><th>Remarks</th><th>Recorded</th></tr></thead>
            <tbody>
              {initialCounts.map((c) => (
                <tr key={c.id}>
                  <td className="text-sm">{formatDate(c.count_date)}</td>
                  <td className="text-sm">{c.locations?.name ?? "—"}</td>
                  <td className="text-sm">{c.products?.name ?? "—"}</td>
                  <td className="font-mono text-xs">{c.batch_register?.batch_number ?? "All"}</td>
                  <td className="text-right font-mono text-sm">{q(c.counted_qty)}</td>
                  <td className="text-right font-mono text-sm">{q(c.book_qty)}</td>
                  <td className={cn("text-right font-mono text-sm", Number(c.variance_qty) !== 0 && "text-danger-600 font-semibold")}>
                    {Number(c.variance_qty) > 0 ? "+" : ""}{q(c.variance_qty)}
                  </td>
                  <td className="text-sm max-w-[260px]">{c.remarks ?? "—"}</td>
                  <td className="text-xs text-ink-faint">{formatDateTime(c.created_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
