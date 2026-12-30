"use client";

import { Fragment, useMemo, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { AlertTriangle, ChevronDown, ChevronRight, ClipboardCheck, PackageCheck, Plus, ReceiptText, Undo2 } from "lucide-react";
import { toast } from "sonner";
import type { FormLookups } from "@/actions/lookups";
import type { OrderToInvoice } from "@/actions/sales-invoices";
import { cancelChallanReturn, loadSaleChallan, postSaleChallan, setChallanInvoiceDays } from "@/actions/sale-challans";
import EntryActions from "@/components/entries/EntryActions";
import { EntryNote, useEntryEdit } from "@/components/entries/useEntryEdit";
import type { EntryRight } from "@/lib/entries";
import { STATE_LABEL, ageText, cannotInvoiceTogether, challanIssue, paperNo, type BookGap, type ChallanLine, type ChallanReturn, type OpenChallan, type SaleChallan } from "@/lib/sale-challans";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { ChallanForm, ReturnForm, approveAndPost } from "./ChallanForm";

export type Tab = "open" | "drafts" | "all" | "gaps";
type Can = { enter: boolean; post: boolean; admin: boolean; invoice: boolean };
const n = (v: number) => v.toLocaleString("en-IN", { maximumFractionDigits: 3 });

export default function ChallansClient({ open, drafts, latest, gaps, days, lookups, orders, right, can, initialTab, initialOrderId }: {
  open: OpenChallan[]; drafts: SaleChallan[]; latest: SaleChallan[]; gaps: BookGap[]; days: number; lookups: FormLookups; orders: OrderToInvoice[]; right: EntryRight; can: Can;
  initialTab?: Tab; /** ?order=<id>: a challan for that sales order */ initialOrderId?: string;
}) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [tab, setTab] = useState<Tab>(initialTab ?? "open");
  const [q, setQ] = useState("");
  const [party, setParty] = useState("");
  const [chosen, setChosen] = useState<string[]>([]);
  const initialOrder = orders.find((o) => o.id === initialOrderId);
  const [form, setForm] = useState<"none" | "new" | "edit">(can.enter && initialOrder ? "new" : "none");
  const [returning, setReturning] = useState<OpenChallan | null>(null);
  const edit = useEntryEdit("sale_challans");

  const waiting = useMemo(() => { const m = new Map<string, number>(); for (const c of open) m.set(c.party_id, (m.get(c.party_id) ?? 0) + c.pending_value); return m; }, [open]);
  const parties = useMemo(() => Array.from(new Map(open.map((c) => [c.party_id, c.party_name])).entries()).sort((a, b) => a[1].localeCompare(b[1])), [open]);
  const late = open.filter((c) => c.overdue), earlier = open.filter((c) => c.earlier_month);
  const find = <T extends SaleChallan>(rows: T[], goods: (c: T) => string) => {
    const t = q.trim().toLowerCase();
    return t ? rows.filter((c) => [paperNo(c), c.challan_no, c.party_name, c.vehicle_number, c.invoices, c.order_number, goods(c)].join(" ").toLowerCase().includes(t)) : rows;
  };
  const shownOpen = find(open, (c) => c.lines.map((l) => l.product_name).join(" ")).filter((c) => !party || c.party_id === party);
  const rows: SaleChallan[] = tab === "drafts" ? find(drafts, () => "") : find(latest, () => "");
  const picked = open.filter((c) => chosen.includes(c.id));
  const problem = picked.length ? cannotInvoiceTogether(picked) : null;
  const toggle = (id: string) => setChosen((x) => (x.includes(id) ? x.filter((y) => y !== id) : [...x, id]));
  const ready = shownOpen.filter((c) => !c.draft_invoices);
  const whole = !!party && ready.length > 0 && ready.every((c) => chosen.includes(c.id));

  const openEdit = (id: string) => edit.open(id, () => setForm("edit"));
  const closeForm = () => { setForm("none"); edit.close(); if (initialOrderId) router.replace("/sales/challans"); };
  const post = (c: SaleChallan) => {
    if (!window.confirm(`Challan ${paperNo(c)}: take the goods out of stock, delivered on ${formatDate(c.challan_date)}?`)) return;
    start(async () => {
      const r = await postSaleChallan(c.id);
      let err = r.success ? null : r.error;
      if (err && can.admin && challanIssue(err)) err = await approveAndPost(c.id, err);
      if (err) toast.error(err, { duration: 12000 }); else toast.success(`Challan ${paperNo(c)}: the goods are out of stock and wait for their invoice.`);
      router.refresh();
    });
  };
  const changeDays = () => {
    const v = window.prompt("How many days after the delivery must the invoice be made? Later challans are marked as late; nothing is blocked. Ask your tax adviser for the longest delay allowed.", String(days))?.trim();
    if (!v || Number(v) === days) return;
    start(async () => { const r = await setChallanInvoiceDays(Number(v)); if (r.success) { toast.success("Saved"); router.refresh(); } else toast.error(r.error); });
  };
  const missing = gaps.reduce((t, g) => t + g.missing, 0);
  const tabs: [Tab, string][] = [["open", `To invoice (${open.length})`], ["drafts", `Drafts (${drafts.length})`], ["all", "All challans"], ["gaps", `Missing numbers (${missing})`]];
  const actions = (c: SaleChallan) => <EntryActions type="sale_challans" id={c.id} number={c.challan_no} status={c.status} right={right} onEdit={() => openEdit(c.id)} busy={edit.opening} />;

  return (
    <div className="mx-auto max-w-7xl space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Deliveries on Challan</h1>
          <p className="page-subtitle">Goods sent out on a handwritten challan leave the stock at once and stay on this list until they are invoiced or come back</p>
        </div>
        {can.enter && <button className="btn btn-primary inline-flex items-center gap-2" onClick={() => { edit.close(); setForm("new"); }}><Plus className="h-4 w-4" /> New challan</button>}
      </div>

      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <Stat label="Challans to invoice" value={String(open.length)} />
        <Stat label="Value, about" value={formatCurrency(open.reduce((t, c) => t + c.pending_value, 0))} />
        <Stat label={`Later than ${days} day${days === 1 ? "" : "s"}`} value={String(late.length)} bad={late.length > 0} action={can.admin ? <button onClick={changeDays} disabled={pending} className="text-xs font-medium text-leaf-700 hover:underline">Change days</button> : undefined} />
        <Stat label="Delivered in an earlier month" value={String(earlier.length)} bad={earlier.length > 0} />
      </div>

      <div className="tab-row flex gap-1 border-b border-surface-border" role="tablist">
        {tabs.map(([k, label]) => (
          <button key={k} role="tab" aria-selected={tab === k} onClick={() => setTab(k)}
            className={cn("-mb-px whitespace-nowrap border-b-2 px-4 py-2 text-sm font-medium", tab === k ? "border-leaf-600 text-leaf-700" : "border-transparent text-ink-muted hover:text-ink")}>{label}</button>))}
      </div>

      {tab !== "gaps" && <div className="flex flex-wrap items-center gap-3">
        <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search number, party, goods, lorry…" aria-label="Search challans" className="input w-full sm:w-72" />
        {tab === "open" && parties.length > 1 && <select value={party} onChange={(e) => { setParty(e.target.value); setChosen([]); }} aria-label="Party" className="input w-full sm:w-72">
          <option value="">All parties</option>{parties.map(([id, name]) => <option key={id} value={id}>{name}</option>)}</select>}
        {tab === "open" && party && can.invoice && <label className="inline-flex items-center gap-2 text-sm"><input type="checkbox" checked={whole} onChange={() => setChosen(whole ? [] : ready.map((c) => c.id))} className="h-4 w-4 accent-leaf-700" /> Choose all of this party</label>}
      </div>}

      {tab === "open" && (shownOpen.length === 0 ? <Empty text={open.length ? "No challan matches." : "Everything delivered on a challan is invoiced or came back."} /> : (
        <div className="card overflow-x-auto p-0">
          <table className="data-table stack-phone w-full text-sm">
            <thead><tr>{can.invoice && <th aria-label="Choose" />}<th>Paper no.</th><th>Delivered</th><th>Party</th><th>Goods to invoice</th><th>About</th><th>Action</th></tr></thead>
            <tbody>
              {shownOpen.map((c) => (
                <tr key={c.id} className={cn(chosen.includes(c.id) && "bg-leaf-50")}>
                  {can.invoice && <td><input type="checkbox" disabled={!!c.draft_invoices} aria-label={`Choose challan ${paperNo(c)}`} checked={chosen.includes(c.id)} onChange={() => toggle(c.id)} className="h-4 w-4 accent-leaf-700" /></td>}
                  <td><span className="font-mono font-semibold">{paperNo(c)}</span><div className="text-xs text-ink-muted">{c.challan_no}</div><EntryNote row={c} /></td>
                  <td data-label="Delivered"><span>{formatDate(c.challan_date)}<span className={cn("block text-xs", c.overdue ? "font-medium text-red-700" : "text-ink-muted")}>{ageText(c.age_days)}{c.overdue && ", late"}{c.earlier_month && ", earlier month"}</span></span></td>
                  <td>{c.party_name}{c.order_number && <div className="text-xs text-ink-muted">Order {c.order_number}</div>}{c.vehicle_number && <div className="text-xs text-ink-muted">Lorry {c.vehicle_number}</div>}</td>
                  <td>{c.lines.map((l) => <div key={l.id}>{n(l.pending_qty)} {l.unit_of_measure} {l.product_name}{l.pending_qty !== l.qty && <span className="text-xs text-ink-muted"> (of {n(l.qty)})</span>}</div>)}</td>
                  <td data-label="About" className="whitespace-nowrap">{formatCurrency(c.pending_value)}</td>
                  <td><div className="flex flex-wrap items-center gap-1">
                    {c.draft_invoices && <span className="text-xs font-medium text-amber-800">Draft invoice {c.draft_invoices}: <Link href="/sales/invoices?status=DRAFT" className="underline">post it</Link></span>}
                    {can.invoice && !c.draft_invoices && <Link href={`/sales/invoices?challans=${c.id}`} className="btn btn-secondary btn-sm inline-flex items-center gap-1"><ReceiptText className="h-3.5 w-3.5" /> Invoice</Link>}
                    {can.enter && can.post && <button onClick={() => setReturning(c)} className="btn btn-ghost btn-sm inline-flex items-center gap-1"><Undo2 className="h-3.5 w-3.5" /> Came back</button>}
                    {actions(c)}
                  </div></td>
                </tr>))}
            </tbody>
          </table>
        </div>))}

      {(tab === "drafts" || tab === "all") && (rows.length === 0 ? <Empty text={tab === "drafts" ? "No drafts." : "No challan found."} /> : (
        <div className="card overflow-x-auto p-0">
          {tab === "drafts" && <p className="border-b border-surface-border px-5 py-3 text-sm text-ink-muted">Entered, but the goods are still counted in stock. Send them out, or delete the draft if the paper challan was not used.</p>}
          <table className="data-table stack-phone w-full text-sm">
            <thead><tr><th>Paper no.</th><th>Delivered</th><th>Party</th><th>Quantity</th><th>State</th><th>Invoices</th><th>Action</th></tr></thead>
            <tbody>{rows.map((c) => <Row key={c.id} c={c} can={can} pending={pending} mayUndo={right.cancel} actions={actions(c)} onPost={() => post(c)} />)}</tbody>
          </table>
          {tab === "all" && latest.length >= 500 && <p className="px-5 py-3 text-xs text-ink-muted">The latest 500 challans. Every challan still to be invoiced is on the first tab, however old it is.</p>}
        </div>))}

      {tab === "gaps" && (gaps.length === 0 ? <Empty text="No number is missing between the first and the last challan of each book." /> : (
        <div className="card overflow-x-auto p-0">
          <p className="border-b border-surface-border px-5 py-3 text-sm text-ink-muted">Numbers of your paper books that were never entered here. Look for these papers: goods may have left without being recorded. A spoilt paper can be entered as a draft and cancelled with the reason.</p>
          <table className="data-table stack-phone w-full text-sm">
            <thead><tr><th>Year</th><th>Book</th><th>Missing</th><th>How many</th><th>Number before it is dated</th></tr></thead>
            <tbody>{gaps.map((g) => <tr key={`${g.fy}${g.book_no}${g.missing_from}`}><td data-label="Year">{g.fy}</td><td data-label="Book">{g.book_no ?? "—"}</td>
              <td data-label="Missing" className="font-mono font-semibold">{g.missing_from === g.missing_to ? g.missing_from : `${g.missing_from} to ${g.missing_to}`}</td><td data-label="How many">{g.missing}</td><td data-label="Number before it is dated">{formatDate(g.after_date)}</td></tr>)}</tbody>
          </table>
        </div>))}

      {picked.length > 0 && tab === "open" && (
        <div className="sticky bottom-4 z-30 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-surface-border bg-white p-4 shadow-lg">
          <p className="text-sm">{problem ? <span className="inline-flex items-center gap-2 text-amber-800"><AlertTriangle className="h-4 w-4" />{problem}</span>
            : <><b>{picked.length} challan{picked.length === 1 ? "" : "s"}</b> of {picked[0].party_name}, about {formatCurrency(picked.reduce((t, c) => t + c.pending_value, 0))}</>}</p>
          <div className="flex gap-2"><button onClick={() => setChosen([])} className="btn btn-secondary btn-sm">Clear</button>
            {!problem && <Link href={`/sales/invoices?challans=${picked.map((c) => c.id).join(",")}`} className="btn btn-primary btn-sm inline-flex items-center gap-1"><ReceiptText className="h-4 w-4" /> Make one invoice</Link>}</div>
        </div>)}

      {form !== "none" && <ChallanForm key={edit.entry?.id ?? "new"} lookups={lookups} orders={orders} waiting={waiting} edit={edit} admin={can.admin} initialOrder={form === "new" ? initialOrder : undefined} onClose={closeForm} />}
      {returning && <ReturnForm challan={returning} lookups={lookups} onClose={() => setReturning(null)} />}
    </div>
  );
}

