"use client";

import { useMemo, useState, useTransition } from "react";
import { Plus, X, Undo2 } from "lucide-react";
import { toast } from "sonner";
import {
  createPurchaseReturn, postPurchaseReturn, cancelPurchaseReturn, getPurchaseReturnableLines,
  type DebitNoteRow, type DebitNoteInvoice, type ReturnableLine,
} from "@/actions/purchase-returns";
import { DEBIT_NOTE_TYPES, DEBIT_NOTE_TYPE_LABEL, type DebitNoteType } from "@/lib/debit-notes";
import { computeLine, sumLines } from "@/lib/gst";
import LookupSelect from "@/components/forms/LookupSelect";
import { formatCurrency, formatDate } from "@/lib/utils";

const STATUS_CLASS: Record<string, string> = { DRAFT: "badge-warning", POSTED: "badge-success", CANCELLED: "badge-danger" };
const today = () => new Date().toISOString().slice(0, 10);

type LineInput = { qty: string; rate: string; on: boolean };

export default function DebitNotesClient({ notes: initial, invoices, locations }: {
  notes: DebitNoteRow[];
  invoices: DebitNoteInvoice[];
  locations: { id: string; name: string; code: string | null }[];
}) {
  const [notes, setNotes] = useState(initial);
  const [open, setOpen] = useState(false);
  const [pending, start] = useTransition();
  const [status, setStatus] = useState("ALL");

  // form
  const [invoiceId, setInvoiceId] = useState("");
  const [goods, setGoods] = useState(true);
  const [location, setLocation] = useState("");
  const [type, setType] = useState<DebitNoteType>("QUALITY");
  const [reason, setReason] = useState("");
  const [date, setDate] = useState(today());
  const [ref, setRef] = useState("");
  const [lines, setLines] = useState<ReturnableLine[]>([]);
  const [inputs, setInputs] = useState<Record<string, LineInput>>({});

  const invoice = invoices.find((i) => i.id === invoiceId) ?? null;

  function reset() {
    setInvoiceId(""); setGoods(true); setLocation(""); setType("QUALITY"); setReason(""); setDate(today()); setRef("");
    setLines([]); setInputs({});
  }

  function pickInvoice(id: string) {
    setInvoiceId(id); setLines([]); setInputs({});
    const inv = invoices.find((i) => i.id === id);
    setLocation(inv?.received_at_location ?? "");
    if (!id) return;
    start(async () => {
      try {
        const rows = await getPurchaseReturnableLines(id);
        setLines(rows);
        setInputs(Object.fromEntries(rows.map((r) => [r.invoice_line_id, { qty: "", rate: String(r.unit_price), on: false }])));
      } catch (e) { toast.error(e instanceof Error ? e.message : "Could not load the invoice lines"); }
    });
  }

  function setGoodsReturned(v: boolean) {
    setGoods(v);
    if (!v && type !== "RATE_DIFFERENCE" && type !== "OTHER") setType("RATE_DIFFERENCE");
    if (v && type === "RATE_DIFFERENCE") setType("QUALITY");
    // a value claim defaults to the full quantity and a blank rate; a return to a blank quantity at the invoice rate
    setInputs((cur) => Object.fromEntries(lines.map((l) => [l.invoice_line_id, {
      on: cur[l.invoice_line_id]?.on ?? false,
      qty: v ? "" : String(l.bought_qty),
      rate: v ? String(l.unit_price) : "",
    }])));
  }

  const chosen = lines.filter((l) => inputs[l.invoice_line_id]?.on);
  const calc = useMemo(() => {
    const cs = chosen.map((l) => computeLine({
      qty: Number(inputs[l.invoice_line_id]?.qty) || 0, unitPrice: Number(inputs[l.invoice_line_id]?.rate) || 0,
      gstRate: l.gst_rate, isInterstate: !!invoice?.is_interstate,
    }));
    return sumLines(cs);
  }, [chosen, inputs, invoice]);
  const total = calc.taxable + calc.cgst + calc.sgst + calc.igst;

  function save() {
    if (!invoice) { toast.error("Choose the purchase invoice"); return; }
    if (chosen.length === 0) { toast.error("Tick at least one line"); return; }
    for (const l of chosen) {
      const i = inputs[l.invoice_line_id];
      if (!(Number(i.qty) > 0) || !(Number(i.rate) > 0)) { toast.error(`"${l.product_name}": enter quantity and rate`); return; }
      if (goods && Number(i.qty) > l.bought_qty - l.returned_qty) {
        toast.error(`"${l.product_name}": only ${l.bought_qty - l.returned_qty} can still be returned`); return;
      }
    }
    start(async () => {
      const res = await createPurchaseReturn({
        original_invoice_id: invoice.id, return_date: date, goods_returned: goods,
        return_from_location: goods ? location : "", return_type: type, return_reason: reason, debit_note_number: ref,
        lines: chosen.map((l) => ({ invoice_line_id: l.invoice_line_id, qty: Number(inputs[l.invoice_line_id].qty), unit_price: Number(inputs[l.invoice_line_id].rate) })),
      });
      if (!res.success) { toast.error(res.error ?? "Could not save"); return; }
      toast.success(`Debit note ${res.number} saved as draft. Post it to book it.`);
      setNotes((n) => [{
        id: res.id!, return_number: res.number!, return_date: date, status: "DRAFT", return_type: type, return_reason: reason,
        goods_returned: goods, debit_note_number: ref || null, supplier_id: invoice.supplier_id, supplier_name: invoice.supplier_name,
        original_invoice_id: invoice.id, invoice_number: invoice.invoice_number, supplier_invoice_no: invoice.supplier_invoice_no,
        location_name: goods ? (locations.find((x) => x.id === location)?.name ?? null) : null,
        taxable_amount: calc.taxable, cgst_amount: calc.cgst, sgst_amount: calc.sgst, igst_amount: calc.igst, total_amount: total, posted_at: null,
      }, ...n]);
      setOpen(false); reset();
    });
  }

  function post(id: string, num: string) {
    if (!confirm(`Post debit note ${num}? It cannot be changed afterwards.`)) return;
    start(async () => {
      const res = await postPurchaseReturn(id);
      if (!res.success) { toast.error(res.error ?? "Could not post"); return; }
      toast.success(`Debit note ${num} posted`);
      setNotes((n) => n.map((x) => x.id === id ? { ...x, status: "POSTED", posted_at: new Date().toISOString() } : x));
    });
  }

  function cancel(id: string, num: string) {
    if (!confirm(`Cancel draft debit note ${num}?`)) return;
    start(async () => {
      const res = await cancelPurchaseReturn(id);
      if (!res.success) { toast.error(res.error ?? "Could not cancel"); return; }
      toast.success(`Debit note ${num} cancelled`);
      setNotes((n) => n.map((x) => x.id === id ? { ...x, status: "CANCELLED" } : x));
    });
  }

  const shown = notes.filter((n) => status === "ALL" || n.status === status);
  const invoiceOptions = invoices.map((i) => ({
    value: i.id,
    label: `${i.invoice_number}${i.supplier_invoice_no ? ` (${i.supplier_invoice_no})` : ""} · ${i.supplier_name ?? ""}`,
    hint: `${formatDate(i.invoice_date)} · ${formatCurrency(i.net_payable)}${i.is_interstate ? " · IGST" : ""}${i.is_reverse_charge ? " · RCM" : ""}`,
  }));

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between gap-3">
        <div className="flex gap-1">
          {["ALL", "DRAFT", "POSTED", "CANCELLED"].map((s) => (
            <button key={s} onClick={() => setStatus(s)}
              className={`px-3 py-1.5 text-xs rounded-lg border ${status === s ? "bg-leaf-700 text-white border-leaf-700" : "border-surface-border text-ink-muted"}`}>
              {s === "ALL" ? "All" : s[0] + s.slice(1).toLowerCase()}
            </button>
          ))}
        </div>
        <button className="btn-primary flex items-center gap-1.5 text-sm" onClick={() => setOpen(true)}>
          <Plus className="w-4 h-4" /> New debit note
        </button>
      </div>

      <div className="card overflow-x-auto">
        {shown.length === 0 ? (
          <div className="p-12 text-center text-sm text-ink-muted">
            <Undo2 className="w-8 h-8 mx-auto mb-2 opacity-30" />
            No debit notes yet.
          </div>
        ) : (
          <table className="data-table w-full text-sm">
            <thead>
              <tr>
                <th>Debit note</th><th>Date</th><th>Supplier</th><th>Against invoice</th><th>Kind</th>
                <th className="text-right">Taxable</th><th className="text-right">GST</th><th className="text-right">Total</th>
                <th>Status</th><th></th>
              </tr>
            </thead>
            <tbody>
              {shown.map((n) => (
                <tr key={n.id}>
                  <td className="font-mono text-leaf-700">{n.return_number}
                    {n.debit_note_number && <span className="block text-[11px] font-sans text-ink-muted">Supplier ref {n.debit_note_number}</span>}
                  </td>
                  <td>{formatDate(n.return_date)}</td>
                  <td>{n.supplier_name ?? "—"}</td>
                  <td className="font-mono text-xs">{n.invoice_number ?? "—"}{n.supplier_invoice_no ? ` (${n.supplier_invoice_no})` : ""}</td>
                  <td className="text-xs">
                    {n.goods_returned ? `Goods returned${n.location_name ? ` from ${n.location_name}` : ""}` : "Value only"}
                    <span className="block text-ink-muted">{DEBIT_NOTE_TYPE_LABEL[n.return_type as DebitNoteType] ?? n.return_type} · {n.return_reason}</span>
                  </td>
                  <td className="text-right">{formatCurrency(n.taxable_amount)}</td>
                  <td className="text-right text-ink-muted">{formatCurrency(n.cgst_amount + n.sgst_amount + n.igst_amount)}</td>
                  <td className="text-right font-semibold">{formatCurrency(n.total_amount)}</td>
                  <td><span className={STATUS_CLASS[n.status] ?? "badge"}>{n.status}</span></td>
                  <td className="whitespace-nowrap text-right">
                    {n.status === "DRAFT" && (
                      <>
                        <button className="btn-primary text-xs px-2 py-1" disabled={pending} onClick={() => post(n.id, n.return_number)}>Post</button>
                        <button className="btn-secondary text-xs px-2 py-1 ml-1" disabled={pending} onClick={() => cancel(n.id, n.return_number)}>Cancel</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {open && (
        <>
          <div className="fixed inset-0 bg-black/40 z-40" onClick={() => setOpen(false)} />
          <div className="fixed inset-y-0 right-0 z-50 w-full max-w-3xl bg-white shadow-xl flex flex-col">
            <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border">
              <div>
                <h2 className="text-base font-semibold text-ink">New debit note</h2>
                <p className="text-xs text-ink-muted">Against one posted purchase invoice. Saved as a draft; posting books it.</p>
              </div>
              <button onClick={() => setOpen(false)} className="text-ink-muted hover:text-ink" aria-label="Close"><X className="w-5 h-5" /></button>
            </div>

            <div className="flex-1 overflow-y-auto px-6 py-4 space-y-4">
              <div>
                <label className="form-label">Purchase invoice *</label>
                <LookupSelect options={invoiceOptions} value={invoiceId} onChange={pickInvoice} placeholder="Choose the posted purchase invoice…"
                  emptyText="No posted purchase invoices yet" />
              </div>

              <div className="flex gap-4 p-3 bg-surface-subtle rounded-lg text-sm">
                <label className="flex items-center gap-2 cursor-pointer">
                  <input type="radio" checked={goods} onChange={() => setGoodsReturned(true)} /> Goods go back to the supplier
                </label>
                <label className="flex items-center gap-2 cursor-pointer">
                  <input type="radio" checked={!goods} onChange={() => setGoodsReturned(false)} /> Value only (rate difference, claim)
                </label>
              </div>

              <div className="grid grid-cols-2 gap-4">
                <div>
                  <label className="form-label">Date *</label>
                  <input type="date" className="form-input w-full" value={date} min={invoice?.invoice_date} onChange={(e) => setDate(e.target.value)} />
                </div>
                <div>
                  <label className="form-label">Kind *</label>
                  <select className="form-input w-full" value={type} onChange={(e) => setType(e.target.value as DebitNoteType)}>
                    {DEBIT_NOTE_TYPES.filter((t) => goods ? t !== "RATE_DIFFERENCE" : true).map((t) => (
                      <option key={t} value={t}>{DEBIT_NOTE_TYPE_LABEL[t]}</option>
                    ))}
                  </select>
                </div>
                {goods && (
                  <div>
                    <label className="form-label">Goods go back from *</label>
                    <LookupSelect options={locations.map((l) => ({ value: l.id, label: l.name, hint: l.code }))} value={location}
                      onChange={setLocation} placeholder="Choose the godown…" />
                  </div>
                )}
                <div>
                  <label className="form-label">Supplier&apos;s reference (credit note / acknowledgement)</label>
                  <input className="form-input w-full" value={ref} maxLength={100} onChange={(e) => setRef(e.target.value)} />
                </div>
                <div className="col-span-2">
                  <label className="form-label">Reason *</label>
                  <input className="form-input w-full" value={reason} maxLength={300} placeholder="e.g. 12 bags torn on arrival"
                    onChange={(e) => setReason(e.target.value)} />
                </div>
              </div>

              {invoice && (
                <div>
                  <p className="form-label">Lines {pending && lines.length === 0 ? "(loading…)" : ""}</p>
                  <table className="data-table w-full text-sm">
                    <thead>
                      <tr>
                        <th></th><th>Product</th><th>Batch</th>
                        <th className="text-right">{goods ? "Can return" : "Bought"}</th>
                        <th className="text-right">{goods ? "Qty back" : "Qty"}</th>
                        <th className="text-right">{goods ? "Rate" : "Rate difference"}</th>
                        <th className="text-right">GST %</th>
                      </tr>
                    </thead>
                    <tbody>
                      {lines.map((l) => {
                        const i = inputs[l.invoice_line_id] ?? { qty: "", rate: "", on: false };
                        const left = l.bought_qty - l.returned_qty;
                        const set = (patch: Partial<LineInput>) => setInputs((cur) => ({ ...cur, [l.invoice_line_id]: { ...i, ...patch } }));
                        return (
                          <tr key={l.invoice_line_id} className={goods && left <= 0 ? "opacity-50" : ""}>
                            <td><input type="checkbox" checked={i.on} disabled={goods && left <= 0} onChange={(e) => set({ on: e.target.checked })}
                              aria-label={`Include ${l.product_name}`} /></td>
                            <td>{l.product_name}<span className="block text-[11px] text-ink-muted">HSN {l.hsn_code ?? "—"} · bought at {formatCurrency(l.unit_price)}/{l.unit_of_measure}</span></td>
                            <td className="font-mono text-xs">{l.batch_number ?? "—"}</td>
                            <td className="text-right">{goods ? left : l.bought_qty} {l.unit_of_measure}</td>
                            <td className="text-right"><input type="number" min="0" step="any" className="form-input w-24 text-right" value={i.qty}
                              disabled={!i.on} onChange={(e) => set({ qty: e.target.value })} aria-label="Quantity" /></td>
                            <td className="text-right"><input type="number" min="0" step="any" className="form-input w-24 text-right" value={i.rate}
                              disabled={!i.on} onChange={(e) => set({ rate: e.target.value })} aria-label="Rate" /></td>
                            <td className="text-right">{l.gst_rate}</td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                  <div className="mt-3 text-sm text-right space-y-0.5">
                    <div>Taxable <strong>{formatCurrency(calc.taxable)}</strong></div>
                    {invoice.is_interstate
                      ? <div className="text-ink-muted">IGST {formatCurrency(calc.igst)}</div>
                      : <div className="text-ink-muted">CGST {formatCurrency(calc.cgst)} + SGST {formatCurrency(calc.sgst)}</div>}
                    <div className="text-base font-semibold">Debit note total {formatCurrency(total)}</div>
                    {invoice.is_reverse_charge && <p className="text-xs text-ink-muted">Reverse-charge invoice: the supplier is debited the value only; the GST reverses your RCM liability.</p>}
                    <p className="text-xs text-ink-muted">
                      {goods ? "Stock leaves at the batch's cost; " : "No stock moves; the purchase cost of these goods comes down; "}
                      input tax credit of {formatCurrency(calc.cgst + calc.sgst + calc.igst)} is reversed.
                    </p>
                  </div>
                </div>
              )}
            </div>

            <div className="px-6 py-4 border-t border-surface-border flex justify-end gap-2">
              <button className="btn-secondary" onClick={() => { setOpen(false); reset(); }}>Close</button>
              <button className="btn-primary" disabled={pending || !invoice} onClick={save}>Save draft</button>
            </div>
          </div>
        </>
      )}
    </div>
  );
}
