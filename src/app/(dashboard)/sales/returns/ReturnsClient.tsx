"use client";

import { useEffect, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, Plus, Undo2, X } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import {
  approveReinvoiceOverride, approveReturnRequest, correctReturnRequest, createCreditNoteFromReturn, createReinvoiceDraft, createReturnRequest,
  getReturnExport, getReturnRequestDetail, getReturnableLines, rejectReturnRequest, verifyReturnCompliance, verifyReturnCustody,
  type ReinvoiceDraft, type ReturnRegisterRow, type ReturnRequestDetail, type ReturnableInvoice, type ReturnableLine,
} from "@/actions/sales-returns";
import EntryActions from "@/components/entries/EntryActions";
import { useEntryEdit, correctedToast, EditBanner, EntryNote, type EntryEdit } from "@/components/entries/useEntryEdit";
import type { EntryRight } from "@/lib/entries";
import { postCreditNote } from "@/actions/credit-notes";
import InvoicePicker from "@/components/forms/InvoicePicker";
import ListFilterBar from "@/components/lists/ListFilterBar";
import ListPager from "@/components/lists/ListPager";
import ListTotals from "@/components/lists/ListTotals";
import { useListFilters } from "@/components/lists/useListFilters";
import { istToday as todayIso } from "@/lib/daily-work";
import { orderQuery } from "@/lib/order-list";
import type { ReturnFilters, ReturnList, ReturnStatus } from "@/lib/sales-list";
import { VOUCHER_PAGE_SIZE } from "@/lib/voucher-list";
import { postSalesInvoice } from "@/actions/sales-invoices";
import { creditOverText } from "@/lib/credit";
import { ACTUAL_LABEL, ACTUAL_STATUSES, GOODS_BACK_STATUSES, IFMS_STATUSES, REASON_LABEL, RETURN_REASONS } from "@/lib/sales-returns";

const STATUS_CLASS: Record<string, string> = { SUBMITTED: "badge-warning", APPROVED: "badge-info", CREDITED: "badge-success", REJECTED: "badge-danger", CANCELLED: "badge-gray" };
const label = (s: string | null | undefined) => (s ?? "").replace(/_/g, " ").toLowerCase();
const n = (v: number | undefined) => (v ?? 0).toLocaleString("en-IN");
const PILLS: [ReturnStatus, string][] = [["SUBMITTED", "Submitted"], ["APPROVED", "Approved"], ["CREDITED", "Credited"], ["REJECTED", "Rejected"], ["CANCELLED", "Cancelled"]];
const qty = (n: number | null | undefined) => (n == null ? "—" : Number(n).toLocaleString("en-IN"));

type Panel = { id: string; kind: "compliance" | "custody" | "reinvoice" } | null;

