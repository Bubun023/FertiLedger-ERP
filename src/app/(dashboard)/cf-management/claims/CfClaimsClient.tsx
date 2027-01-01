"use client";

import { istToday } from "@/lib/ist";
import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { AlertOctagon, Download, Plus } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import { correctCfClaim, raiseCfClaim, updateCfClaim, type CfClaim, type CfLocation } from "@/actions/cf-dispatch";
import EntryActions from "@/components/entries/EntryActions";
import { useEntryEdit, correctedToast, EditBanner, EntryNote } from "@/components/entries/useEntryEdit";
import type { EntryRight } from "@/lib/entries";

const TYPES = ["SHORTAGE", "DAMAGE", "SHORTAGE_AND_DAMAGE", "HANDLING", "OTHER"] as const;
const STATUS_CLASS: Record<string, string> = {
  OPEN: "badge-warning", SUBMITTED: "badge-info", SETTLED: "badge-success", REJECTED: "badge-danger", WRITTEN_OFF: "badge", CANCELLED: "badge-gray",
};
const EMPTY = { locationId: "", againstPartyId: "", claimType: "SHORTAGE" as (typeof TYPES)[number], productId: "", qty: "", value: "", description: "", settled: "", reference: "", note: "" };
const label = (s: string) => s.replace(/_/g, " ").toLowerCase();

