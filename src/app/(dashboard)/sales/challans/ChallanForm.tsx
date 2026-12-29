"use client";

import { useEffect, useRef, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Plus, Trash2, X } from "lucide-react";
import { toast } from "sonner";
import type { FormLookups } from "@/actions/lookups";
import type { OrderToInvoice } from "@/actions/sales-invoices";
import { approveSaleChallan, postSaleChallan, returnChallanGoods, saveSaleChallan, type SaleChallanInput } from "@/actions/sale-challans";
import { useDraftsOnly } from "@/components/layout/StaffRole";
import { getStockBalance } from "@/actions/stock-ledger";
import { EditBanner, correctedToast, type EntryEdit } from "@/components/entries/useEntryEdit";
import LookupSelect, { keepOptions, locationOptions, partyOptions, productOptions } from "@/components/forms/LookupSelect";
import CreditNotice from "@/components/sales/CreditNotice";
import { istToday } from "@/lib/daily-work";
import { challanIssue, paperNo, type OpenChallan } from "@/lib/sale-challans";
import { formatCurrency, formatDate } from "@/lib/utils";

const n = (v: number) => v.toLocaleString("en-IN", { maximumFractionDigits: 3 });
const NOT_SALEABLE = ["DAMAGED", "EXPIRED", "QUARANTINE", "IN_TRANSIT"], CF = ["CF_DEPOT", "THIRD_PARTY", "COMPANY_DEPOT"];
const isCf = (l: FormLookups["locations"][number]) => CF.includes(l.type) || l.ownership === "CF_AGENT";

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

/** Admin: reason (and the reference of the written approval) to let blocked goods go, then posts. Returns an error or null. */
export async function approveAndPost(id: string, message: string): Promise<string | null> {
  const block = challanIssue(message) === "BLOCK";
  const reason = window.prompt(`${message}\n\nTo approve it, enter the reason (at least 10 characters):`)?.trim();
  if (!reason || reason.length < 10) return "Not approved: a reason of at least 10 characters is needed. The challan is kept as a draft.";
  let ref: string | undefined;
  if (block) {
    ref = window.prompt("Reference of the written approval (letter / order number) from the competent authority:")?.trim();
    if (!ref) return "Not approved: the reference of the written approval is needed. The challan is kept as a draft.";
  }
  const a = await approveSaleChallan(id, reason, ref);
  if (!a.success) return a.error;
  const p = await postSaleChallan(id);
  return p.success ? null : p.error;
}

type StockRow = { product_id: string; batch_id: string | null; balance_qty: number; batch_register: { batch_number: string; expiry_date: string | null } | null };
type Row = { key: number; id?: string; so_line_id: string; product_id: string; batch_id: string; qty: string; uom: string; rate: string; remarks: string };
let nextKey = 1;
const blank = (): Row => ({ key: nextKey++, so_line_id: "", product_id: "", batch_id: "", qty: "", uom: "", rate: "", remarks: "" });
const s = (v: unknown) => (v === null || v === undefined ? "" : String(v));