export default function ReturnsClient({
  list, invoices, drafts, customers, locations, right,
}: {
  list: ReturnList;
  invoices: ReturnableInvoice[];
  drafts: ReinvoiceDraft[];
  customers: { id: string; name: string }[];
  locations: { id: string; name: string; type: string }[];
  right: EntryRight;
}) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const { rows, filters, counts } = list;
  const { search, setSearch, loading, go } = useListFilters(filters, (f) => `/sales/returns${orderQuery(f)}`);
  const needsAction = filters.status === "ALL" && filters.show === "ALL";
  const [showForm, setShowForm] = useState(false);
  const [panel, setPanel] = useState<Panel>(null);
  const edit = useEntryEdit("sales_return_requests");
  function closeForm() { setShowForm(false); edit.close(); }

  function run(fn: () => Promise<{ success: boolean; error?: string }>, ok: string, after?: () => void) {
    start(async () => {
      const res = await fn();
      if (!res.success) { toast.error(res.error ?? "Failed"); return; }
      toast.success(ok);
      after?.();
      router.refresh();
    });
  }

  function approve(r: ReturnRegisterRow) {
    const authority = window.prompt(`Approve ${r.request_no}: approving authority (name / designation)`);
    if (!authority?.trim()) return;
    const note = window.prompt("Approval note (at least 10 characters)");
    if (!note) return;
    run(() => approveReturnRequest(r.request_id, authority, note), `${r.request_no} approved.`);
  }
  function reject(r: ReturnRegisterRow) {
    const note = window.prompt(`Reject ${r.request_no}: reason (at least 10 characters)`);
    if (!note) return;
    run(() => rejectReturnRequest(r.request_id, note), `${r.request_no} rejected.`);
  }
  function makeCreditNote(r: ReturnRegisterRow) {
    const date = window.prompt(`Credit note date for ${r.request_no} (YYYY-MM-DD)`, todayIso());
    if (!date) return;
    start(async () => {
      const res = await createCreditNoteFromReturn(r.request_id, date);
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`Draft credit note ${res.cnNumber} created. Post it to bring the goods back.`);
      router.refresh();
    });
  }
  function postCn(r: ReturnRegisterRow) {
    if (!r.credit_note_id || !confirm(`Post credit note ${r.credit_note_number}? It reverses the sale${GOODS_BACK_STATUSES.includes(r.actual_status ?? "") ? " and takes the goods back into stock" : ""}.`)) return;
    run(async () => { const x = await postCreditNote(r.credit_note_id!); return { success: !!x.success, error: x.error }; },
        `Credit note ${r.credit_note_number} posted.`);
  }
  function postDraft(d: ReinvoiceDraft, r: ReturnRegisterRow) {
    if (!confirm(`Post fresh invoice ${d.invoice_number}?`)) return;
    start(async () => {
      let res = await postSalesInvoice(d.id);
      if (!res.success && res.error?.includes("same buyer needs a senior compliance override")) {
        const reason = window.prompt(`${res.error}\n\nAdmins only: written reason for re-invoicing ${r.customer_name ?? "the same buyer"} (at least 10 characters):`);
        if (!reason || reason.trim().length < 10) { toast.error("Posting cancelled: a reason of at least 10 characters is required."); return; }
        const ref = window.prompt("Reference of the written approval (accountant / company / agriculture authority):")?.trim();
        if (!ref) { toast.error("Posting cancelled: the approval reference is required."); return; }
        const ov = await approveReinvoiceOverride(d.id, reason, ref);
        if (!ov.success) { toast.error(ov.error); return; }
        res = await postSalesInvoice(d.id);
      }
      if (!res.success) { toast.error(res.error ?? "Could not post."); return; }
      toast.success(`Fresh invoice ${d.invoice_number} posted.`);
      if (res.creditOver) toast.warning(creditOverText("The buyer", res.creditOver), { description: "Recorded in Credit Control.", duration: 12000 });
      router.refresh();
    });
  }

  function exportCsv() {
    start(async () => {
      const res = await getReturnExport(filters);
      if ("error" in res) { toast.error(res.error); return; }
      saveCsv(res.rows);
    });
  }
  function saveCsv(all: ReturnRegisterRow[]) {
    downloadCsv(`sales-returns-${todayIso()}.csv`,
      ["Request", "Date", "Status", "Original invoice", "Invoice date", "Days after invoice", "Customer", "Reason", "Detail", "Party letter",
       "Actual status", "Compliance", "iFMS status", "iFMS correction ref", "Buyer ITC claimed", "ITC declaration", "Requested", "Verified",
       "Sold by buyer", "Approved by", "Credit note", "CN date", "Credit amount", "Fresh invoices", "Same-buyer re-invoices", "Party returns (12m)"],
      all.map((r) => [r.request_no, r.request_date, r.status, r.original_invoice_no, r.original_invoice_date, r.days_after_invoice, r.customer_name,
        r.reason_code, r.reason_detail, r.party_letter_ref, r.actual_status, r.compliance_status, r.ifms_status, r.ifms_correction_ref,
        r.buyer_itc_claimed ? "yes" : "no", r.itc_declaration_ref, r.requested_qty, r.verified_qty, r.sold_by_buyer_qty, r.approval_authority,
        r.credit_note_number, r.credit_note_date, r.credit_amount, r.fresh_invoices, r.same_buyer_reinvoices, r.party_returns_12m]));
  }

  return (
    <div className="space-y-6">
      <ListTotals items={[["Awaiting checks / approval", n(counts.SUBMITTED)], ["Approved, not credited", n(counts.APPROVED)],
        ["Parties with 3+ returns (12 m)", n(list.totals.repeat_parties)], ["Re-invoiced to same buyer", n(list.totals.same_buyer)]]} />

      <ListFilterBar<ReturnFilters> filters={filters} counts={counts} statuses={PILLS} shows={[]}
        first={[{ label: `Needs action (${n(counts.OPEN)})`, on: needsAction, change: { status: "ALL", show: "ALL" } },
                { label: `All (${n(counts.EVERY)})`, on: filters.status === "ALL" && !needsAction, change: { status: "ALL", show: "EVERY" } }]}
        placeholder="Request, invoice, customer, letter, credit note…" search={search} setSearch={setSearch} go={go} />

      <div className="flex gap-2 justify-end">
        <button onClick={exportCsv} disabled={busy || list.total === 0} className="btn border border-surface-border flex items-center gap-1 text-sm disabled:opacity-50"><Download className="w-4 h-4" />CSV</button>
        <button onClick={() => (showForm ? closeForm() : setShowForm(true))} className="btn-primary flex items-center gap-1"><Plus className="w-4 h-4" />New return request</button>
      </div>

      {showForm && <RequestForm key={edit.entry?.id ?? "new"} invoices={invoices} edit={edit} busy={busy} start={start} onClose={closeForm}
                                onDone={() => { closeForm(); setPanel(null); router.refresh(); }} />}

      <div className="card overflow-hidden">
        <div className={cn("overflow-x-auto transition-opacity", loading && "opacity-50")} aria-busy={loading}>
        {rows.length === 0 ? <div className="p-10 text-center text-sm text-ink-muted">
          {needsAction ? "No return request needs action" : "No return request"}{filters.q || filters.from || filters.to ? " in this search." : "."}
          {needsAction && (counts.EVERY ?? 0) > 0 && <button onClick={() => go({ show: "EVERY" })} className="ml-2 text-leaf-700 underline">Show all {n(counts.EVERY)}</button>}
        </div> : (
          <table className="data-table">
            <thead><tr>
              <th>Request</th><th>Original invoice</th><th>Customer</th><th>Reason</th>
              <th className="text-right">Req. / verified</th><th>Checks</th><th>Status</th><th>Credit note</th><th>Fresh invoice</th><th></th>
            </tr></thead>
            <tbody>
              {rows.map((r) => {
                const rowDrafts = drafts.filter((d) => d.reinvoice_of_request_id === r.request_id);
                const goodsBack = GOODS_BACK_STATUSES.includes(r.actual_status ?? "");
                return [
                  <tr key={r.request_id}>
                    <td className="font-mono text-xs">{r.request_no}<div className="text-ink-faint">{formatDate(r.request_date)}</div></td>
                    <td className="font-mono text-xs">{r.original_invoice_no}<div className="text-ink-faint">{formatDate(r.original_invoice_date)} · {r.days_after_invoice} d</div></td>
                    <td>{r.customer_name ?? "—"}
                      {r.party_returns_12m >= 3 && <div className="text-xs text-warning-600">{r.party_returns_12m} returns in 12 months</div>}</td>
                    <td className="text-xs max-w-[220px]" title={r.reason_detail}>{REASON_LABEL[r.reason_code] ?? label(r.reason_code)}
                      <div className="text-ink-faint">Letter {r.party_letter_ref}</div></td>
                    <td className="text-right">{qty(r.requested_qty)} / {qty(r.verified_qty)}
                      {Number(r.sold_by_buyer_qty) > 0 && <div className="text-xs text-ink-faint">buyer sold {qty(r.sold_by_buyer_qty)}</div>}</td>
                    <td className="text-xs whitespace-nowrap">
                      <div>Compliance: <b className={r.compliance_status === "FAILED" ? "text-danger-600" : ""}>{label(r.compliance_status)}</b>
                        {r.ifms_status && <span className="text-ink-faint"> ({label(r.ifms_status)})</span>}</div>
                      <div>Goods: <b>{label(r.custody_status)}</b>{r.actual_status && <span className="text-ink-faint"> ({ACTUAL_LABEL[r.actual_status]})</span>}</div>
                    </td>
                    <td><span className={cn("badge text-xs", STATUS_CLASS[r.status])}>{label(r.status)}</span>
                      {r.approval_authority && <div className="text-xs text-ink-faint">by {r.approval_authority}</div>}
                      <EntryNote row={r} /></td>
                    <td className="text-xs font-mono">{r.credit_note_number ?? "—"}
                      {r.credit_note_number && <div className="text-ink-faint">{label(r.credit_note_status)} · {formatCurrency(r.credit_amount ?? 0)}</div>}</td>
                    <td className="text-xs font-mono max-w-[180px]">{r.fresh_invoices ?? "—"}
                      {r.same_buyer_reinvoices > 0 && <div className="text-warning-600 font-sans">same buyer (override)</div>}</td>
                    <td className="whitespace-nowrap">
                      <div className="flex flex-wrap gap-1">
                        {r.status === "SUBMITTED" && r.compliance_status === "PENDING" &&
                          <button disabled={busy} onClick={() => setPanel({ id: r.request_id, kind: "compliance" })} className="text-xs px-2 py-1 border rounded">Compliance check</button>}
                        {r.status === "SUBMITTED" && r.custody_status === "PENDING" &&
                          <button disabled={busy} onClick={() => setPanel({ id: r.request_id, kind: "custody" })} className="text-xs px-2 py-1 border rounded">Goods check</button>}
                        {r.status === "SUBMITTED" && r.compliance_status === "VERIFIED" && r.custody_status === "VERIFIED" &&
                          <button disabled={busy} onClick={() => approve(r)} className="text-xs px-2 py-1 bg-leaf-700 text-white rounded">Approve</button>}
                        {r.status === "APPROVED" && r.credit_note_status !== "DRAFT" &&
                          <button disabled={busy} onClick={() => makeCreditNote(r)} className="text-xs px-2 py-1 bg-navy-950 text-white rounded">Create credit note</button>}
                        {r.status === "APPROVED" && r.credit_note_status === "DRAFT" &&
                          <button disabled={busy} onClick={() => postCn(r)} className="text-xs px-2 py-1 bg-leaf-700 text-white rounded">Post {r.credit_note_number}</button>}
                        {r.status === "CREDITED" && goodsBack &&
                          <button disabled={busy} onClick={() => setPanel({ id: r.request_id, kind: "reinvoice" })} className="text-xs px-2 py-1 border rounded">Fresh invoice</button>}
                        {rowDrafts.map((d) => (
                          <button key={d.id} disabled={busy} onClick={() => postDraft(d, r)} className="text-xs px-2 py-1 bg-leaf-700 text-white rounded">Post {d.invoice_number}</button>
                        ))}
                        {(r.status === "SUBMITTED" || (r.status === "APPROVED" && r.credit_note_status !== "DRAFT")) &&
                          <button disabled={busy} onClick={() => reject(r)} className="text-xs px-2 py-1 border rounded text-danger-600">Reject</button>}
                        <EntryActions type="sales_return_requests" id={r.request_id} number={r.request_no} status={r.status} right={right} busy={edit.opening}
                                      onEdit={() => edit.open(r.request_id, () => { setPanel(null); setShowForm(true); window.scrollTo({ top: 0, behavior: "smooth" }); })} />
                      </div>
                    </td>
                  </tr>,
                  panel?.id === r.request_id && (
                    <tr key={`${r.request_id}-panel`}><td colSpan={10} className="bg-surface-subtle">
                      {panel.kind === "compliance" && <CompliancePanel row={r} busy={busy} run={run} onClose={() => setPanel(null)} />}
                      {panel.kind === "custody" && <CustodyPanel row={r} locations={locations} busy={busy} run={run} onClose={() => setPanel(null)} />}
                      {panel.kind === "reinvoice" && <ReinvoicePanel row={r} customers={customers} busy={busy} start={start}
                                                                     onClose={() => { setPanel(null); router.refresh(); }} />}
                    </td></tr>
                  ),
                ];
              })}
            </tbody>
          </table>
        )}
        </div>
        <ListPager page={filters.page} size={VOUCHER_PAGE_SIZE} shown={rows.length} total={list.total} noun="requests" loading={loading} onPage={(page) => go({ page })} />
      </div>
    </div>
  );
}

