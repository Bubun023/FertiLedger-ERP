"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { Check, ClipboardList, Pencil, Plus, Truck, X } from "lucide-react";
import { toast } from "sonner";
import { closeCompanyAllocation, decideCompanyAllocation, setLiftingMfmsRef } from "@/actions/company-allocations";
import type { FormLookups } from "@/actions/lookups";
import { SOURCE_LABEL, allocationLabel, canLift, freeQty, papersPending, toLift, type CompanyAllocation, type Lifting, type ShortOrder } from "@/lib/company-allocations";
import { istToday } from "@/lib/daily-work";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { AllocationForm, LiftForm, SetAsideForm } from "./AllocationForms";

export type Tab = "short" | "approve" | "lift" | "papers" | "all";
type Can = { enter: boolean; decide: boolean; setAside: boolean; mfms: boolean };
type Dialog = { kind: "edit"; a?: CompanyAllocation } | { kind: "lift"; a: CompanyAllocation } | { kind: "aside"; a: CompanyAllocation };
const TONE = { warning: "badge-warning", info: "badge-info", success: "badge-success", danger: "badge-danger", plain: "badge" } as const;
const n = (v: number) => v.toLocaleString("en-IN", { maximumFractionDigits: 3 });

export default function AllocationsClient({ allocations, shortOrders, lookups, userId, can, initialTab }: {
  allocations: CompanyAllocation[]; shortOrders: ShortOrder[]; lookups: FormLookups; userId: string; can: Can; initialTab?: Tab;
}) {
  const lists = {
    approve: allocations.filter((a) => a.status === "PENDING"),
    lift: allocations.filter(canLift),
    papers: allocations.filter(papersPending),
    all: allocations,
  };
  const [tab, setTab] = useState<Tab>(initialTab ?? (lists.approve.length && can.decide ? "approve" : shortOrders.length ? "short" : lists.lift.length ? "lift" : lists.papers.length ? "papers" : "all"));
  const [dialog, setDialog] = useState<Dialog | null>(null);
  const tabs: [Tab, string][] = [["short", `Orders short of stock (${shortOrders.length})`], ["approve", `Waiting for approval (${lists.approve.length})`],
    ["lift", `To lift (${lists.lift.length})`], ["papers", `Company papers pending (${lists.papers.length})`], ["all", `All (${allocations.length})`]];
  const empty = { approve: "No allocation is waiting for approval.", lift: "Nothing is left to lift.", papers: "The company's invoice and MFMS reference are in for every lifting.", all: "No company allocations yet." };

  return (
    <div className="mx-auto max-w-6xl space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Company Allocations</h1>
          <p className="page-subtitle">Goods a company has allotted to you: set aside for orders, lift by lorry, then collect the company&apos;s invoice and MFMS reference</p>
        </div>
        {can.enter && <button className="btn btn-primary inline-flex items-center gap-2" onClick={() => setDialog({ kind: "edit" })}><Plus className="h-4 w-4" /> New allocation</button>}
      </div>

      <div className="tab-row flex gap-1 border-b border-surface-border" role="tablist">
        {tabs.map(([k, label]) => (
          <button key={k} role="tab" aria-selected={tab === k} onClick={() => setTab(k)}
            className={cn("-mb-px whitespace-nowrap border-b-2 px-4 py-2 text-sm font-medium", tab === k ? "border-leaf-600 text-leaf-700" : "border-transparent text-ink-muted hover:text-ink")}>{label}</button>
        ))}
      </div>

      {tab === "short" ? <ShortOrders orders={shortOrders} /> : lists[tab].length === 0 ? (
        <div className="card flex flex-col items-center gap-3 p-12 text-center text-sm text-ink-muted"><ClipboardList className="h-8 w-8 text-ink-faint" />{empty[tab]}</div>
      ) : lists[tab].map((a) => <Card key={a.id} a={a} mine={a.created_by === userId} can={can} open={setDialog} />)}

      {dialog?.kind === "edit" && <AllocationForm allocation={dialog.a} lookups={lookups} onClose={() => setDialog(null)} onSaved={(s) => { setDialog(null); setTab(s === "APPROVED" ? "lift" : "approve"); }} />}
      {dialog?.kind === "lift" && <LiftForm allocation={dialog.a} lookups={lookups} onClose={() => setDialog(null)} onSaved={() => { setDialog(null); setTab("papers"); }} />}
      {dialog?.kind === "aside" && <SetAsideForm allocation={dialog.a} orders={shortOrders} onClose={() => setDialog(null)} />}
    </div>
  );
}

