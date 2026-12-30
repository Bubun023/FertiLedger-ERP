"use client";

import { useState, useTransition } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { CheckCircle2, Circle, Download, ListPlus, Printer } from "lucide-react";
import {
  addStandardTasks, carryOverSalesOrder, loadSalesExport, saveWorkTask, setInvoiceMfmsReceipt, setWorkTaskDone,
  type ChecklistRow, type MfmsPending, type OrderDue, type SalesExportRow, type WorkTask, type WorkTaskRow,
} from "@/actions/daily-work";
import type { OpenDraft } from "@/actions/daily-work";
import type { OrderTask } from "@/actions/order-tasks";
import { OrderTaskItem } from "@/components/sales/OrderTasks";
import { setInvoiceMfmsDd } from "@/actions/sales-invoices";
import { downloadCsv } from "@/lib/csv-export";
import { CHECKLIST, DRAFT_KINDS, exportRanges, type DailyTab, type Recurrence, type TaskPriority, type TaskTag } from "@/lib/daily-work";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { roleLabel } from "@/lib/roles";
import { useDraftsOnly } from "@/components/layout/StaffRole";

const RECURRENCES: Recurrence[] = ["DAILY", "WEEKLY", "MONTHLY", "QUARTERLY", "ONCE"];
const PRIORITIES: TaskPriority[] = ["CRITICAL", "HIGH", "MEDIUM", "LOW"];
const TAGS: TaskTag[] = ["FINANCIAL", "COMPLIANCE", "INVENTORY", "SALES", "OTHER"];
const INPUT = "border border-surface-border rounded-lg px-3 py-2 text-sm bg-white focus:outline-none focus:ring-2 focus:ring-leaf-600";
const word = (s: string) => s.charAt(0) + s.slice(1).toLowerCase().replace(/_/g, " ");
const qty = (n: number) => Number(n).toLocaleString("en-IN", { maximumFractionDigits: 3 });
const days = (n: number) => (n === 1 ? "1 day" : `${n} days`);

const EXPORT_COLUMNS: [string, (r: SalesExportRow) => unknown][] = [
  ["Date", (r) => formatDate(r.doc_date)], ["Document type", (r) => word(r.doc_type)], ["Document no.", (r) => r.doc_number],
  ["Original invoice", (r) => r.original_number], ["Order no.", (r) => r.order_number], ["Party", (r) => r.party], ["GSTIN", (r) => r.gstin],
  ["MFMS ID", (r) => r.mfms_id], ["Product", (r) => r.product], ["Category", (r) => r.category], ["HSN", (r) => r.hsn_code], ["Qty", (r) => r.qty],
  ["Unit", (r) => r.unit], ["Rate", (r) => r.rate], ["Taxable value", (r) => r.taxable], ["GST %", (r) => r.gst_rate], ["CGST", (r) => r.cgst],
  ["SGST", (r) => r.sgst], ["IGST", (r) => r.igst], ["Cess", (r) => r.cess], ["Line total", (r) => r.line_total],
  ["Document total", (r) => r.doc_total], ["MFMS DD no.", (r) => r.mfms_dd_number], ["MFMS receipt", (r) => r.mfms_receipt_ref], ["E-way bill", (r) => r.eway_bill],
];

type Props = {
  initialTab: DailyTab; today: string; canWrite: boolean; isAdmin: boolean; checklist: ChecklistRow[]; drafts: OpenDraft[]; mfms: MfmsPending[]; orders: OrderDue[];
  tasks: WorkTaskRow[]; taskList: WorkTask[]; people: { id: string; name: string }[];
  orderTasks: OrderTask[]; userId: string;
};

