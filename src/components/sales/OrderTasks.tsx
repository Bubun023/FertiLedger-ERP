"use client";

import { useCallback, useEffect, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { loadOrderTasks, saveOrderTask, setOrderTaskStatus, type OrderTask } from "@/actions/order-tasks";
import { ORDER_TASK_IDEAS, dueLabel, istToday, mayCloseTask } from "@/lib/daily-work";
import { cn } from "@/lib/utils";

export type TaskViewer = { userId: string; isAdmin: boolean; canWrite: boolean };

/** One task with its tick box, "not needed" and (inside an order) "change". */
export function OrderTaskItem({ t, me, onChanged, onEdit, children }: {
  t: OrderTask; me: TaskViewer; onChanged: () => void; onEdit?: (t: OrderTask) => void; children?: React.ReactNode;
}) {
  const [busy, start] = useTransition();
  const mine = mayCloseTask(t, me);
  const set = (status: OrderTask["status"], note?: string) => start(async () => {
    const r = await setOrderTaskStatus(t.id, status, note);
    if (r.success) onChanged(); else toast.error(r.error);
  });
  const drop = () => {
    const why = window.prompt(`"${t.title}" is not needed. Why? (at least 5 letters)`);
    if (why !== null) set("CANCELLED", why);
  };
  const open = t.status === "OPEN";
  return (
    <li className="flex items-start gap-3 py-2.5">
      <input type="checkbox" className="mt-0.5 h-4 w-4 shrink-0 accent-leaf-700" checked={t.status === "DONE"} disabled={busy || !mine || t.status === "CANCELLED"}
        onChange={() => set(open ? "DONE" : "OPEN")} aria-label={`Done: ${t.title}, order ${t.order_number}`}
        title={mine ? undefined : me.canWrite ? "Only the person it is given to, whoever added it, or an admin can tick this" : "Your role is read-only"} />
      <div className="min-w-0 flex-1 text-sm">
        <div className={open ? "text-ink" : "text-ink-muted line-through"}>{t.title}</div>
        {children}
        <div className="text-xs text-ink-muted">
          {t.assigned_name ?? "Anyone"}
          {t.status === "DONE" && <> · done by {t.closed_by_name ?? "a user"}</>}
          {t.status === "CANCELLED" && <> · not needed{t.note ? `: ${t.note}` : ""}</>}
        </div>
      </div>
      {open && <span className={cn("shrink-0 text-xs", t.days_overdue > 0 ? "font-medium text-danger-600" : "text-ink-muted")}>{dueLabel(t.due_date, istToday())}</span>}
      {open && mine && (
        <span className="shrink-0 space-x-3 text-xs">
          {onEdit && <button type="button" className="text-leaf-700 hover:underline" onClick={() => onEdit(t)}>Change</button>}
          <button type="button" disabled={busy} className="text-ink-muted hover:underline" onClick={drop}>Not needed</button>
        </span>
      )}
    </li>
  );
}

/** The tasks of one sales order, with a form to add one. */
export default function OrderTasks({ orderId, cancelled, me, people }: {
  orderId: string; cancelled: boolean; me: TaskViewer; people: { id: string; name: string }[];
}) {
  const router = useRouter();
  const blank = { id: undefined as string | undefined, title: "", due_date: istToday(), assigned_to: "" };
  const [tasks, setTasks] = useState<OrderTask[] | null>(null);
  const [error, setError] = useState("");
  const [f, setF] = useState(blank);
  const [busy, start] = useTransition();
  const load = useCallback(async () => {
    const r = await loadOrderTasks(orderId);
    if ("error" in r) setError(r.error); else { setError(""); setTasks(r.tasks); }
  }, [orderId]);
  useEffect(() => { load(); }, [load]);
  const changed = () => { load(); router.refresh(); };
  function save(e: React.FormEvent) {
    e.preventDefault();
    start(async () => {
      const r = await saveOrderTask({ ...f, so_id: orderId });
      if (!r.success) { toast.error(r.error); return; }
      setF(blank); changed();
    });
  }
  const box = "form-input text-sm";
  return (
    <section aria-label="Tasks of this order" className="mt-4 border-t border-surface-border pt-3">
      <h3 className="text-sm font-semibold text-ink">Tasks</h3>
      {error && <p role="alert" className="py-2 text-sm text-red-700">{error}</p>}
      {tasks === null && !error && <p className="py-2 text-sm text-ink-muted">Loading…</p>}
      {tasks?.length === 0 && <p className="py-2 text-sm text-ink-muted">No tasks on this order.</p>}
      {tasks && tasks.length > 0 && (
        <ul className="divide-y divide-surface-border">
          {tasks.map((t) => <OrderTaskItem key={t.id} t={t} me={me} onChanged={changed}
            onEdit={(x) => setF({ id: x.id, title: x.title, due_date: x.due_date, assigned_to: x.assigned_to ?? "" })} />)}
        </ul>
      )}
      {me.canWrite && !cancelled && (
        <form onSubmit={save} className="mt-2 flex flex-wrap items-end gap-3">
          <div className="min-w-[220px] flex-1"><label className="form-label" htmlFor={`ot-t-${orderId}`}>{f.id ? "Change task" : "New task"}</label>
            <input id={`ot-t-${orderId}`} list={`ot-l-${orderId}`} className={`${box} w-full`} required minLength={3} maxLength={150} value={f.title}
              onChange={(e) => setF({ ...f, title: e.target.value })} placeholder="e.g. Collect the payment" />
            <datalist id={`ot-l-${orderId}`}>{ORDER_TASK_IDEAS.map((x) => <option key={x} value={x} />)}</datalist></div>
          <div><label className="form-label" htmlFor={`ot-d-${orderId}`}>Due</label>
            <input id={`ot-d-${orderId}`} type="date" className={box} required value={f.due_date} onChange={(e) => setF({ ...f, due_date: e.target.value })} /></div>
          <div><label className="form-label" htmlFor={`ot-w-${orderId}`}>Assigned to</label>
            <select id={`ot-w-${orderId}`} className={box} value={f.assigned_to} onChange={(e) => setF({ ...f, assigned_to: e.target.value })}>
              <option value="">Anyone</option>{people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></div>
          <button type="submit" disabled={busy} className="btn-primary">{f.id ? "Save" : "Add task"}</button>
          {f.id && <button type="button" className="btn-ghost" onClick={() => setF(blank)}>Cancel</button>}
        </form>
      )}
    </section>
  );
}
