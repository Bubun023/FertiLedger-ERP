"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Plus, Trash2, X } from "lucide-react";
import { toast } from "sonner";
import { recordCompanyLifting, saveCompanyAllocation, setAllocationOrder } from "@/actions/company-allocations";
import type { FormLookups } from "@/actions/lookups";
import LookupSelect, { locationOptions, partyOptions, productOptions } from "@/components/forms/LookupSelect";
import { SOURCE_LABEL, freeQty, toLift, type CompanyAllocation, type ShortOrder, type SourceType } from "@/lib/company-allocations";
import { istToday } from "@/lib/daily-work";
import { formatCurrency } from "@/lib/utils";

const n = (v: number) => v.toLocaleString("en-IN", { maximumFractionDigits: 3 });
const num = (s: string) => (s.trim() === "" ? NaN : Number(s));

function Panel({ title, sub, onClose, onSubmit, footer, children }: { title: string; sub?: string; onClose: () => void; onSubmit: () => void; footer: React.ReactNode; children: React.ReactNode }) {
  return (
    <>
      <div className="fixed inset-0 z-40 bg-black/30" onClick={onClose} />
      <form onSubmit={(e) => { e.preventDefault(); onSubmit(); }} role="dialog" aria-modal="true" aria-label={title} className="fixed inset-y-0 right-0 z-50 flex w-full max-w-2xl flex-col bg-white shadow-xl">
        <div className="flex items-center justify-between border-b border-surface-border px-6 py-4">
          <div><h2 className="font-semibold text-ink">{title}</h2>{sub && <p className="text-xs text-ink-muted">{sub}</p>}</div>
          <button type="button" onClick={onClose} aria-label="Close"><X className="h-5 w-5 text-ink-muted" /></button>
        </div>
        <div className="flex-1 space-y-5 overflow-y-auto px-6 py-4">{children}</div>
        <div className="flex flex-wrap items-center justify-end gap-2 border-t border-surface-border px-6 py-4">{footer}</div>
      </form>
    </>
  );
}

// ── the allocation ──────────────────────────────────────────────
type Line = { key: number; product_id: string; qty: string; rate: string };
let nextKey = 1;
const blank = (): Line => ({ key: nextKey++, product_id: "", qty: "", rate: "" });