export function ChallanForm({ lookups, orders, waiting, edit, admin, initialOrder, onClose }: {
  lookups: FormLookups; orders: OrderToInvoice[]; /** party id -> value delivered and not invoiced */ waiting: Map<string, number>; edit: EntryEdit; admin: boolean; initialOrder?: OrderToInvoice; onClose: () => void;
}) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const [pending, start] = useTransition();
  const old = edit.entry?.header;
  const [f, setF] = useState(() => ({ challan_date: s(old?.challan_date) || istToday(), book_no: s(old?.book_no), manual_no: s(old?.manual_no), party_id: s(old?.party_id), from_location: s(old?.from_location),
    so_id: s(old?.so_id), delivery_address: s(old?.delivery_address), vehicle_number: s(old?.vehicle_number), driver_name: s(old?.driver_name), eway_bill_number: s(old?.eway_bill_number),
    received_by: s(old?.received_by), narration: s(old?.narration) }));
  const [rows, setRows] = useState<Row[]>(() => edit.entry ? edit.entry.lines.map((l) => ({ key: nextKey++, id: l.id, so_line_id: s(l.so_line_id), product_id: l.product_id, batch_id: s(l.batch_id),
    qty: String(Number(l.qty)), uom: l.unit_of_measure, rate: Number(l.unit_rate) ? String(Number(l.unit_rate)) : "", remarks: s(l.remarks) })) : [blank()]);
  const set = (key: number, patch: Partial<Row>) => setRows((rs) => rs.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  const locked = !!edit.entry?.blocker;      // only references and remarks can still change

  // stock at the location the goods leave from
  const [stock, setStock] = useState<StockRow[]>([]);
  const [loading, setLoading] = useState(false);
  useEffect(() => {
    let live = true;
    setStock([]);
    if (!f.from_location) return;
    setLoading(true);
    getStockBalance(undefined, f.from_location).then((r) => { if (live) { setStock(r as unknown as StockRow[]); setLoading(false); } });
    return () => { live = false; };
  }, [f.from_location]);
  const held = (batch: string) => (edit.posted && old?.from_location === f.from_location ? edit.entry!.lines.filter((l) => l.batch_id === batch).reduce((t, l) => t + Number(l.qty), 0) : 0);
  const batches = (product: string) => stock.filter((x) => x.product_id === product && x.batch_id)
    .sort((a, b) => (a.batch_register?.expiry_date ?? "9999").localeCompare(b.batch_register?.expiry_date ?? "9999"));

  function pickOrder(o: OrderToInvoice | undefined) {
    if (!o) { setF((x) => ({ ...x, so_id: "" })); setRows((rs) => rs.map((r) => ({ ...r, so_line_id: "" }))); return; }
    setF((x) => ({ ...x, so_id: o.id, party_id: o.customer_id ?? x.party_id, from_location: o.lines.find((l) => l.location_id)?.location_id ?? o.from_location ?? x.from_location }));
    setRows(o.lines.map((l) => ({ ...blank(), so_line_id: l.id, product_id: l.product_id, qty: String(l.pending_qty), uom: l.unit_of_measure,
      rate: String(Math.round(l.unit_price * (1 - l.discount_percent / 100) * 10000) / 10000) })));
  }
  const loaded = useRef(false);
  useEffect(() => { if (initialOrder && !loaded.current) { loaded.current = true; pickOrder(initialOrder); } });

  const party = lookups.parties.find((p) => p.id === f.party_id);
  const value = rows.reduce((t, r) => { const p = lookups.products.find((x) => x.id === r.product_id); return t + (Number(r.qty) || 0) * (Number(r.rate) || p?.price || 0) * (1 + (p?.gstRate ?? 0) / 100); }, 0);
  const wait = waiting.get(f.party_id) ?? 0;
  const mine = orders.filter((o) => !f.party_id || o.customer_id === f.party_id);

  function save(post: boolean) {
    const input: SaleChallanInput = { ...f, lines: rows.map((r) => ({ id: r.id, so_line_id: r.so_line_id, product_id: r.product_id, batch_id: r.batch_id, qty: r.qty.trim() ? Number(r.qty) : NaN,
      unit_of_measure: r.uom || "NOS", unit_rate: r.rate.trim() ? Number(r.rate) : 0, remarks: r.remarks })) };
    const details = edit.details();
    if (details === null) return;
    const noBatch = rows.find((r) => r.product_id && !r.batch_id && batches(r.product_id).length);
    if (post && noBatch) { toast.error(`Choose the batch of ${lookups.products.find((p) => p.id === noBatch.product_id)?.name ?? "every item"}.`); return; }
    start(async () => {
      let r = await saveSaleChallan(input, post, details ?? undefined);
      if (!r.success && !edit.entry && post && challanIssue(r.error)) {
        const why = r.error;
        if (!admin && !window.confirm(`${why}\n\nSave it as a draft now?`)) return;
        r = await saveSaleChallan(input, false);
        if (r.success) {
          const err = admin ? await approveAndPost(r.id, why) : null;
          if (admin && !err) toast.success(`Challan ${f.manual_no} saved as ${r.number}. The goods are out of stock.`);
          else if (err) toast.error(err, { duration: 12000 });
          else toast.warning(`Saved as draft ${r.number}. An admin must approve it before the goods leave.`, { duration: 12000 });
          onClose(); router.refresh(); return;
        }
      }
      if (!r.success) { toast.error(r.error, { duration: 12000 }); return; }
      if (edit.entry) correctedToast(r.number);
      else toast.success(post ? `Challan ${f.manual_no} saved as ${r.number}. The goods are out of stock and wait for their invoice.` : `Draft ${r.number} saved. Nothing left the stock yet.`);
      onClose(); router.refresh();
    });
  }

  const field = (key: keyof typeof f, label: string, max: number, extra?: { placeholder?: string; upper?: boolean }) => (
    <div><label className="form-label" htmlFor={`ch-${key}`}>{label}</label>
      <input id={`ch-${key}`} maxLength={max} value={f[key]} placeholder={extra?.placeholder} onChange={(e) => setF({ ...f, [key]: e.target.value })} className={`input w-full${extra?.upper ? " uppercase placeholder:normal-case" : ""}`} /></div>);

  return (
    <Panel title={edit.entry ? `Correct ${edit.entry.number}` : "New challan"} sub="Copy it from the paper challan. The invoice follows later." onClose={onClose} onSubmit={() => save(!draftsOnly || !!edit.entry)} footer={<>
      <span className="mr-auto text-sm text-ink-muted">About <b className="text-ink">{formatCurrency(value)}</b> with GST</span>
      <button type="button" onClick={onClose} className="btn btn-secondary">Close</button>
      {!edit.entry && !draftsOnly && <button type="button" disabled={pending} onClick={() => save(false)} className="btn btn-secondary disabled:opacity-50">Save draft</button>}
      <button type="submit" disabled={pending} className="btn btn-primary disabled:opacity-50">{pending ? "Saving…" : edit.entry ? "Save correction" : draftsOnly ? "Save draft" : "Save, goods have left"}</button></>}>
      <EditBanner edit={edit} effect="the stock follows the corrected quantities" />
      <div className="grid gap-4 sm:grid-cols-3">
        <div><label className="form-label" htmlFor="ch-manual_no">Number on the paper *</label>
          <input id="ch-manual_no" required maxLength={30} value={f.manual_no} onChange={(e) => setF({ ...f, manual_no: e.target.value })} className="input w-full font-mono uppercase" /></div>
        {field("book_no", "Book no.", 20, { placeholder: "if the books have one", upper: true })}
        <div><label className="form-label" htmlFor="ch-date">Delivered on *</label>
          <input id="ch-date" type="date" required max={istToday()} disabled={locked} value={f.challan_date} onChange={(e) => setF({ ...f, challan_date: e.target.value })} className="input w-full" /></div>
      </div>
      <fieldset disabled={locked} className="space-y-5 disabled:opacity-60">
        <div className="grid gap-4 sm:grid-cols-2">
          <div><label className="form-label" htmlFor="ch-party">Party *</label>
            <LookupSelect id="ch-party" required value={f.party_id} onChange={(v) => { setF({ ...f, party_id: v, so_id: "" }); setRows((rs) => rs.map((r) => ({ ...r, so_line_id: "" }))); }}
              options={keepOptions(partyOptions(lookups.parties.filter((p) => p.isCustomer && p.approval !== "REJECTED")), [party && { value: party.id, label: party.name }])} /></div>
          <div><label className="form-label" htmlFor="ch-loc">Goods left from *</label>
            <LookupSelect id="ch-loc" required value={f.from_location} onChange={(v) => { setF({ ...f, from_location: v }); setRows((rs) => rs.map((r) => ({ ...r, batch_id: "" }))); }}
              options={locationOptions(lookups.locations.filter((l) => !NOT_SALEABLE.includes(l.type) && !isCf(l)))} /></div>
        </div>
        {(mine.length > 0 || f.so_id) && <div><label className="form-label" htmlFor="ch-order">For a sales order</label>
          <select id="ch-order" value={f.so_id} onChange={(e) => pickOrder(orders.find((o) => o.id === e.target.value))} className="input w-full">
            <option value="">No order</option>
            {f.so_id && !mine.some((o) => o.id === f.so_id) && <option value={f.so_id}>The order of this challan</option>}
            {mine.map((o) => <option key={o.id} value={o.id}>{o.order_number} · {o.customer_name ?? ""} · {o.lines.length} item{o.lines.length === 1 ? "" : "s"} to deliver</option>)}
          </select>
          <p className="mt-1 text-xs text-ink-muted">Choosing one fills in its items. What is delivered here counts as supplied on the order.</p></div>}
        {f.party_id && <CreditNotice partyId={f.party_id} amount={edit.posted ? 0 : value} waiting={wait} what="delivery" />}

        <div className="space-y-3">
          <p className="form-label mb-0">Goods *</p>
          {rows.map((r, i) => {
            const p = lookups.products.find((x) => x.id === r.product_id), list = batches(r.product_id), b = list.find((x) => x.batch_id === r.batch_id), mineQty = held(r.batch_id);
            return (
              <div key={r.key} className="space-y-2 rounded-lg border border-surface-border p-3">
                <div className="flex items-start gap-2">
                  <div className="min-w-0 flex-1"><LookupSelect aria-label={`Product ${i + 1}`} required value={r.product_id} disabled={!!r.so_line_id} placeholder="Choose product…"
                    options={keepOptions(productOptions(lookups.products), [!!r.product_id && !p && { value: r.product_id, label: "Archived product" }])}
                    onChange={(v) => { const x = lookups.products.find((y) => y.id === v), only = batches(v); set(r.key, { product_id: v, uom: x?.uom ?? "", rate: x?.price ? String(x.price) : "", batch_id: only.length === 1 ? only[0].batch_id! : "" }); }} /></div>
                  {rows.length > 1 && <button type="button" aria-label={`Remove item ${i + 1}`} onClick={() => setRows((rs) => rs.filter((x) => x.key !== r.key))} className="p-2 text-ink-muted hover:text-red-600"><Trash2 className="h-4 w-4" /></button>}
                </div>
                <div className="grid gap-2 sm:grid-cols-3">
                  <label className="text-xs text-ink-muted">Batch
                    <select value={r.batch_id} aria-label={`Batch ${i + 1}`} onChange={(e) => set(r.key, { batch_id: e.target.value })} disabled={!r.product_id || !f.from_location} className="input mt-1 w-full">
                      <option value="">{!f.from_location ? "Choose where the goods left from" : loading ? "Loading…" : !r.product_id ? "Choose the product" : list.length ? "Choose…" : "No stock at this place"}</option>
                      {list.map((x) => <option key={x.batch_id} value={x.batch_id!}>{x.batch_register?.batch_number} · {n(Number(x.balance_qty))} there{x.batch_register?.expiry_date ? ` · exp ${formatDate(x.batch_register.expiry_date)}` : ""}</option>)}
                      {r.batch_id && !b && <option value={r.batch_id}>This challan&apos;s batch</option>}
                    </select></label>
                  <label className="text-xs text-ink-muted">Quantity{r.uom && ` (${r.uom})`} *
                    <input type="number" required min="0.001" step="any" value={r.qty} onChange={(e) => set(r.key, { qty: e.target.value })} className="input mt-1 w-full" /></label>
                  <label className="text-xs text-ink-muted">Rate without GST
                    <input type="number" min={0} step="any" value={r.rate} placeholder="settled on the invoice" onChange={(e) => set(r.key, { rate: e.target.value })} className="input mt-1 w-full" /></label>
                </div>
                {b && Number(r.qty) > Number(b.balance_qty) + mineQty && <p className="text-xs text-red-700">Only {n(Number(b.balance_qty) + mineQty)} of this batch {mineQty ? "can go on this challan" : "is there"}.</p>}
                {mineQty > 0 && <p className="text-xs text-ink-muted">This challan already holds {n(mineQty)} of the batch.</p>}
              </div>);
          })}
          <button type="button" onClick={() => setRows((rs) => [...rs, blank()])} className="inline-flex items-center gap-1 text-sm font-medium text-leaf-700 hover:underline"><Plus className="h-4 w-4" /> Add item</button>
        </div>
      </fieldset>
      <div className="grid gap-4 sm:grid-cols-2">
        {field("vehicle_number", "Lorry number", 20, { upper: true })}
        {field("driver_name", "Driver", 100)}
        {field("received_by", "Received by", 100, { placeholder: "who signed the challan" })}
        {field("eway_bill_number", "E-way bill no.", 20)}
      </div>
      {field("delivery_address", "Delivered to", 500, { placeholder: "if not the party's own address" })}
      {field("narration", "Remarks", 1000)}
    </Panel>
  );
}