type RunFn = (fn: () => Promise<{ success: boolean; error?: string }>, ok: string, after?: () => void) => void;
type StartFn = (cb: () => Promise<void>) => void;

function PanelHead({ title, onClose }: { title: string; onClose: () => void }) {
  return (
    <div className="flex items-center justify-between mb-3">
      <h3 className="text-sm font-semibold">{title}</h3>
      <button onClick={onClose} className="text-ink-muted"><X className="w-4 h-4" /></button>
    </div>
  );
}

/* ── new request ── */
/* also corrects a request: then the invoice is fixed and the form opens with what is stored */
function RequestForm({ invoices, edit, busy, start, onClose, onDone }: {
  invoices: ReturnableInvoice[]; edit: EntryEdit; busy: boolean; start: StartFn; onClose: () => void; onDone: () => void;
}) {
  const old = edit.entry?.header, stored = edit.entry?.lines;
  const [invoiceId, setInvoiceId] = useState<string>(old?.original_invoice_id ?? "");
  const [lines, setLines] = useState<ReturnableLine[]>([]);
  const [q, setQ] = useState<Record<string, { req: string; sold: string }>>(() => Object.fromEntries((stored ?? []).map((l) =>
    [l.original_line_id, { req: String(Number(l.requested_qty)), sold: Number(l.sold_by_buyer_qty) ? String(Number(l.sold_by_buyer_qty)) : "" }])));
  const [h, setH] = useState(old ? { requestDate: old.request_date as string, reasonCode: old.reason_code as string, reasonDetail: old.reason_detail as string, partyLetterRef: old.party_letter_ref as string,
    goodsDelivered: !!old.goods_delivered, goodsMarketable: !!old.goods_marketable, buyerItcClaimed: !!old.buyer_itc_claimed, currentLocationNote: (old.current_location_note ?? "") as string,
    subsidyPosStatus: (old.subsidy_pos_status ?? "") as string }
    : { requestDate: todayIso(), reasonCode: "NOT_SOLD", reasonDetail: "", partyLetterRef: "",
        goodsDelivered: true, goodsMarketable: true, buyerItcClaimed: false, currentLocationNote: "", subsidyPosStatus: "" });
  const [redo, setRedo] = useState(false);
  const fixed = !!edit.entry?.blocker, checked = !!old && [old.compliance_status, old.custody_status].includes("VERIFIED");
  const requestId = edit.entry?.id, storedInvoice = old?.original_invoice_id as string | undefined;
  useEffect(() => {
    if (!requestId || !storedInvoice) return;
    let live = true;
    getReturnableLines(storedInvoice, requestId).then((l) => { if (live) setLines(l); }).catch((e) => toast.error(e instanceof Error ? e.message : "Could not load the invoice lines"));
    return () => { live = false; };
  }, [requestId, storedInvoice]);

  function pickInvoice(id: string) {
    setInvoiceId(id); setLines([]); setQ({});
    if (!id) return;
    start(async () => {
      try { setLines(await getReturnableLines(id)); } catch (e) { toast.error(e instanceof Error ? e.message : "Could not load the invoice lines"); }
    });
  }
  function save() {
    const picked = lines.filter((l) => Number(q[l.id]?.req || 0) > 0)
      .map((l) => ({ id: stored?.find((s) => s.original_line_id === l.id)?.id as string | undefined, originalLineId: l.id, requestedQty: Number(q[l.id].req), soldByBuyerQty: Number(q[l.id]?.sold || 0) }));
    const reasonCode = h.reasonCode as (typeof RETURN_REASONS)[number], change = edit.details();
    if (change === null) return;
    if (change) {
      start(async () => {
        const res = await correctReturnRequest({ ...h, reasonCode, redoChecks: redo, lines: picked }, change);
        if (!res.success) { toast.error(res.error); return; }
        correctedToast(res.requestNo); onDone();
      });
      return;
    }
    start(async () => {
      const res = await createReturnRequest({ invoiceId, ...h, reasonCode, lines: picked });
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`Return request ${res.requestNo} recorded. Next: compliance and goods checks.`);
      onDone();
    });
  }

  return (
    <div className="card p-5 space-y-4">
      <h2 className="text-sm font-semibold flex items-center gap-2"><Undo2 className="w-4 h-4" />{edit.entry ? "Correct return request" : "New return request"}</h2>
      <EditBanner edit={edit} effect="when goods, quantities, dates or answers change, both checks and the approval are done again" />
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
        <div className="text-xs text-ink-muted sm:col-span-2">Original (posted) invoice *
          <InvoicePicker initial={invoices} value={invoiceId} onChange={pickInvoice} disabled={!!old} heldLabel="Invoice of this request" />
        </div>
        <label className="text-xs text-ink-muted">Request date *
          <input type="date" disabled={fixed} className="form-input w-full" value={h.requestDate} onChange={(e) => setH({ ...h, requestDate: e.target.value })} />
        </label>
        <label className="text-xs text-ink-muted">Reason *
          <select disabled={fixed} className="form-input w-full" value={h.reasonCode} onChange={(e) => setH({ ...h, reasonCode: e.target.value })}>
            {RETURN_REASONS.map((r) => <option key={r} value={r}>{REASON_LABEL[r]}</option>)}
          </select>
        </label>
        <label className="text-xs text-ink-muted">Party&apos;s request letter ref *
          <input className="form-input w-full" maxLength={100} value={h.partyLetterRef} onChange={(e) => setH({ ...h, partyLetterRef: e.target.value })} />
        </label>
        <label className="text-xs text-ink-muted">PoS / subsidy status
          <input className="form-input w-full" maxLength={200} placeholder="e.g. not sold on PoS" value={h.subsidyPosStatus}
                 onChange={(e) => setH({ ...h, subsidyPosStatus: e.target.value })} />
        </label>
      </div>
      <label className="text-xs text-ink-muted block">Reason in detail * (at least 10 characters)
        <input className="form-input w-full" maxLength={1000} value={h.reasonDetail} onChange={(e) => setH({ ...h, reasonDetail: e.target.value })} />
      </label>
      <label className="text-xs text-ink-muted block">Where are the goods now?
        <input className="form-input w-full" maxLength={500} value={h.currentLocationNote} onChange={(e) => setH({ ...h, currentLocationNote: e.target.value })} />
      </label>
      <div className="flex flex-wrap gap-5 text-sm">
        <label className="flex items-center gap-2"><input type="checkbox" disabled={fixed} checked={h.goodsDelivered} onChange={(e) => setH({ ...h, goodsDelivered: e.target.checked })} />Goods were delivered to the buyer</label>
        <label className="flex items-center gap-2"><input type="checkbox" disabled={fixed} checked={h.goodsMarketable} onChange={(e) => setH({ ...h, goodsMarketable: e.target.checked })} />Goods are marketable</label>
        <label className="flex items-center gap-2"><input type="checkbox" disabled={fixed} checked={h.buyerItcClaimed} onChange={(e) => setH({ ...h, buyerItcClaimed: e.target.checked })} />Buyer has claimed GST input credit</label>
      </div>

      {lines.length > 0 && (
        <table className="data-table">
          <thead><tr><th>#</th><th>Product / batch</th><th className="text-right">Sold</th><th className="text-right">Credited</th>
            <th className="text-right">On open requests</th><th className="text-right">Open</th><th>Return qty</th><th>Of which buyer sold</th></tr></thead>
          <tbody>
            {lines.map((l) => (
              <tr key={l.id}>
                <td>{l.line_no}</td>
                <td>{l.product_name}{l.batch_number && <div className="font-mono text-xs text-ink-faint">{l.batch_number}</div>}</td>
                <td className="text-right">{qty(l.qty)} {l.unit_of_measure}</td>
                <td className="text-right">{qty(l.credited)}</td>
                <td className="text-right">{qty(l.on_open_requests)}</td>
                <td className="text-right font-medium">{qty(l.open)}</td>
                <td><input type="number" min={0} max={l.open} step="0.001" className="form-input w-24" disabled={fixed || l.open <= 0}
                           value={q[l.id]?.req ?? ""} onChange={(e) => setQ({ ...q, [l.id]: { req: e.target.value, sold: q[l.id]?.sold ?? "" } })} /></td>
                <td><input type="number" min={0} step="0.001" className="form-input w-24" disabled={fixed || l.open <= 0}
                           value={q[l.id]?.sold ?? ""} onChange={(e) => setQ({ ...q, [l.id]: { req: q[l.id]?.req ?? "", sold: e.target.value } })} /></td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {checked && !fixed && (
        <label className="flex items-start gap-2 text-sm"><input type="checkbox" className="mt-0.5" checked={redo} onChange={(e) => setRedo(e.target.checked)} />
          <span>A check was recorded wrongly: do the compliance check and the goods check again</span></label>
      )}
      <div className="flex gap-2">
        <button onClick={save} disabled={busy || !invoiceId || (!!old && lines.length === 0)} className="btn-primary disabled:opacity-50">{busy ? "Saving…" : edit.entry ? "Save correction" : "Record request"}</button>
        <button type="button" onClick={onClose} disabled={busy} className="btn border border-surface-border text-ink-muted">Close</button>
      </div>
    </div>
  );
}

/* ── compliance check ── */
function CompliancePanel({ row, busy, run, onClose }: { row: ReturnRegisterRow; busy: boolean; run: RunFn; onClose: () => void }) {
  const [f, setF] = useState({ ifmsStatus: "NOT_APPLICABLE" as (typeof IFMS_STATUSES)[number], ifmsRef: "", itcDeclarationRef: "", note: "" });
  return (
    <div className="p-3 space-y-3">
      <PanelHead title={`Compliance check · ${row.request_no}`} onClose={onClose} />
      <p className="text-xs text-ink-muted">
        Check the original sale on iFMS / PoS. If the buyer already acknowledged it, only the official correction process may change it:
        record the correction reference. {row.buyer_itc_claimed && <b>The buyer claimed GST input credit: record their ITC reversal declaration.</b>}
      </p>
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
        <label className="text-xs text-ink-muted">iFMS / PoS status of the sale *
          <select className="form-input w-full" value={f.ifmsStatus} onChange={(e) => setF({ ...f, ifmsStatus: e.target.value as (typeof IFMS_STATUSES)[number] })}>
            {IFMS_STATUSES.map((s) => <option key={s} value={s}>{label(s)}</option>)}
          </select>
        </label>
        <label className="text-xs text-ink-muted">iFMS correction reference
          <input className="form-input w-full" value={f.ifmsRef} onChange={(e) => setF({ ...f, ifmsRef: e.target.value })} />
        </label>
        <label className="text-xs text-ink-muted">Buyer ITC reversal declaration ref
          <input className="form-input w-full" value={f.itcDeclarationRef} onChange={(e) => setF({ ...f, itcDeclarationRef: e.target.value })} />
        </label>
      </div>
      <label className="text-xs text-ink-muted block">Note (required, 10+ characters, if the check fails)
        <input className="form-input w-full" value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
      </label>
      <div className="flex gap-2">
        <button disabled={busy} className="btn-primary disabled:opacity-50"
          onClick={() => run(() => verifyReturnCompliance({ requestId: row.request_id, passed: true, ...f }), `Compliance verified on ${row.request_no}.`, onClose)}>
          Compliance OK</button>
        <button disabled={busy} className="btn border border-surface-border text-danger-600"
          onClick={() => { if (confirm(`Fail compliance? This rejects ${row.request_no}.`))
            run(() => verifyReturnCompliance({ requestId: row.request_id, passed: false, note: f.note }), `${row.request_no} failed compliance and was rejected.`, onClose); }}>
          Fails compliance</button>
      </div>
    </div>
  );
}

/* ── goods / custody check ── */
function CustodyPanel({ row, locations, busy, run, onClose }: {
  row: ReturnRegisterRow; locations: { id: string; name: string; type: string }[]; busy: boolean; run: RunFn; onClose: () => void;
}) {
  const [detail, setDetail] = useState<ReturnRequestDetail | null>(null);
  const [f, setF] = useState({ actualStatus: "RETURNED_PHYSICALLY" as (typeof ACTUAL_STATUSES)[number], returnLocationId: "", note: "" });
  const [v, setV] = useState<Record<string, string>>({});
  useEffect(() => {
    let live = true;
    getReturnRequestDetail(row.request_id).then((d) => {
      if (!live || !d) return;
      setDetail(d);
      setV(Object.fromEntries(d.lines.map((l) => [l.id, String(l.requested_qty)])));
      if (!d.goods_delivered) setF((x) => ({ ...x, actualStatus: "NEVER_DISPATCHED" }));
    }).catch((e) => toast.error(e instanceof Error ? e.message : "Could not load the request"));
    return () => { live = false; };
  }, [row.request_id]);
  const goodsBack = GOODS_BACK_STATUSES.includes(f.actualStatus);
  const locs = detail && !detail.goods_marketable ? locations.filter((l) => ["DAMAGED", "QUARANTINE", "EXPIRED"].includes(l.type)) : locations;

  return (
    <div className="p-3 space-y-3">
      <PanelHead title={`Goods check · ${row.request_no}`} onClose={onClose} />
      {!detail ? <p className="text-xs text-ink-muted">Loading…</p> : (
        <>
          <p className="text-xs text-ink-muted">
            Record what actually happened, not what the paperwork says. Goods: {detail.goods_delivered ? "delivered" : "not delivered"},{" "}
            {detail.goods_marketable ? "marketable" : <b>not marketable (must go to a damaged / quarantine location)</b>}.
            {detail.current_location_note && <> Party says: {detail.current_location_note}.</>}
          </p>
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
            <label className="text-xs text-ink-muted">Actual status *
              <select className="form-input w-full" value={f.actualStatus} onChange={(e) => setF({ ...f, actualStatus: e.target.value as (typeof ACTUAL_STATUSES)[number] })}>
                {ACTUAL_STATUSES.map((s) => <option key={s} value={s}>{ACTUAL_LABEL[s]}</option>)}
              </select>
            </label>
            {goodsBack && (
              <label className="text-xs text-ink-muted">Goods are back at *
                <select className="form-input w-full" value={f.returnLocationId} onChange={(e) => setF({ ...f, returnLocationId: e.target.value })}>
                  <option value="">Choose…</option>
                  {locs.map((l) => <option key={l.id} value={l.id}>{l.name} ({label(l.type)})</option>)}
                </select>
              </label>
            )}
          </div>
          <table className="data-table">
            <thead><tr><th>Product / batch</th><th className="text-right">Requested</th><th className="text-right">Buyer sold</th><th>Verified qty</th></tr></thead>
            <tbody>
              {detail.lines.map((l) => (
                <tr key={l.id}>
                  <td>{l.products?.name}{l.batch_register && <div className="font-mono text-xs text-ink-faint">{l.batch_register.batch_number}</div>}</td>
                  <td className="text-right">{qty(l.requested_qty)}</td>
                  <td className="text-right">{qty(l.sold_by_buyer_qty)}</td>
                  <td><input type="number" min={0} max={l.requested_qty} step="0.001" className="form-input w-24" value={v[l.id] ?? ""}
                             onChange={(e) => setV({ ...v, [l.id]: e.target.value })} /></td>
                </tr>
              ))}
            </tbody>
          </table>
          <label className="text-xs text-ink-muted block">Note (required if no goods come back or the count differs)
            <input className="form-input w-full" value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
          </label>
          <button disabled={busy} className="btn-primary disabled:opacity-50"
            onClick={() => run(() => verifyReturnCustody({ requestId: row.request_id, ...f,
                                 lines: detail.lines.map((l) => ({ lineId: l.id, verifiedQty: Number(v[l.id] || 0) })) }),
                               `Goods verified on ${row.request_no}.`, onClose)}>
            Record goods check</button>
        </>
      )}
    </div>
  );
}

/* ── fresh invoice ── */
function ReinvoicePanel({ row, customers, busy, start, onClose }: {
  row: ReturnRegisterRow; customers: { id: string; name: string }[]; busy: boolean; start: StartFn; onClose: () => void;
}) {
  const [f, setF] = useState({ customerId: "", invoiceDate: todayIso(), saleType: "CREDIT" as "CASH" | "CREDIT" });
  function create() {
    start(async () => {
      const res = await createReinvoiceDraft({ requestId: row.request_id, ...f });
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`Draft fresh invoice ${res.invoiceNumber} created${res.sameBuyer ? " (same buyer: posting needs an admin override)" : ""}. Post it from this register.`);
      onClose();
    });
  }
  return (
    <div className="p-3 space-y-3">
      <PanelHead title={`Fresh invoice · ${row.request_no}`} onClose={onClose} />
      <p className="text-xs text-ink-muted">
        Creates a draft invoice for the goods that came back and are not yet re-invoiced: same product and batch, from the return
        location, at the current GST rate and the original price. It cannot be dated before the credit note ({row.credit_note_date ? formatDate(row.credit_note_date) : "—"}).
        Posting re-checks the buyer&apos;s licence and the stock. Re-invoicing {row.customer_name ?? "the original buyer"} needs an admin override.
      </p>
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
        <label className="text-xs text-ink-muted">Buyer *
          <select className="form-input w-full" value={f.customerId} onChange={(e) => setF({ ...f, customerId: e.target.value })}>
            <option value="">Choose…</option>
            {customers.map((c) => <option key={c.id} value={c.id}>{c.name}{c.id === row.customer_id ? " (original buyer)" : ""}</option>)}
          </select>
        </label>
        <label className="text-xs text-ink-muted">Invoice date *
          <input type="date" className="form-input w-full" value={f.invoiceDate} min={row.credit_note_date ?? undefined}
                 onChange={(e) => setF({ ...f, invoiceDate: e.target.value })} />
        </label>
        <label className="text-xs text-ink-muted">Sale type
          <select className="form-input w-full" value={f.saleType} onChange={(e) => setF({ ...f, saleType: e.target.value as "CASH" | "CREDIT" })}>
            <option value="CREDIT">Credit</option><option value="CASH">Cash</option>
          </select>
        </label>
      </div>
      <button disabled={busy || !f.customerId} onClick={create} className="btn-primary disabled:opacity-50">Create draft invoice</button>
    </div>
  );
}