function ShortOrders({ orders }: { orders: ShortOrder[] }) {
  if (!orders.length) return <div className="card p-12 text-center text-sm text-ink-muted">Every confirmed fertilizer order has its stock reserved or set aside on an allocation.</div>;
  return (
    <div className="card overflow-x-auto p-0">
      <p className="border-b border-surface-border px-5 py-3 text-sm text-ink-muted">Confirmed fertilizer orders without enough stock. They stay open until goods arrive: use an allocation under &quot;To lift&quot;, or ask the company for one.</p>
      <table className="data-table stack-phone">
        <thead><tr><th>Order</th><th>Customer</th><th>Product</th><th>Ordered, to supply</th><th>Reserved</th><th>On allocations</th><th>Short</th></tr></thead>
        <tbody>
          {orders.map((o) => (
            <tr key={o.so_line_id}>
              <td><Link href={`/sales/orders?order=${o.so_id}`} className="font-mono text-xs font-semibold text-leaf-700 hover:underline">{o.order_number}</Link><div className="text-xs text-ink-muted">{formatDate(o.order_date)}</div></td>
              <td className="text-sm">{o.customer ?? "—"}</td>
              <td className="text-sm font-medium">{o.product}
                {o.in_stock > 0 && <div className="text-xs font-normal text-amber-700">{n(o.in_stock)} {o.uom} free in stock: reserve it on the order</div>}
                {o.elsewhere > 0 && <div className="text-xs font-normal text-amber-700">{n(o.elsewhere)} {o.uom} free at another location</div>}
              </td>
              <td data-label="Ordered, to supply" className="text-sm">{n(o.pending_qty)} {o.uom}</td>
              <td data-label="Reserved" className="text-sm">{n(o.reserved_qty)}</td>
              <td data-label="On allocations" className="text-sm">{n(o.allocated_qty)}</td>
              <td data-label="Short" className="text-sm font-semibold text-red-700">{n(o.short_qty)} {o.uom}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Card({ a, mine, can, open }: { a: CompanyAllocation; mine: boolean; can: Can; open: (d: Dialog) => void }) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const today = istToday();
  const label = allocationLabel(a, today);
  const run = (what: () => Promise<{ success: boolean; error?: string }>, done: string) => start(async () => {
    const r = await what();
    if (r.success) toast.success(done); else toast.error(r.error ?? "Could not save.", { duration: 10000 });
    router.refresh();
  });
  const reject = () => { const why = window.prompt(`Why is ${a.allocation_number} rejected?`)?.trim(); if (why) run(() => decideCompanyAllocation(a.id, false, a.version, why), `${a.allocation_number} rejected`); };
  const close = () => {
    const why = window.prompt(a.liftings.length ? `Why will the rest of ${a.allocation_number} not be lifted?` : `Why is ${a.allocation_number} cancelled?`)?.trim();
    if (why) run(() => closeCompanyAllocation(a.id, why), `${a.allocation_number} closed`);
  };
  const lift = canLift(a);

  return (
    <section className="card p-0" aria-label={a.allocation_number}>
      <div className="flex flex-wrap items-start justify-between gap-3 px-5 pt-4">
        <div className="min-w-0">
          <p className="flex flex-wrap items-center gap-2">
            <span className="font-mono text-sm font-semibold text-ink">{a.allocation_number}</span>
            <span className={cn("badge text-xs", TONE[label.tone])}>{label.text}</span>
          </p>
          <p className="mt-1 text-sm text-ink">{a.supplier_name} <span className="text-ink-muted">· company ref {a.company_ref}</span></p>
          <p className="mt-0.5 text-xs text-ink-muted">
            {SOURCE_LABEL[a.source_type]}: {a.source_name} · allotted {formatDate(a.allocation_date)}
            {a.valid_until && <> · lift by <span className={cn(lift && a.valid_until < today && "font-medium text-red-600")}>{formatDate(a.valid_until)}</span></>} · entered by {a.created_by_name ?? "—"}
          </p>
          {a.note && <p className="mt-0.5 text-xs text-ink-muted">{a.note}</p>}
          {a.decided_by_name && <p className="mt-0.5 text-xs text-ink-muted">{a.status === "REJECTED" ? "Rejected" : "Approved"} by {a.decided_by_name}{a.decision_note && <>: {a.decision_note}</>}</p>}
          {a.close_reason && <p className="mt-0.5 text-xs text-ink-muted">Closed: {a.close_reason}</p>}
        </div>
        <div className="flex flex-wrap gap-2">
          {can.decide && a.status === "PENDING" && <>
            <button disabled={pending} onClick={() => run(() => decideCompanyAllocation(a.id, true, a.version), `${a.allocation_number} approved`)} className="btn btn-primary btn-sm inline-flex items-center gap-1"><Check className="h-4 w-4" /> Approve</button>
            <button disabled={pending} onClick={reject} className="btn btn-secondary btn-sm inline-flex items-center gap-1 text-red-700"><X className="h-4 w-4" /> Reject</button>
          </>}
          {can.enter && lift && <button disabled={pending} onClick={() => open({ kind: "lift", a })} className="btn btn-primary btn-sm inline-flex items-center gap-1"><Truck className="h-4 w-4" /> Record lifting</button>}
          {can.setAside && lift && <button disabled={pending} onClick={() => open({ kind: "aside", a })} className="btn btn-secondary btn-sm">Set aside for orders</button>}
          {can.enter && (mine || can.decide) && ["PENDING", "REJECTED"].includes(a.status) && <button disabled={pending} onClick={() => open({ kind: "edit", a })} className="btn btn-secondary btn-sm inline-flex items-center gap-1"><Pencil className="h-3.5 w-3.5" /> Change</button>}
          {can.enter && (mine || can.decide) && (a.status === "PENDING" || lift) && <button disabled={pending} onClick={close} className="btn btn-ghost btn-sm">{a.liftings.length ? "Close the rest" : "Cancel"}</button>}
        </div>
      </div>

      <div className="mt-3 overflow-x-auto">
        <table className="stack-phone w-full text-sm">
          <thead className="border-y border-surface-border bg-surface-subtle text-xs text-ink-muted"><tr>
            <th className="px-5 py-2 text-left font-medium">Product</th><th className="px-3 py-2 text-right font-medium">Allotted</th><th className="px-3 py-2 text-right font-medium">Lifted</th>
            <th className="px-3 py-2 text-right font-medium">To lift</th><th className="px-3 py-2 text-right font-medium">Not set aside</th><th className="px-5 py-2 text-right font-medium">Expected rate</th>
          </tr></thead>
          <tbody className="divide-y divide-surface-border">
            {a.lines.map((l) => (
              <tr key={l.id}>
                <td className="px-5 py-2"><span className="font-medium">{l.product}</span>
                  {l.orders.map((o) => <span key={o.so_line_id} className="block text-xs text-ink-muted">{n(o.qty)} for {o.order_number}{o.customer && `, ${o.customer}`}{o.lifted_qty > 0 && ` (${o.lifted_qty === o.qty ? "lifted" : `${n(o.lifted_qty)} lifted`})`}</span>)}</td>
                <td data-label="Allotted" className="whitespace-nowrap px-3 py-2 text-right">{n(l.qty)} {l.uom}</td>
                <td data-label="Lifted" className="px-3 py-2 text-right">{n(l.lifted_qty)}</td>
                <td data-label="To lift" className="px-3 py-2 text-right font-medium">{["APPROVED", "PENDING"].includes(a.status) ? n(toLift(l)) : "—"}</td>
                <td data-label="Not set aside" className="px-3 py-2 text-right">{a.status === "APPROVED" ? n(freeQty(l)) : "—"}</td>
                <td data-label="Expected rate" className="px-5 py-2 text-right">{l.rate == null ? "—" : formatCurrency(l.rate)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {a.liftings.map((f) => <LiftingRow key={f.id} f={f} can={can} pending={pending} run={run} />)}
    </section>
  );
}

function LiftingRow({ f, can, pending, run }: { f: Lifting; can: Can; pending: boolean; run: (what: () => Promise<{ success: boolean; error?: string }>, done: string) => void }) {
  const enterRef = () => {
    const ref = window.prompt(`Company's MFMS reference for ${f.dispatch_ref}`, f.mfms_ref ?? "")?.trim();
    if (!ref || ref === f.mfms_ref) return;
    const why = f.mfms_ref ? window.prompt("Why is it changed?")?.trim() : undefined;
    if (f.mfms_ref && !why) return;
    run(() => setLiftingMfmsRef(f.id, ref, why), "MFMS reference saved");
  };
  return (
    <div className="flex flex-wrap items-start justify-between gap-3 border-t border-surface-border px-5 py-3 text-sm">
      <div className="min-w-0">
        <p><Truck className="mr-1 inline h-4 w-4 text-ink-muted" />{formatDate(f.lift_date)} · {f.items.map((i) => `${n(i.qty)} ${i.uom} ${i.product}`).join(", ")} → {f.location}</p>
        <p className="mt-0.5 text-xs text-ink-muted">Challan {f.dispatch_ref} · lorry {f.vehicle_number}{f.transporter && ` (${f.transporter})`} · receipt {f.memo_no}</p>
        {f.items.filter((i) => i.returned > 0 || i.waived > 0).map((i) => <p key={i.product} className="mt-0.5 text-xs text-ink-muted">{i.product}: {[i.returned > 0 && `${n(i.returned)} returned`, i.waived > 0 && `${n(i.waived)} will not be billed`].filter(Boolean).join(", ")}</p>)}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        {f.invoice_pending
          ? <Link href="/purchases/memo" className="badge badge-warning text-xs hover:underline">{f.invoices ? `Part billed (${f.invoices}): match the rest` : "Company invoice pending: match it"}</Link>
          : <span className="badge badge-success text-xs">{f.invoices ? `Invoice ${f.invoices}` : "No invoice to come"}</span>}
        {f.mfms_ref ? <span className="badge badge-success text-xs">MFMS {f.mfms_ref}</span> : f.mfms_pending && <span className="badge badge-warning text-xs">MFMS reference pending</span>}
        {can.mfms && (f.mfms_ref || f.mfms_pending) && <button disabled={pending} onClick={enterRef} className="btn btn-ghost btn-sm">{f.mfms_ref ? "Correct MFMS" : "Enter MFMS"}</button>}
      </div>
    </div>
  );
}