// ── goods that came back before the invoice ─────────────────────
export function ReturnForm({ challan: c, lookups, onClose }: { challan: OpenChallan; lookups: FormLookups; onClose: () => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [f, setF] = useState({ return_date: istToday(), location_id: c.from_location, reason: "" });
  const [qty, setQty] = useState<Record<string, string>>({});
  const submit = () => start(async () => {
    const r = await returnChallanGoods({ challan_id: c.id, ...f, lines: c.lines.filter((l) => qty[l.id]?.trim() && Number(qty[l.id]) !== 0).map((l) => ({ line_id: l.id, qty: Number(qty[l.id]) })) });
    if (!r.success) { toast.error(r.error, { duration: 10000 }); return; }
    toast.success("The goods are back in stock and will not be invoiced."); onClose(); router.refresh();
  });
  return (
    <Panel title={`Goods came back: challan ${paperNo(c)}`} sub={`${c.party_name} · delivered ${formatDate(c.challan_date)}`} onClose={onClose} onSubmit={submit} footer={<>
      <button type="button" onClick={onClose} className="btn btn-secondary">Close</button>
      <button type="submit" disabled={pending} className="btn btn-primary disabled:opacity-50">{pending ? "Saving…" : "Take back into stock"}</button></>}>
      <p className="text-sm text-ink-muted">For goods the party did not keep, before they are invoiced. What is already invoiced goes through Sales Returns.</p>
      <div className="grid gap-4 sm:grid-cols-2">
        <div><label className="form-label" htmlFor="cr-date">Came back on *</label><input id="cr-date" type="date" required min={c.challan_date} max={istToday()} value={f.return_date} onChange={(e) => setF({ ...f, return_date: e.target.value })} className="input w-full" /></div>
        <div><label className="form-label" htmlFor="cr-loc">Put at *</label><LookupSelect id="cr-loc" required value={f.location_id} onChange={(v) => setF({ ...f, location_id: v })}
          options={locationOptions(lookups.locations.filter((l) => l.type !== "IN_TRANSIT" && !isCf(l)))} />
          <p className="mt-1 text-xs text-ink-muted">Torn or spoilt goods: choose a damaged-goods location.</p></div>
      </div>
      {c.lines.map((l) => (
        <label key={l.id} className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-surface-border p-3 text-sm">
          <span><b className="font-medium">{l.product_name}</b>{l.batch_number && <span className="text-ink-muted"> · {l.batch_number}</span>}<span className="block text-xs text-ink-muted">{n(l.pending_qty)} {l.unit_of_measure} not invoiced</span></span>
          <input type="number" min={0} max={l.pending_qty} step="any" placeholder="0" aria-label={`${l.product_name} came back`} value={qty[l.id] ?? ""} onChange={(e) => setQty({ ...qty, [l.id]: e.target.value })} className="input w-32" />
        </label>))}
      <div><label className="form-label" htmlFor="cr-why">Why *</label><input id="cr-why" required minLength={5} maxLength={300} value={f.reason} onChange={(e) => setF({ ...f, reason: e.target.value })} placeholder="e.g. party needed fewer bags" className="input w-full" /></div>
    </Panel>
  );
}