export default function DailyWorkClient({ initialTab, today, canWrite, isAdmin, checklist, drafts, mfms, orders, tasks, taskList, people, orderTasks, userId }: Props) {
  const draftsOnly = useDraftsOnly();
  const [tab, setTab] = useState<DailyTab>(initialTab);
  const openTasks = tasks.filter((t) => t.status !== "DONE").length;
  const overdue = orders.filter((o) => o.days_overdue > 0).length;
  const tabs: [DailyTab, string][] = [
    ["checklist", "Morning checklist"], ["drafts", `Drafts to check (${drafts.filter((d) => d.junior).length})`], ["mfms", `MFMS (${mfms.length})`], ["orders", `Open orders (${orders.length})`],
    ["tasks", `Tasks (${openTasks + orderTasks.filter((t) => t.status === "OPEN").length})`], ["export", "Sales export"],
  ];
  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Daily Work</h1>
          <p className="page-subtitle">What is waiting today, {formatDate(today)}</p>
        </div>
        <Link href="/daily/pack" className="btn-secondary"><Printer className="h-4 w-4" /> Print daily pack</Link>
      </div>
      <div className="flex flex-wrap gap-1 border-b border-surface-border">
        {tabs.map(([t, label]) => (
          <button key={t} type="button" onClick={() => setTab(t)} aria-pressed={tab === t}
            className={cn("px-4 py-2 text-sm font-medium border-b-2 -mb-px transition-colors",
              tab === t ? "border-leaf-700 text-leaf-700" : "border-transparent text-ink-muted hover:text-ink")}>{label}</button>
        ))}
      </div>
      {tab === "checklist" && <Checklist rows={checklist} openTasks={openTasks} go={setTab} />}
      {tab === "drafts" && <Drafts rows={drafts} />}
      {tab === "mfms" && <Mfms rows={mfms} today={today} canWrite={canWrite && !draftsOnly} />}
      {tab === "orders" && <Orders rows={orders} overdue={overdue} today={today} canWrite={canWrite && !draftsOnly} />}
      {tab === "tasks" && <OrderTaskList rows={orderTasks} me={{ userId, isAdmin, canWrite }} />}
      {tab === "tasks" && <Tasks rows={tasks} list={taskList} people={people} today={today} canWrite={canWrite} isAdmin={isAdmin} />}
      {tab === "export" && <SalesExport today={today} />}
    </div>
  );
}

function Empty({ children }: { children: React.ReactNode }) {
  return <p className="card p-10 text-center text-sm text-ink-muted">{children}</p>;
}