function Stat({ label, value, bad, action }: { label: string; value: string; bad?: boolean; action?: React.ReactNode }) {
  return <div className={cn("card p-4", bad && "border-red-300 bg-red-50")}><div className="flex items-start justify-between gap-2"><p className="text-xs uppercase tracking-wide text-ink-muted">{label}</p>{action}</div>
    <p className={cn("mt-1 text-2xl font-bold", bad ? "text-red-600" : "text-ink")}>{value}</p></div>;
}
const Empty = ({ text }: { text: string }) => <div className="card flex flex-col items-center gap-3 p-12 text-center text-sm text-ink-muted"><ClipboardCheck className="h-8 w-8 text-ink-faint" />{text}</div>;

function Row({ c, can, pending, mayUndo, actions, onPost }: { c: SaleChallan; can: Can; pending: boolean; mayUndo: boolean; actions: React.ReactNode; onPost: () => void }) {
  const router = useRouter();
  const [detail, setDetail] = useState<{ lines: ChallanLine[]; returns: ChallanReturn[] } | null>(null);
  const [open, setOpen] = useState(false);
  const [busy, start] = useTransition();
  const load = () => start(async () => { const d = await loadSaleChallan(c.id); if (d) setDetail(d); else toast.error("Could not load the items."); });
  const undo = (r: ChallanReturn) => {
    const why = window.prompt(`Cancel the return of ${n(r.qty)} on ${formatDate(r.return_date)}? The goods count as delivered again. Reason (at least 5 letters):`)?.trim();
    if (!why) return;
    start(async () => { const x = await cancelChallanReturn(r.id, why); if (!x.success) { toast.error(x.error, { duration: 10000 }); return; } toast.success("Return cancelled"); setDetail(await loadSaleChallan(c.id)); router.refresh(); });
  };
  const st = STATE_LABEL[c.state];
  return (
    <Fragment>
      <tr>
        <td><button onClick={() => { if (!open) load(); setOpen(!open); }} aria-expanded={open} className="inline-flex items-start gap-1 text-left">{open ? <ChevronDown className="mt-0.5 h-4 w-4" /> : <ChevronRight className="mt-0.5 h-4 w-4" />}
          <span><span className="font-mono font-semibold">{paperNo(c)}</span><span className="block text-xs text-ink-muted">{c.challan_no}</span></span></button></td>
        <td data-label="Delivered">{formatDate(c.challan_date)}</td>
        <td>{c.party_name}{c.approval_reason && <div className="text-xs text-ink-muted">Approved: {c.approval_reason}</div>}</td>
        <td data-label="Quantity">{n(c.qty)}{c.returned_qty > 0 && <span className="block text-xs text-ink-muted">{n(c.returned_qty)} came back</span>}</td>
        <td data-label="State"><span className="block"><span className={cn("badge text-xs", st.badge)}>{st.text}</span><EntryNote row={c} /></span></td>
        <td data-label="Invoices" className="font-mono text-xs">{c.invoices ?? "—"}</td>
        <td><div className="flex flex-wrap items-center gap-1">
          {c.status === "DRAFT" && can.enter && can.post && <button onClick={onPost} disabled={pending} className="btn btn-primary btn-sm inline-flex items-center gap-1 disabled:opacity-50"><PackageCheck className="h-3.5 w-3.5" /> Goods have left</button>}
          {actions}</div></td>
      </tr>
      {open && <tr><td colSpan={7} className="bg-surface-subtle">
        {!detail ? <p className="text-sm text-ink-muted">{busy ? "Loading…" : "Nothing to show."}</p> : <div className="space-y-1 text-sm">
          <p className="text-xs text-ink-muted">From {c.location_name}{c.vehicle_number && ` · lorry ${c.vehicle_number}`}{c.received_by && ` · received by ${c.received_by}`}{c.order_number && ` · order ${c.order_number}`}{c.narration && ` · ${c.narration}`}</p>
          {detail.lines.map((l) => <div key={l.id}>
            <p>{n(l.qty)} {l.unit_of_measure} <b className="font-medium">{l.product_name}</b>{l.batch_number && ` · ${l.batch_number}`}{l.unit_rate > 0 && ` · at ${formatCurrency(l.unit_rate)}`}
              {l.billed_qty > 0 && <span className="text-ink-muted"> · {n(l.billed_qty)} on {l.invoices}</span>}{l.pending_qty > 0 && <span className="font-medium text-amber-800"> · {n(l.pending_qty)} to invoice</span>}</p>
            {detail.returns.filter((r) => r.challan_line_id === l.id).map((r) => <p key={r.id} className={cn("text-xs text-ink-muted", r.cancelled_at && "line-through")}>{n(r.qty)} came back on {formatDate(r.return_date)} to {r.location}: {r.reason}
              {!r.cancelled_at && mayUndo && <button onClick={() => undo(r)} disabled={busy} className="ml-2 font-medium text-red-700 hover:underline">Cancel this return</button>}</p>)}
          </div>)}
        </div>}
      </td></tr>}
    </Fragment>
  );
}