export function AllocationForm({ allocation: a, lookups, onClose, onSaved }: { allocation?: CompanyAllocation; lookups: FormLookups; onClose: () => void; onSaved: (status: string) => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [f, setF] = useState({ supplier_id: a?.supplier_id ?? "", company_ref: a?.company_ref ?? "", allocation_date: a?.allocation_date ?? istToday(), valid_until: a?.valid_until ?? "",
    source_type: (a?.source_type ?? "RAIL_RACK") as SourceType, source_name: a?.source_name ?? "", note: a?.note ?? "" });
  const [lines, setLines] = useState<Line[]>(() => a ? a.lines.map((l) => ({ key: nextKey++, product_id: l.product_id, qty: String(l.qty), rate: l.rate == null ? "" : String(l.rate) })) : [blank()]);
  const set = (key: number, patch: Partial<Line>) => setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)));

  const submit = () => start(async () => {
    const r = await saveCompanyAllocation({ id: a?.id, ...f, lines: lines.map((l) => ({ product_id: l.product_id, qty: num(l.qty), rate: l.rate === "" ? null : Number(l.rate) })) });
    if (!r.success) { toast.error(r.error, { duration: 10000 }); return; }
    toast.success(r.status === "APPROVED" ? `${r.number} saved. The goods can be lifted.` : `${r.number} is waiting for approval`);
    onSaved(r.status); router.refresh();
  });

  return (
    <Panel title={a ? `Change ${a.allocation_number}` : "New company allocation"} onClose={onClose} onSubmit={submit} footer={<>
      <button type="button" onClick={onClose} className="btn btn-secondary">Cancel</button>
      <button type="submit" disabled={pending} className="btn btn-primary disabled:opacity-50">{pending ? "Saving…" : "Save"}</button></>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <div><label className="form-label" htmlFor="al-supplier">Company *</label>
          <LookupSelect id="al-supplier" required value={f.supplier_id} onChange={(v) => setF({ ...f, supplier_id: v })} options={partyOptions(lookups.parties.filter((p) => p.isSupplier && p.approval !== "REJECTED"))} /></div>
        <div><label className="form-label" htmlFor="al-ref">Company&apos;s allocation / release order no. *</label>
          <input id="al-ref" required maxLength={60} value={f.company_ref} onChange={(e) => setF({ ...f, company_ref: e.target.value })} className="input w-full" /></div>
        <div><label className="form-label" htmlFor="al-type">Lifted from *</label>
          <select id="al-type" value={f.source_type} onChange={(e) => setF({ ...f, source_type: e.target.value as SourceType })} className="input w-full">
            {Object.entries(SOURCE_LABEL).map(([v, t]) => <option key={v} value={v}>{t}</option>)}</select></div>
        <div><label className="form-label" htmlFor="al-source">Name of the place *</label>
          <input id="al-source" required maxLength={120} value={f.source_name} onChange={(e) => setF({ ...f, source_name: e.target.value })} placeholder={f.source_type === "RAIL_RACK" ? "Station or rack point" : "Company godown, town"} className="input w-full" /></div>
        <div><label className="form-label" htmlFor="al-date">Allotted on *</label>
          <input id="al-date" type="date" required max={istToday()} value={f.allocation_date} onChange={(e) => setF({ ...f, allocation_date: e.target.value })} className="input w-full" /></div>
        <div><label className="form-label" htmlFor="al-until">Last lifting date</label>
          <input id="al-until" type="date" min={f.allocation_date} value={f.valid_until} onChange={(e) => setF({ ...f, valid_until: e.target.value })} className="input w-full" /></div>
      </div>
      <div className="space-y-3">
        <p className="form-label mb-0">Products *</p>
        {lines.map((l, i) => {
          const p = lookups.products.find((x) => x.id === l.product_id);
          return (
            <div key={l.key} className="space-y-2 rounded-lg border border-surface-border p-3">
              <div className="flex items-start gap-2">
                <div className="min-w-0 flex-1"><LookupSelect aria-label={`Product ${i + 1}`} required value={l.product_id} options={productOptions(lookups.products)} placeholder="Choose product…"
                  onChange={(v) => { const x = lookups.products.find((y) => y.id === v); set(l.key, { product_id: v, rate: x?.purchasePrice ? String(x.purchasePrice) : "" }); }} /></div>
                {lines.length > 1 && <button type="button" aria-label={`Remove product ${i + 1}`} onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))} className="p-2 text-ink-muted hover:text-red-600"><Trash2 className="h-4 w-4" /></button>}
              </div>
              <div className="grid gap-2 sm:grid-cols-2">
                <label className="text-xs text-ink-muted">Allotted{p && ` (${p.uom})`} *<input type="number" required min="0.001" step="any" value={l.qty} onChange={(e) => set(l.key, { qty: e.target.value })} className="input mt-1 w-full" /></label>
                <label className="text-xs text-ink-muted">Expected rate without GST<input type="number" min={0} step="any" value={l.rate} onChange={(e) => set(l.key, { rate: e.target.value })} className="input mt-1 w-full" /></label>
              </div>
            </div>);
        })}
        <button type="button" onClick={() => setLines((ls) => [...ls, blank()])} className="inline-flex items-center gap-1 text-sm font-medium text-leaf-700 hover:underline"><Plus className="h-4 w-4" /> Add product</button>
      </div>
      <div><label className="form-label" htmlFor="al-note">Note</label><input id="al-note" maxLength={500} value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} className="input w-full" /></div>
    </Panel>
  );
}