// ─── drafts to check ─────────────────────────────────────────
function Drafts({ rows }: { rows: OpenDraft[] }) {
  const [all, setAll] = useState(false);
  const shown = all ? rows : rows.filter((r) => r.junior);
  return (
    <div className="space-y-3">
      <label className="flex items-center gap-2 text-sm text-ink-muted">
        <input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Show the drafts of everybody ({rows.length})
      </label>
      {shown.length === 0 ? <Empty>{all ? "No drafts." : "No drafts of CO-2 or DO-2 are waiting."}</Empty> : (
        <div className="card overflow-x-auto">
          <table className="data-table stack-phone">
            <thead><tr><th>Entry</th><th>Number</th><th>Date</th><th>Party</th><th className="text-right">Amount</th><th>Made by</th><th></th></tr></thead>
            <tbody>
              {shown.map((d) => {
                const kind = DRAFT_KINDS[d.entry_type];
                return (
                  <tr key={d.id}>
                    <td data-label="Entry">{kind?.name ?? d.entry_type}</td>
                    <td data-label="Number" className="font-medium">{d.doc_no}</td>
                    <td data-label="Date">{formatDate(d.doc_date)}</td>
                    <td data-label="Party">{d.party ?? "—"}</td>
                    <td data-label="Amount" className="text-right">{d.amount === null ? "—" : formatCurrency(d.amount)}</td>
                    <td data-label="Made by"><div>{d.maker ?? "—"}{d.maker_role && <span className="block text-xs text-ink-muted">{roleLabel(d.maker_role)}</span>}</div></td>
                    <td><Link href={kind?.href ?? "/"} className="text-leaf-700 hover:underline">Open</Link></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

// ─── checklist ────────────────────────────────────────────────
function Checklist({ rows, openTasks, go }: { rows: ChecklistRow[]; openTasks: number; go: (t: DailyTab) => void }) {
  const byItem = new Map(rows.map((r) => [r.item, r]));
  const lines = CHECKLIST.map((c) => ({ ...c, pending: byItem.get(c.item)?.pending ?? 0, oldest: byItem.get(c.item)?.oldest ?? null }));
  const row = "w-full flex items-center gap-3 px-5 py-3 text-left hover:bg-surface-subtle";
  const body = (label: string, pending: number, oldest: string | null, urgent?: boolean) => (
    <>
      {pending === 0 ? <CheckCircle2 className="h-5 w-5 shrink-0 text-leaf-600" /> : <Circle className={cn("h-5 w-5 shrink-0", urgent ? "text-danger-500" : "text-gold-600")} />}
      <span className={cn("flex-1 text-sm", pending === 0 ? "text-ink-muted" : "text-ink")}>{label}</span>
      {oldest && pending > 0 && <span className="text-xs text-ink-muted">oldest {formatDate(oldest)}</span>}
      <span className={cn("text-sm font-semibold tabular-nums w-10 text-right", pending === 0 ? "text-ink-muted" : urgent ? "text-danger-600" : "text-ink")}>{pending}</span>
    </>
  );
  return (
    <ul className="card divide-y divide-surface-border">
      <li><button type="button" className={row} onClick={() => go("tasks")}>{body("Regular tasks open or missed", openTasks, null)}</button></li>
      {lines.map((l) => (
        <li key={l.item}>
          {l.tab
            ? <button type="button" className={row} onClick={() => go(l.tab!)}>{body(l.label, l.pending, l.oldest, l.urgent)}</button>
            : <Link href={l.href} className={row}>{body(l.label, l.pending, l.oldest, l.urgent)}</Link>}
        </li>
      ))}
    </ul>
  );
}

// ─── MFMS ─────────────────────────────────────────────────────
function Mfms({ rows, today, canWrite }: { rows: MfmsPending[]; today: string; canWrite: boolean }) {
  if (rows.length === 0) return <Empty>Every fertilizer invoice has its MFMS numbers.</Empty>;
  return (
    <div className="card overflow-x-auto">
      <table className="data-table w-full text-sm">
        <thead><tr><th>Invoice</th><th>Date</th><th>Order</th><th>Party</th><th>Fertilizer</th><th>Waiting</th><th>DD number</th><th>Next step</th></tr></thead>
        <tbody>{rows.map((r) => <MfmsRow key={`${r.id}-${r.stage}`} r={r} today={today} canWrite={canWrite} />)}</tbody>
      </table>
    </div>
  );
}
function MfmsRow({ r, today, canWrite }: { r: MfmsPending; today: string; canWrite: boolean }) {
  const router = useRouter();
  const [value, setValue] = useState("");
  const [date, setDate] = useState(today);
  const [busy, start] = useTransition();
  const dd = r.stage === "DD";
  function save(e: React.FormEvent) {
    e.preventDefault();
    start(async () => {
      let error: string | undefined;
      if (dd) error = (await setInvoiceMfmsDd(r.id, value)).error;
      else { const x = await setInvoiceMfmsReceipt(r.id, value, date); if (!x.success) error = x.error; }
      if (error) toast.error(error);
      else { toast.success(`${r.invoice_number}: ${dd ? "DD number" : "receipt"} saved`); router.refresh(); }
    });
  }
  return (
    <tr>
      <td className="font-mono">{r.invoice_number}</td>
      <td>{formatDate(r.invoice_date)}</td>
      <td className="font-mono">{r.order_number ?? "—"}</td>
      <td>{r.customer_name ?? "—"}{r.mfms_id && <span className="block text-xs text-ink-muted">MFMS ID {r.mfms_id}</span>}</td>
      <td>{r.products}<span className="block text-xs text-ink-muted">Qty {qty(r.fertilizer_qty)}</span></td>
      <td className={r.days_pending > 1 ? "text-danger-600" : ""}>{r.days_pending <= 0 ? "Today" : days(r.days_pending)}</td>
      <td className="font-mono">{r.mfms_dd_number ?? "—"}</td>
      <td>
        {!canWrite ? (dd ? "DD number needed" : "Receipt needed") : (
          <form onSubmit={save} className="flex items-center gap-2">
            <input value={value} onChange={(e) => setValue(e.target.value)} required maxLength={30} className={`${INPUT} w-36`}
              placeholder={dd ? "DD number" : "Receipt id"} aria-label={`${dd ? "MFMS DD number" : "MFMS receipt id"} for ${r.invoice_number}`} />
            {!dd && <input type="date" value={date} min={r.invoice_date} max={today} onChange={(e) => setDate(e.target.value)} required
              className={`${INPUT} w-36`} aria-label={`Receipt date for ${r.invoice_number}`} />}
            <button type="submit" disabled={busy} className="btn-primary">Save</button>
          </form>
        )}
      </td>
    </tr>
  );
}

// ─── orders ───────────────────────────────────────────────────
function Orders({ rows, overdue, today, canWrite }: { rows: OrderDue[]; overdue: number; today: string; canWrite: boolean }) {
  if (rows.length === 0) return <Empty>No open orders.</Empty>;
  return (
    <div className="space-y-3">
      <p className="text-sm text-ink-muted">
        An order should be invoiced by the day after it is taken. {overdue > 0 ? `${overdue} past the date: invoice them, or carry them over with a remark.` : "None are late."}
      </p>
      <div className="card overflow-x-auto">
        <table className="data-table w-full text-sm">
          <thead><tr><th>Order</th><th>Taken</th><th>Party</th><th>Amount</th><th>Status</th><th>Due</th><th>Carried over</th><th></th></tr></thead>
          <tbody>{rows.map((r) => <OrderRow key={`${r.id}-${r.carried_times}`} r={r} today={today} canWrite={canWrite} />)}</tbody>
        </table>
      </div>
    </div>
  );
}
function OrderRow({ r, today, canWrite }: { r: OrderDue; today: string; canWrite: boolean }) {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [to, setTo] = useState(today);
  const [remark, setRemark] = useState("");
  const [busy, start] = useTransition();
  function save(e: React.FormEvent) {
    e.preventDefault();
    start(async () => {
      const x = await carryOverSalesOrder(r.id, to, remark);
      if (x.success) { toast.success(`${r.order_number} carried over to ${formatDate(to)}`); router.refresh(); } else toast.error(x.error);
    });
  }
  return (
    <>
      <tr>
        <td className="font-mono">{r.order_number}</td>
        <td>{formatDate(r.order_date)}</td>
        <td>{r.customer_name ?? "—"}</td>
        <td className="tabular-nums">{formatCurrency(Number(r.total_amount))}</td>
        <td>{word(r.status)}</td>
        <td>{formatDate(r.due_date)}{r.days_overdue > 0 && <span className="block text-xs text-danger-600">{days(r.days_overdue)} late</span>}</td>
        <td>{r.carried_times > 0 ? <>{r.carried_times}×<span className="block text-xs text-ink-muted">{r.last_remark}</span></> : "—"}</td>
        <td className="whitespace-nowrap text-right space-x-3">
          {canWrite && (r.status === "DRAFT"
            ? <Link href={`/sales/orders?order=${r.id}`} className="text-leaf-700 hover:underline">Confirm</Link>
            : <Link href={`/sales/invoices?order=${r.id}`} className="text-leaf-700 hover:underline">Invoice</Link>)}
          {canWrite && <button type="button" onClick={() => setOpen(!open)} aria-expanded={open} className="text-leaf-700 hover:underline">Carry over</button>}
        </td>
      </tr>
      {open && (
        <tr>
          <td colSpan={8}>
            <form onSubmit={save} className="flex flex-wrap items-end gap-3 py-2">
              <div><label className="form-label" htmlFor={`to-${r.id}`}>New date</label>
                <input id={`to-${r.id}`} type="date" required min={today} value={to} onChange={(e) => setTo(e.target.value)} className={INPUT} /></div>
              <div className="flex-1 min-w-[240px]"><label className="form-label" htmlFor={`rm-${r.id}`}>Remark *</label>
                <input id={`rm-${r.id}`} required minLength={5} maxLength={500} value={remark} onChange={(e) => setRemark(e.target.value)} className={`${INPUT} w-full`} placeholder="Why it could not be billed" /></div>
              <button type="submit" disabled={busy} className="btn-primary">Carry over</button>
            </form>
          </td>
        </tr>
      )}
    </>
  );
}

// ─── tasks of sales orders ────────────────────────────────────
function OrderTaskList({ rows, me }: { rows: OrderTask[]; me: { userId: string; isAdmin: boolean; canWrite: boolean } }) {
  const router = useRouter();
  const [mine, setMine] = useState(false);
  const shown = mine ? rows.filter((t) => t.assigned_to === me.userId) : rows;
  return (
    <section className="card p-5" aria-label="Order tasks">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 className="font-semibold">Order tasks</h2>
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={mine} onChange={(e) => setMine(e.target.checked)} className="h-4 w-4 accent-leaf-700" /> Only mine</label>
      </div>
      {shown.length === 0
        ? <p className="pt-3 text-sm text-ink-muted">{mine ? "No order task is given to you." : "No open order tasks."} Add one from an order in <Link href="/sales/orders" className="text-leaf-700 hover:underline">Sales Orders</Link>.</p>
        : <ul className="mt-2 divide-y divide-surface-border">{shown.map((t) => (
            <OrderTaskItem key={t.id} t={t} me={me} onChanged={() => router.refresh()}>
              <div className="text-xs"><Link href={`/sales/orders?order=${t.so_id}`} className="font-mono text-leaf-700 hover:underline">{t.order_number}</Link> · {t.customer_name ?? "No name"}</div>
            </OrderTaskItem>))}</ul>}
    </section>
  );
}

// ─── regular tasks ────────────────────────────────────────────────────
function Tasks({ rows, list, people, today, canWrite, isAdmin }: {
  rows: WorkTaskRow[]; list: WorkTask[]; people: { id: string; name: string }[]; today: string; canWrite: boolean; isAdmin: boolean;
}) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const blank = { id: "", name: "", description: "", recurrence: "DAILY" as Recurrence, start_date: today, assigned_to: "", priority: "HIGH" as TaskPriority, tag: "FINANCIAL" as TaskTag, is_active: true };
  const [f, setF] = useState(blank);
  const [manage, setManage] = useState(false);

  const tick = (r: WorkTaskRow) => start(async () => {
    const x = await setWorkTaskDone(r.task_id, r.period_start, r.status !== "DONE");
    if (x.success) router.refresh(); else toast.error(x.error);
  });
  const standard = () => start(async () => {
    const x = await addStandardTasks();
    if (x.success) { toast.success(x.added ? `${x.added} tasks added` : "All of them are already in the list"); router.refresh(); } else toast.error(x.error);
  });
  function save(e: React.FormEvent) {
    e.preventDefault();
    start(async () => {
      const x = await saveWorkTask(f);
      if (x.success) { toast.success(`${f.name} saved`); setF(blank); router.refresh(); } else toast.error(x.error);
    });
  }
  const period = (r: WorkTaskRow) => (r.period_start === r.period_end ? formatDate(r.period_start) : `${formatDate(r.period_start)} – ${formatDate(r.period_end)}`);

  return (
    <div className="space-y-6">
      <h2 className="font-semibold">Regular tasks</h2>
      {rows.length === 0 ? <Empty>No tasks yet.{isAdmin ? " Add the usual list below, or your own." : " An admin can add them."}</Empty> : (
        <div className="card overflow-x-auto">
          <table className="data-table w-full text-sm">
            <thead><tr><th>Done</th><th>Task</th><th>For</th><th>Repeats</th><th>Priority</th><th>Assigned to</th><th>Status</th></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={`${r.task_id}-${r.period_start}`}>
                  <td><input type="checkbox" className="h-4 w-4 accent-leaf-700" checked={r.status === "DONE"} disabled={!canWrite || busy}
                    onChange={() => tick(r)} aria-label={`${r.name}, ${period(r)}`} /></td>
                  <td>{r.name}{r.description && <span className="block text-xs text-ink-muted">{r.description}</span>}</td>
                  <td>{period(r)}</td>
                  <td>{word(r.recurrence)}</td>
                  <td>{word(r.priority)}</td>
                  <td>{r.assigned_name ?? "Anyone"}</td>
                  <td><span className={r.status === "DONE" ? "badge-success" : r.status === "OVERDUE" ? "badge-danger" : "badge-warning"}>
                    {r.status === "DONE" ? "Done" : r.status === "OVERDUE" ? "Missed" : "Open"}</span>
                    {r.done_by_name && <span className="block text-xs text-ink-muted">{r.done_by_name}</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {isAdmin && (
        <div className="space-y-4">
          <div className="flex flex-wrap gap-3">
            <button type="button" onClick={standard} disabled={busy} className="btn-secondary"><ListPlus className="h-4 w-4" /> Add the usual tasks</button>
            <button type="button" onClick={() => setManage(!manage)} aria-expanded={manage} className="btn-secondary">{manage ? "Close task list" : "Add or change tasks"}</button>
          </div>
          {manage && (
            <>
              <form onSubmit={save} className="card p-5 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
                <div className="sm:col-span-2"><label className="form-label" htmlFor="wt-name">Task *</label>
                  <input id="wt-name" required minLength={3} maxLength={100} value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} className={`${INPUT} w-full`} /></div>
                <div className="sm:col-span-2"><label className="form-label" htmlFor="wt-desc">Description</label>
                  <input id="wt-desc" maxLength={500} value={f.description} onChange={(e) => setF({ ...f, description: e.target.value })} className={`${INPUT} w-full`} /></div>
                <div><label className="form-label" htmlFor="wt-rec">Repeats</label>
                  <select id="wt-rec" value={f.recurrence} onChange={(e) => setF({ ...f, recurrence: e.target.value as Recurrence })} className={`${INPUT} w-full`}>
                    {RECURRENCES.map((x) => <option key={x} value={x}>{word(x)}</option>)}</select></div>
                <div><label className="form-label" htmlFor="wt-start">{f.recurrence === "ONCE" ? "Due date" : "Starts"}</label>
                  <input id="wt-start" type="date" required value={f.start_date} onChange={(e) => setF({ ...f, start_date: e.target.value })} className={`${INPUT} w-full`} /></div>
                <div><label className="form-label" htmlFor="wt-who">Assigned to</label>
                  <select id="wt-who" value={f.assigned_to} onChange={(e) => setF({ ...f, assigned_to: e.target.value })} className={`${INPUT} w-full`}>
                    <option value="">Anyone</option>{people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></div>
                <div><label className="form-label" htmlFor="wt-pri">Priority</label>
                  <select id="wt-pri" value={f.priority} onChange={(e) => setF({ ...f, priority: e.target.value as TaskPriority })} className={`${INPUT} w-full`}>
                    {PRIORITIES.map((x) => <option key={x} value={x}>{word(x)}</option>)}</select></div>
                <div><label className="form-label" htmlFor="wt-tag">Type</label>
                  <select id="wt-tag" value={f.tag} onChange={(e) => setF({ ...f, tag: e.target.value as TaskTag })} className={`${INPUT} w-full`}>
                    {TAGS.map((x) => <option key={x} value={x}>{word(x)}</option>)}</select></div>
                <label className="flex items-center gap-2 text-sm self-end pb-2"><input type="checkbox" checked={f.is_active} onChange={(e) => setF({ ...f, is_active: e.target.checked })} className="h-4 w-4 accent-leaf-700" /> Active</label>
                <div className="flex gap-2 self-end sm:col-span-2">
                  <button type="submit" disabled={busy} className="btn-primary">{f.id ? "Save changes" : "Add task"}</button>
                  {f.id && <button type="button" onClick={() => setF(blank)} className="btn-secondary">Cancel</button>}
                </div>
              </form>
              {list.length > 0 && (
                <div className="card overflow-x-auto">
                  <table className="data-table w-full text-sm">
                    <thead><tr><th>Task</th><th>Repeats</th><th>Starts</th><th>Active</th><th></th></tr></thead>
                    <tbody>{list.map((t) => (
                      <tr key={t.id}><td>{t.name}</td><td>{word(t.recurrence)}</td><td>{formatDate(t.start_date)}</td><td>{t.is_active ? "Yes" : "No"}</td>
                        <td className="text-right"><button type="button" className="text-leaf-700 hover:underline" onClick={() => setF({ ...t, description: t.description ?? "", assigned_to: t.assigned_to ?? "" })}>Edit</button></td></tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
            </>
          )}
        </div>
      )}
    </div>
  );
}

// ─── export ───────────────────────────────────────────────────
function SalesExport({ today }: { today: string }) {
  const ranges = exportRanges(today);
  const [from, setFrom] = useState(today);
  const [to, setTo] = useState(today);
  const [busy, start] = useTransition();
  const [last, setLast] = useState<{ text: string } | null>(null);
  const run = () => start(async () => {
    const x = await loadSalesExport(from, to);
    if ("error" in x) { toast.error(x.error); return; }
    if (x.rows.length === 0) { setLast({ text: "No posted sales in this period." }); return; }
    downloadCsv(`sales-${from}${to === from ? "" : `-to-${to}`}.csv`, EXPORT_COLUMNS.map(([h]) => h), x.rows.map((r) => EXPORT_COLUMNS.map(([, g]) => g(r))));
    const sum = (g: (r: SalesExportRow) => number | null) => x.rows.reduce((a, r) => a + Number(g(r) ?? 0), 0);
    setLast({ text: `${x.rows.length} lines. Taxable ${formatCurrency(sum((r) => r.taxable))}, GST ${formatCurrency(sum((r) => Number(r.cgst) + Number(r.sgst) + Number(r.igst) + Number(r.cess)))}, total ${formatCurrency(sum((r) => r.doc_total))}.` });
  });
  return (
    <div className="card p-5 space-y-4">
      <p className="text-sm text-ink-muted">Every posted invoice, counter memo, credit note and farmer sale, one row per product, as a CSV file for Excel. The totals match the GST sales register.</p>
      <div className="flex flex-wrap gap-2">
        {ranges.map((r) => (
          <button key={r.label} type="button" onClick={() => { setFrom(r.from); setTo(r.to); }} aria-pressed={from === r.from && to === r.to}
            className={cn("btn-secondary btn-sm", from === r.from && to === r.to && "border-leaf-700 text-leaf-700")}>{r.label}</button>
        ))}
      </div>
      <div className="flex flex-wrap items-end gap-3">
        <div><label className="form-label" htmlFor="ex-from">From</label><input id="ex-from" type="date" value={from} onChange={(e) => setFrom(e.target.value)} className={INPUT} /></div>
        <div><label className="form-label" htmlFor="ex-to">To</label><input id="ex-to" type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} className={INPUT} /></div>
        <button type="button" onClick={run} disabled={busy || !from || !to} className="btn-primary"><Download className="h-4 w-4" /> {busy ? "Preparing…" : "Download CSV"}</button>
      </div>
      {last && <p className="text-sm text-ink" role="status">{last.text}</p>}
    </div>
  );
}