export default function CfClaimsClient({
  claims, locations, parties, products, right,
}: {
  claims: CfClaim[];
  locations: CfLocation[];
  parties: { id: string; name: string; party_type: string }[];
  products: { id: string; name: string }[];
  right: EntryRight;
}) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const [filter, setFilter] = useState<"OPEN" | "ALL">("OPEN");
  const [showForm, setShowForm] = useState(false);
  const [f, setF] = useState(EMPTY);
  const edit = useEntryEdit("cf_claims");
  const closed = !!edit.entry?.blocker, status = edit.entry?.status;      // only the outcome can still be corrected
  const reported = !!edit.entry && edit.entry.header.source !== "MANUAL";  // goods and quantity come from the agent's receipt

  function correct(c: CfClaim) {
    edit.open(c.id, ({ header: h }) => {
      setF({ locationId: h.location_id ?? "", againstPartyId: h.against_party_id ?? "", claimType: h.claim_type, productId: h.product_id ?? "", qty: String(h.qty), value: String(h.claim_value),
        description: h.description, settled: h.settled_amount === null ? "" : String(h.settled_amount), reference: h.settlement_ref ?? "", note: h.settlement_note ?? "" });
      setShowForm(true); window.scrollTo({ top: 0, behavior: "smooth" });
    });
  }
  function closeForm() { setShowForm(false); edit.close(); setF(EMPTY); }

  const shown = claims.filter((c) => filter === "ALL" || c.status === "OPEN" || c.status === "SUBMITTED");
  const openValue = claims.filter((c) => c.status === "OPEN" || c.status === "SUBMITTED").reduce((s, c) => s + Number(c.claim_value), 0);
  const settled = claims.filter((c) => c.status === "SETTLED").reduce((s, c) => s + Number(c.settled_amount ?? 0), 0);

  function raise() {
    const claim = { locationId: f.locationId, againstPartyId: f.againstPartyId, claimType: f.claimType, productId: f.productId, qty: Number(f.qty || 0), value: Number(f.value || 0), description: f.description };
    const change = edit.details();
    if (change === null) return;
    if (change) {
      start(async () => {
        const res = await correctCfClaim(closed ? { outcome: { settledAmount: f.settled === "" ? undefined : Number(f.settled), reference: f.reference, note: f.note } } : { claim }, change);
        if (!res.success) { toast.error(res.error); return; }
        correctedToast(res.claimNo); closeForm(); router.refresh();
      });
      return;
    }
    start(async () => {
      const res = await raiseCfClaim(claim);
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`Claim ${res.claimNo} raised.`);
      closeForm();
      router.refresh();
    });
  }

  function act(c: CfClaim, status: "SUBMITTED" | "SETTLED" | "REJECTED" | "WRITTEN_OFF") {
    let amount: number | undefined, reference: string | undefined, note: string | undefined;
    if (status === "SUBMITTED") {
      reference = window.prompt(`Claim ${c.claim_no}: claim letter / reference number sent to the party`) ?? undefined;
      if (!reference?.trim()) return;
    } else if (status === "SETTLED") {
      const a = window.prompt(`Claim ${c.claim_no} (${formatCurrency(c.claim_value)}): amount settled`, String(c.claim_value));
      if (a === null) return;
      amount = Number(a);
      if (Number.isNaN(amount) || amount < 0) { toast.error("Enter a valid amount"); return; }
      reference = window.prompt("Settlement reference (credit note / receipt number)") ?? undefined;
      if (!reference?.trim()) return;
      note = window.prompt("Note (optional)") ?? undefined;
    } else {
      note = window.prompt(`Why is claim ${c.claim_no} ${label(status)}? (at least 10 characters)`) ?? undefined;
      if (!note) return;
    }
    start(async () => {
      const res = await updateCfClaim({ claimId: c.id, status, amount, reference, note });
      if (!res.success) { toast.error(res.error); return; }
      toast.success(`Claim ${c.claim_no} ${label(status)}.`);
      router.refresh();
    });
  }

  function exportCsv() {
    downloadCsv(`cf-claims-${istToday()}.csv`,
      ["Claim no", "Date", "Type", "Location", "Against", "Product", "Batch", "Qty", "Claim value", "Status", "Reference", "Settled", "Description", "Note"],
      shown.map((c) => [c.claim_no, istToday(new Date(c.created_at)), c.claim_type, c.locations?.name, c.parties?.name, c.products?.name,
                        c.batch_register?.batch_number, c.qty, c.claim_value, c.status, c.settlement_ref, c.settled_amount,
                        c.description, c.settlement_note]));
  }

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Open claims</p>
          <p className="text-2xl font-bold mt-1">{claims.filter((c) => c.status === "OPEN" || c.status === "SUBMITTED").length}</p></div>
        <div className={cn("card p-4", openValue > 0 && "border-warning-500")}><p className="text-xs text-ink-muted uppercase">Value under claim</p>
          <p className="text-2xl font-bold mt-1">{formatCurrency(openValue)}</p></div>
        <div className="card p-4"><p className="text-xs text-ink-muted uppercase">Recovered (settled)</p>
          <p className="text-2xl font-bold mt-1 text-leaf-700">{formatCurrency(settled)}</p></div>
      </div>

      <div className="flex flex-wrap gap-2 items-center justify-between">
        <div className="flex gap-1">
          {(["OPEN", "ALL"] as const).map((s) => (
            <button key={s} onClick={() => setFilter(s)} className={cn("px-3 py-1.5 text-xs font-medium rounded-lg border",
              filter === s ? "bg-navy-950 text-white border-navy-950" : "border-surface-border text-ink-muted")}>
              {s === "OPEN" ? "Open / submitted" : "All"}
            </button>
          ))}
        </div>
        <div className="flex gap-2">
          <button onClick={exportCsv} className="btn border border-surface-border flex items-center gap-1 text-sm"><Download className="w-4 h-4" />CSV</button>
          <button onClick={() => (showForm ? closeForm() : setShowForm(true))} className="btn-primary flex items-center gap-1"><Plus className="w-4 h-4" />Raise claim</button>
        </div>
      </div>

      {showForm && (
        <div className="card p-5 space-y-3">
          <h2 className="text-sm font-semibold flex items-center gap-2"><AlertOctagon className="w-4 h-4" />{edit.entry ? "Correct claim" : "New claim"}</h2>
          <EditBanner edit={edit} effect="a claim books no money" />
          {reported && !closed && <p className="text-xs text-ink-muted">Type, location, product and quantity come from what the C&amp;F agent reported and stay as they are.</p>}
          <fieldset disabled={closed} className="grid grid-cols-1 sm:grid-cols-3 gap-3 disabled:opacity-60">
            <label className="text-xs text-ink-muted">C&amp;F location *
              <select disabled={reported} className="form-input w-full" value={f.locationId} onChange={(e) => setF({ ...f, locationId: e.target.value })}>
                <option value="">Choose…</option>
                {locations.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
              </select>
            </label>
            <label className="text-xs text-ink-muted">Against *
              <select className="form-input w-full" value={f.againstPartyId} onChange={(e) => setF({ ...f, againstPartyId: e.target.value })}>
                <option value="">Supplier / transporter / C&amp;F agent…</option>
                {parties.map((p) => <option key={p.id} value={p.id}>{p.name} ({p.party_type})</option>)}
              </select>
            </label>
            <label className="text-xs text-ink-muted">Type *
              <select disabled={reported} className="form-input w-full" value={f.claimType} onChange={(e) => setF({ ...f, claimType: e.target.value as (typeof TYPES)[number] })}>
                {TYPES.map((t) => <option key={t} value={t}>{label(t)}</option>)}
              </select>
            </label>
            <label className="text-xs text-ink-muted">Product (if goods)
              <select disabled={reported} className="form-input w-full" value={f.productId} onChange={(e) => setF({ ...f, productId: e.target.value })}>
                <option value="">—</option>
                {products.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
            <label className="text-xs text-ink-muted">Quantity
              <input type="number" min={0} step="0.001" disabled={reported} className="form-input w-full" value={f.qty} onChange={(e) => setF({ ...f, qty: e.target.value })} />
            </label>
            <label className="text-xs text-ink-muted">Claim value (₹)
              <input type="number" min={0} step="0.01" className="form-input w-full" value={f.value} onChange={(e) => setF({ ...f, value: e.target.value })} />
            </label>
          </fieldset>
          <label className="text-xs text-ink-muted block">Description * (at least 10 characters)
            <input disabled={closed} className="form-input w-full" maxLength={1000} value={f.description} onChange={(e) => setF({ ...f, description: e.target.value })} />
          </label>
          {closed && (
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
              {status === "SETTLED" && <label className="text-xs text-ink-muted">Amount settled (₹) *
                <input type="number" min={0} step="0.01" className="form-input w-full" value={f.settled} onChange={(e) => setF({ ...f, settled: e.target.value })} /></label>}
              <label className="text-xs text-ink-muted">Reference{status === "SETTLED" ? " *" : ""}
                <input className="form-input w-full" maxLength={100} value={f.reference} onChange={(e) => setF({ ...f, reference: e.target.value })} /></label>
              <label className="text-xs text-ink-muted">Note{status === "SETTLED" ? "" : " * (at least 10 characters)"}
                <input className="form-input w-full" maxLength={1000} value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></label>
            </div>
          )}
          <div className="flex gap-2">
            <button onClick={raise} disabled={busy} className="btn-primary disabled:opacity-50">{busy ? "Saving…" : edit.entry ? "Save correction" : "Raise claim"}</button>
            <button type="button" onClick={closeForm} disabled={busy} className="btn border border-surface-border text-ink-muted">Close</button>
          </div>
        </div>
      )}

      <div className="card overflow-x-auto">
        {shown.length === 0 ? <p className="p-10 text-center text-sm text-ink-muted">No claims.</p> : (
          <table className="data-table">
            <thead><tr>
              <th>Claim</th><th>Date</th><th>Type</th><th>Location</th><th>Against</th><th>Product / batch</th>
              <th className="text-right">Qty</th><th className="text-right">Value</th><th>Status</th><th>Reference</th><th>Description</th><th></th>
            </tr></thead>
            <tbody>
              {shown.map((c) => (
                <tr key={c.id}>
                  <td className="font-mono text-xs">{c.claim_no}<div className="text-ink-faint">{label(c.source)}</div></td>
                  <td>{formatDate(c.created_at)}</td>
                  <td className="text-xs">{label(c.claim_type)}</td>
                  <td>{c.locations?.name ?? "—"}</td>
                  <td>{c.parties?.name ?? "—"}</td>
                  <td className="text-xs">{c.products?.name ?? "—"}{c.batch_register && <div className="font-mono text-ink-faint">{c.batch_register.batch_number}</div>}</td>
                  <td className="text-right">{Number(c.qty) ? Number(c.qty).toLocaleString("en-IN") : "—"}</td>
                  <td className="text-right">{formatCurrency(c.claim_value)}</td>
                  <td><span className={cn("badge text-xs", STATUS_CLASS[c.status])}>{label(c.status)}</span>
                    {c.status === "SETTLED" && <div className="text-xs text-leaf-700">{formatCurrency(c.settled_amount ?? 0)}</div>}
                    <EntryNote row={c} /></td>
                  <td className="font-mono text-xs">{c.settlement_ref ?? "—"}</td>
                  <td className="text-xs text-ink-muted max-w-[260px]" title={c.settlement_note ?? ""}>{c.description}</td>
                  <td className="whitespace-nowrap">
                    <div className="flex items-center gap-1">
                    {(c.status === "OPEN" || c.status === "SUBMITTED") && (
                      <div className="flex gap-1">
                        {c.status === "OPEN" && <button disabled={busy} onClick={() => act(c, "SUBMITTED")} className="text-xs px-2 py-1 border rounded">Submit</button>}
                        <button disabled={busy} onClick={() => act(c, "SETTLED")} className="text-xs px-2 py-1 bg-leaf-700 text-white rounded">Settle</button>
                        <button disabled={busy} onClick={() => act(c, "REJECTED")} className="text-xs px-2 py-1 border rounded text-danger-600">Rejected</button>
                        <button disabled={busy} onClick={() => act(c, "WRITTEN_OFF")} className="text-xs px-2 py-1 border rounded">Write off</button>
                      </div>
                    )}
                    <EntryActions type="cf_claims" id={c.id} number={c.claim_no} status={c.status} right={right} onEdit={() => correct(c)} busy={edit.opening} />
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