// ── one lorry ───────────────────────────────────────────────────
export function LiftForm({ allocation: a, lookups, onClose, onSaved }: { allocation: CompanyAllocation; lookups: FormLookups; onClose: () => void; onSaved: () => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [f, setF] = useState({ lift_date: istToday(), location_id: "", dispatch_ref: "", vehicle_number: "", transporter_id: "", mfms_ref: "" });
  const [lines, setLines] = useState(() => a.lines.filter((l) => toLift(l) > 0).map((l) => ({ l, qty: "", rate: l.rate ? String(l.rate) : "", batch: "", mfg: "", exp: "" })));
  const set = (i: number, patch: Partial<(typeof lines)[number]>) => setLines((ls) => ls.map((x, j) => (j === i ? { ...x, ...patch } : x)));
  const used = lines.filter((x) => Number(x.qty) > 0);
  const value = used.reduce((s, x) => s + Number(x.qty) * (Number(x.rate) || 0), 0);

  const submit = () => {
    if (!used.length) { toast.error("Enter the quantity lifted of at least one product."); return; }
    start(async () => {
      const r = await recordCompanyLifting({ allocation_id: a.id, ...f,
        lines: used.map((x) => ({ line_id: x.l.id, qty: num(x.qty), rate: num(x.rate), batch_number: x.batch, manufacture_date: x.mfg, expiry_date: x.exp })) });
      if (!r.success) { toast.error(r.error, { duration: 10000 }); return; }
      const missed = r.orders.filter((o) => o.reserved < o.qty);
      toast.success(`Goods are in stock on receipt ${r.memoNo}.${r.orders.some((o) => o.reserved > 0) ? ` Reserved for ${r.orders.filter((o) => o.reserved > 0).map((o) => `${o.order_number} (${n(o.reserved)})`).join(", ")}.` : ""}`, { duration: 8000 });
      missed.forEach((o) => toast.warning(`${o.order_number}: ${n(o.qty - o.reserved)} of ${o.product} not reserved. The order is supplied from ${o.location}: transfer the goods there, then reserve them on the order.`, { duration: 15000 }));
      onSaved(); router.refresh();
    });
  };

  return (
    <Panel title={`Lifting on ${a.allocation_number}`} sub={`${a.supplier_name} · ${a.source_name}`} onClose={onClose} onSubmit={submit} footer={<>
      <span className="mr-auto text-sm text-ink-muted">Value without GST <b className="text-ink">{formatCurrency(value)}</b></span>
      <button type="button" onClick={onClose} className="btn btn-secondary">Cancel</button>
      <button type="submit" disabled={pending} className="btn btn-primary disabled:opacity-50">{pending ? "Saving…" : "Take into stock"}</button></>}>
      <p className="text-sm text-ink-muted">Enter what was really unloaded. The goods come into stock at once and the company&apos;s invoice is tracked as pending. Goods set aside for orders are reserved for them.</p>
      <div className="grid gap-4 sm:grid-cols-2">
        <div><label className="form-label" htmlFor="lf-date">Lifted on *</label><input id="lf-date" type="date" required min={a.allocation_date} max={istToday()} value={f.lift_date} onChange={(e) => setF({ ...f, lift_date: e.target.value })} className="input w-full" /></div>
        <div><label className="form-label" htmlFor="lf-loc">Unloaded at *</label><LookupSelect id="lf-loc" required value={f.location_id} onChange={(v) => setF({ ...f, location_id: v })}
          options={locationOptions(lookups.locations.filter((l) => !["DAMAGED", "EXPIRED", "QUARANTINE", "IN_TRANSIT"].includes(l.type)))} /></div>
        <div><label className="form-label" htmlFor="lf-ref">Company challan / DO / railway receipt no. *</label><input id="lf-ref" required maxLength={100} value={f.dispatch_ref} onChange={(e) => setF({ ...f, dispatch_ref: e.target.value })} className="input w-full" /></div>
        <div><label className="form-label" htmlFor="lf-lorry">Lorry number *</label><input id="lf-lorry" required maxLength={20} value={f.vehicle_number} onChange={(e) => setF({ ...f, vehicle_number: e.target.value })} className="input w-full uppercase" /></div>
        <div><label className="form-label" htmlFor="lf-tr">Transporter</label><LookupSelect id="lf-tr" value={f.transporter_id} onChange={(v) => setF({ ...f, transporter_id: v })} options={lookups.transporters.map((t) => ({ value: t.id, label: t.name, hint: t.code }))} placeholder="Not recorded" /></div>
        <div><label className="form-label" htmlFor="lf-mfms">Company&apos;s MFMS reference, if already there</label><input id="lf-mfms" maxLength={60} value={f.mfms_ref} onChange={(e) => setF({ ...f, mfms_ref: e.target.value })} className="input w-full" /></div>
      </div>
      {lines.map((x, i) => (
        <div key={x.l.id} className="space-y-2 rounded-lg border border-surface-border p-3">
          <p className="text-sm font-medium">{x.l.product} <span className="font-normal text-ink-muted">· {n(toLift(x.l))} {x.l.uom} to lift</span></p>
          <div className="grid gap-2 sm:grid-cols-2">
            <label className="text-xs text-ink-muted">Lifted ({x.l.uom})<input type="number" min={0} max={toLift(x.l)} step="any" value={x.qty} onChange={(e) => set(i, { qty: e.target.value })} className="input mt-1 w-full" /></label>
            <label className="text-xs text-ink-muted">Rate without GST *<input type="number" min={0} step="any" required={Number(x.qty) > 0} value={x.rate} onChange={(e) => set(i, { rate: e.target.value })} className="input mt-1 w-full" /></label>
          </div>
          <div className="grid gap-2 sm:grid-cols-3">
            <label className="text-xs text-ink-muted">Batch number<input maxLength={60} value={x.batch} onChange={(e) => set(i, { batch: e.target.value })} placeholder="Automatic if blank" className="input mt-1 w-full" /></label>
            <label className="text-xs text-ink-muted">Made on<input type="date" value={x.mfg} onChange={(e) => set(i, { mfg: e.target.value })} className="input mt-1 w-full" /></label>
            <label className="text-xs text-ink-muted">Expires on<input type="date" value={x.exp} onChange={(e) => set(i, { exp: e.target.value })} className="input mt-1 w-full" /></label>
          </div>
        </div>
      ))}
    </Panel>
  );
}

// ── goods for orders ────────────────────────────────────────────
type Row = { so_line_id: string; order_number: string; customer: string | null; lifted: number; now: number; max: number };
export function SetAsideForm({ allocation: a, orders, onClose }: { allocation: CompanyAllocation; orders: ShortOrder[]; onClose: () => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [qty, setQty] = useState<Record<string, string>>({});
  const groups = a.lines.filter((l) => toLift(l) > 0).map((l) => {
    const short = new Map(orders.filter((o) => o.product_id === l.product_id && o.uom === l.uom).map((o) => [o.so_line_id, o]));
    const rows: Row[] = l.orders.map((o) => ({ so_line_id: o.so_line_id, order_number: o.order_number, customer: o.customer, lifted: o.lifted_qty, now: o.qty, max: o.qty + (short.get(o.so_line_id)?.short_qty ?? 0) }));
    for (const o of Array.from(short.values())) if (!rows.some((r) => r.so_line_id === o.so_line_id)) rows.push({ so_line_id: o.so_line_id, order_number: o.order_number, customer: o.customer, lifted: 0, now: 0, max: o.short_qty });
    return { l, rows };
  });
  const val = (lineId: string, r: Row) => qty[`${lineId}|${r.so_line_id}`] ?? (r.now ? String(r.now) : "");

  const submit = () => start(async () => {
    const changes = groups.flatMap(({ l, rows }) => rows.map((r) => ({ l, r, to: Number(val(l.id, r)) || 0 }))).filter((c) => c.to !== c.r.now)
      .sort((x, y) => (x.to - x.r.now) - (y.to - y.r.now));       // what is given back first, so that it can go to another order
    for (const c of changes) {
      const res = await setAllocationOrder(c.l.id, c.r.so_line_id, c.to);
      if (!res.success) { toast.error(`${c.r.order_number}: ${res.error}`, { duration: 10000 }); router.refresh(); return; }
    }
    if (changes.length) toast.success("Goods set aside for the orders");
    onClose(); router.refresh();
  });

  return (
    <Panel title={`Set aside from ${a.allocation_number}`} sub="Orders get these goods as soon as they are lifted, the oldest order first" onClose={onClose} onSubmit={submit} footer={<>
      <button type="button" onClick={onClose} className="btn btn-secondary">Cancel</button>
      <button type="submit" disabled={pending} className="btn btn-primary disabled:opacity-50">{pending ? "Saving…" : "Save"}</button></>}>
      {groups.map(({ l, rows }) => {
        const left = freeQty(l) - rows.reduce((s, r) => s + (Number(val(l.id, r)) || 0) - r.now, 0);
        return (
          <div key={l.id} className="space-y-2 rounded-lg border border-surface-border p-3">
            <p className="text-sm font-medium">{l.product} <span className={left < 0 ? "font-normal text-red-700" : "font-normal text-ink-muted"}>· {n(left)} {l.uom} not set aside</span></p>
            {rows.length === 0 && <p className="text-sm text-ink-muted">No confirmed order is short of this product.</p>}
            {rows.map((r) => (
              <label key={r.so_line_id} className="flex items-center justify-between gap-3 text-sm">
                <span className="min-w-0"><span className="font-mono text-xs font-semibold">{r.order_number}</span> {r.customer}<span className="block text-xs text-ink-muted">needs up to {n(r.max)} {l.uom}{r.lifted > 0 && `, ${n(r.lifted)} already lifted`}</span></span>
                <input type="number" min={r.lifted} max={r.max} step="any" value={val(l.id, r)} onChange={(e) => setQty((q) => ({ ...q, [`${l.id}|${r.so_line_id}`]: e.target.value }))} aria-label={`Quantity for ${r.order_number}`} className="input w-28 shrink-0 text-right" />
              </label>
            ))}
          </div>);
      })}
    </Panel>
  );
}
