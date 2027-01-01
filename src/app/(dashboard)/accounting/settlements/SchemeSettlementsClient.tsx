"use client";

import { istToday } from "@/lib/ist";
import { useMemo, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Plus, X, BadgePercent, FileText } from "lucide-react";
import { cn, formatCurrency, formatDate } from "@/lib/utils";
import {
  saveCompanyScheme, setCompanySchemeStatus, previewSchemeEntitlement, createSchemeClaim, submitSchemeClaim,
  cancelSchemeClaim, acceptSchemeClaim, rejectSchemeClaim, recordSchemeSettlement, writeOffSchemeBalance, getSchemeSettlements,
} from "@/actions/company-schemes";
import type { CompanyScheme, SchemeClaim, SchemeSettlement, Option, AccountOption } from "@/actions/company-schemes";
import {
  SCHEME_TYPES, SCHEME_TYPE_LABEL, SCHEME_BASES, SCHEME_BASIS_LABEL, SETTLEMENT_MODES, SETTLEMENT_MODE_LABEL,
  CLAIM_STATUS_BADGE, schemeEntitlement, settlementSupplierDebit,
} from "@/lib/company-schemes";
import type { SchemeBasis, SchemeType, SettlementMode } from "@/lib/company-schemes";

const today = istToday;
const num = (s: string) => (s.trim() === "" ? 0 : Number(s));

type Props = {
  schemes: CompanyScheme[];
  claims: SchemeClaim[];
  options: { suppliers: Option[]; products: Option[]; accounts: AccountOption[] };
  rights: { canCreate: boolean; canPost: boolean; isAdmin: boolean };
};

type SchemeForm = {
  id: string; supplierId: string; schemeCode: string; name: string; schemeType: SchemeType; basis: SchemeBasis;
  rate: string; fixedAmount: string; periodFrom: string; periodTo: string; claimBy: string; notes: string; productIds: string[];
};
const emptyScheme = (): SchemeForm => ({
  id: "", supplierId: "", schemeCode: "", name: "", schemeType: "REBATE", basis: "PER_UNIT", rate: "", fixedAmount: "",
  periodFrom: today().slice(0, 8) + "01", periodTo: today(), claimBy: "", notes: "", productIds: [],
});

function basisText(s: { basis: SchemeBasis; rate: number; fixed_amount: number }) {
  if (s.basis === "PER_UNIT") return `${formatCurrency(s.rate)} / unit`;
  if (s.basis === "PERCENT_OF_VALUE") return `${s.rate}% of value`;
  return `${formatCurrency(s.fixed_amount)} fixed`;
}

export default function SchemeSettlementsClient({ schemes, claims, options, rights }: Props) {
  const router = useRouter();
  const [pending, start] = useTransition();
  const [tab, setTab] = useState<"claims" | "schemes">("claims");
  const [statusFilter, setStatusFilter] = useState("OPEN");

  // scheme editor
  const [sf, setSf] = useState<SchemeForm | null>(null);
  // new claim
  const [nc, setNc] = useState<{ schemeId: string; from: string; to: string; date: string; amount: string; remarks: string } | null>(null);
  const [preview, setPreview] = useState<{ qty: number; value: number; invoices: number; amount: number } | null>(null);
  // claim drawer
  const [open, setOpen] = useState<SchemeClaim | null>(null);
  const [settlements, setSettlements] = useState<SchemeSettlement[] | null>(null);
  const [mode, setMode] = useState<"" | "submit" | "accept" | "reject" | "settle" | "writeoff">("");
  const [ref, setRef] = useState("");
  const [acc, setAcc] = useState({ amount: "", date: today(), ref: "" });
  const [reason, setReason] = useState("");
  const [st, setSt] = useState({ mode: "CREDIT_NOTE" as SettlementMode, date: today(), amount: "", cgst: "", sgst: "", igst: "", ref: "", account: "" });

  const totals = useMemo(() => {
    const live = claims.filter((c) => !["REJECTED", "CANCELLED"].includes(c.status));
    return {
      awaiting: live.filter((c) => ["DRAFT", "SUBMITTED"].includes(c.status)).reduce((s, c) => s + Number(c.claimed_amount), 0),
      outstanding: live.reduce((s, c) => s + Number(c.outstanding_amount), 0),
      settled: live.reduce((s, c) => s + Number(c.settled_amount), 0),
      shortfall: live.reduce((s, c) => s + Number(c.short_accepted) * (c.accepted_date ? 1 : 0) + Number(c.written_off_amount), 0),
    };
  }, [claims]);

  const shownClaims = claims.filter((c) =>
    statusFilter === "ALL" ? true
      : statusFilter === "OPEN" ? ["DRAFT", "SUBMITTED", "ACCEPTED", "PARTLY_SETTLED"].includes(c.status)
      : c.status === statusFilter);
  const activeSchemes = schemes.filter((s) => s.status === "ACTIVE");
  const overdue = (s: CompanyScheme) => s.status === "ACTIVE" && s.claim_by && s.claim_by < today()
    && !claims.some((c) => c.scheme_id === s.id && !["REJECTED", "CANCELLED"].includes(c.status));

  function done(msg: string) {
    toast.success(msg); setSf(null); setNc(null); setPreview(null); setOpen(null); setMode(""); router.refresh();
  }
  const err = (m?: string) => { toast.error(m ?? "Something went wrong"); };

  // ── scheme ──
  const saveScheme = () => sf && start(async () => {
    const r = await saveCompanyScheme({
      id: sf.id, supplierId: sf.supplierId, schemeCode: sf.schemeCode, name: sf.name, schemeType: sf.schemeType, basis: sf.basis,
      rate: num(sf.rate), fixedAmount: num(sf.fixedAmount), periodFrom: sf.periodFrom, periodTo: sf.periodTo,
      claimBy: sf.claimBy, notes: sf.notes, productIds: sf.productIds,
    });
    if (r.success) done(sf.id ? "Scheme updated." : "Scheme created."); else err(r.error);
  });
  const toggleScheme = (s: CompanyScheme) => start(async () => {
    const r = await setCompanySchemeStatus(s.id, s.status === "ACTIVE" ? "CLOSED" : "ACTIVE");
    if (r.success) done(`${s.scheme_code} ${s.status === "ACTIVE" ? "closed" : "reopened"}.`); else err(r.error);
  });
  const editScheme = (s: CompanyScheme) => setSf({
    id: s.id, supplierId: s.supplier_id, schemeCode: s.scheme_code, name: s.name, schemeType: s.scheme_type, basis: s.basis,
    rate: s.basis === "FIXED" ? "" : String(s.rate), fixedAmount: s.basis === "FIXED" ? String(s.fixed_amount) : "",
    periodFrom: s.period_from, periodTo: s.period_to, claimBy: s.claim_by ?? "", notes: s.notes ?? "", productIds: s.product_ids,
  });

  // ── claim ──
  const newClaim = (s?: CompanyScheme) => {
    const sch = s ?? activeSchemes[0];
    setPreview(null);
    setNc({ schemeId: sch?.id ?? "", from: sch?.period_from ?? today(), to: sch ? (sch.period_to < today() ? sch.period_to : today()) : today(),
            date: today(), amount: "", remarks: "" });
  };
  const runPreview = () => nc && start(async () => {
    const r = await previewSchemeEntitlement(nc.schemeId, nc.from, nc.to);
    if (!r.success) return err(r.error);
    setPreview(r); setNc({ ...nc, amount: r.amount ? r.amount.toFixed(2) : "" });
  });
  const createClaim = () => nc && start(async () => {
    const r = await createSchemeClaim({
      schemeId: nc.schemeId, periodFrom: nc.from, periodTo: nc.to, claimDate: nc.date,
      claimedAmount: nc.amount.trim() ? Number(nc.amount) : undefined, remarks: nc.remarks,
    });
    if (r.success) done(`Claim ${r.claimNo} drafted for ${formatCurrency(r.amount)}.`); else err(r.error);
  });

  async function openClaim(c: SchemeClaim) {
    setOpen(c); setMode(""); setSettlements(null); setRef(c.company_ref ?? ""); setReason("");
    setAcc({ amount: String(Number(c.claimed_amount)), date: today(), ref: c.company_ref ?? "" });
    setSt({ mode: "CREDIT_NOTE", date: today(), amount: String(Number(c.outstanding_amount) || ""), cgst: "", sgst: "", igst: "", ref: "", account: "" });
    try { setSettlements(await getSchemeSettlements(c.id)); } catch (e) { err(e instanceof Error ? e.message : "Could not load settlements"); }
  }
  const act = (fn: () => Promise<{ success: boolean; error?: string }>, msg: string) => start(async () => {
    const r = await fn();
    if (r.success) done(msg); else err(r.error);
  });

  const canSettle = open && ["ACCEPTED", "PARTLY_SETTLED"].includes(open.status);
  const scheme = nc ? schemes.find((s) => s.id === nc.schemeId) : undefined;
  const stDebit = settlementSupplierDebit(st.mode, num(st.amount), num(st.cgst), num(st.sgst), num(st.igst));

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <div className="stat-card"><p className="stat-label">Claimed, not yet accepted</p><p className="stat-value">{formatCurrency(totals.awaiting)}</p>
          <p className="stat-sub">Not in the books until accepted</p></div>
        <div className="stat-card"><p className="stat-label">Accepted, still due</p><p className="stat-value">{formatCurrency(totals.outstanding)}</p>
          <p className="stat-sub">Should equal account 1045</p></div>
        <div className="stat-card"><p className="stat-label">Settled so far</p><p className="stat-value">{formatCurrency(totals.settled)}</p></div>
        <div className="stat-card"><p className="stat-label">Short-accepted / written off</p><p className="stat-value">{formatCurrency(totals.shortfall)}</p></div>
      </div>

      <div className="card">
        <div className="p-4 flex flex-wrap items-center justify-between gap-3 border-b border-surface-border">
          <div className="flex gap-1">
            {(["claims", "schemes"] as const).map((t) => (
              <button key={t} onClick={() => setTab(t)} className={cn("btn-sm", tab === t ? "btn-primary" : "btn-ghost")}>
                {t === "claims" ? `Claims (${claims.length})` : `Schemes (${schemes.length})`}</button>))}
          </div>
          <div className="flex items-center gap-2">
            {tab === "claims" && (
              <select className="form-input text-sm" value={statusFilter} onChange={(e) => setStatusFilter(e.target.value)} aria-label="Status filter">
                <option value="OPEN">Open</option><option value="ALL">All</option>
                {["DRAFT", "SUBMITTED", "ACCEPTED", "PARTLY_SETTLED", "SETTLED", "CLOSED", "REJECTED", "CANCELLED"].map((s) =>
                  <option key={s} value={s}>{s.replace(/_/g, " ")}</option>)}
              </select>)}
            {rights.canCreate && tab === "claims" && (
              <button onClick={() => newClaim()} className="btn-primary flex items-center gap-2" disabled={activeSchemes.length === 0}
                title={activeSchemes.length === 0 ? "Set up a scheme first" : undefined}><Plus className="w-4 h-4" />New claim</button>)}
            {rights.canCreate && tab === "schemes" && (
              <button onClick={() => setSf(emptyScheme())} className="btn-primary flex items-center gap-2"><Plus className="w-4 h-4" />New scheme</button>)}
          </div>
        </div>

        <div className="overflow-x-auto">
          {tab === "claims" ? (shownClaims.length === 0 ? (
            <div className="p-12 text-center"><BadgePercent className="w-8 h-8 text-ink-faint mx-auto mb-3" strokeWidth={1.5} />
              <p className="text-ink-muted font-medium">No claims here</p>
              <p className="text-sm text-ink-faint mt-1">Set up the company&apos;s scheme, then draft a claim: the entitlement is worked out from your posted purchase invoices.</p></div>
          ) : (
            <table className="data-table">
              <thead><tr><th>Claim</th><th>Scheme</th><th>Supplier</th><th>Period</th><th className="text-right">Claimed</th>
                <th className="text-right">Accepted</th><th className="text-right">Settled</th><th className="text-right">Due</th><th>Status</th><th></th></tr></thead>
              <tbody>
                {shownClaims.map((c) => (
                  <tr key={c.id}>
                    <td><div className="font-mono text-sm text-leaf-700">{c.claim_no}</div><div className="text-xs text-ink-faint">{c.company_ref ?? ""}</div></td>
                    <td className="text-sm"><div>{c.scheme_code}</div><div className="text-xs text-ink-faint">{SCHEME_TYPE_LABEL[c.scheme_type]}</div></td>
                    <td className="text-sm">{c.supplier_name}</td>
                    <td className="text-sm whitespace-nowrap">{formatDate(c.period_from)} – {formatDate(c.period_to)}</td>
                    <td className="text-right font-mono text-sm">{formatCurrency(Number(c.claimed_amount))}</td>
                    <td className="text-right font-mono text-sm">{c.accepted_date ? formatCurrency(Number(c.accepted_amount)) : "—"}</td>
                    <td className="text-right font-mono text-sm text-leaf-700">{formatCurrency(Number(c.settled_amount))}</td>
                    <td className={cn("text-right font-mono text-sm", Number(c.outstanding_amount) > 0 && "text-danger-600")}>{formatCurrency(Number(c.outstanding_amount))}</td>
                    <td><span className={cn("badge text-2xs", CLAIM_STATUS_BADGE[c.status])}>{c.status.replace(/_/g, " ")}</span>
                      {c.days_pending !== null && c.days_pending > 30 && <div className="text-2xs text-warning-600 mt-0.5">{c.days_pending} days with company</div>}</td>
                    <td className="text-right"><button onClick={() => openClaim(c)} className="btn-ghost text-xs">Open</button></td>
                  </tr>))}
              </tbody>
            </table>
          )) : (schemes.length === 0 ? (
            <div className="p-12 text-center"><FileText className="w-8 h-8 text-ink-faint mx-auto mb-3" strokeWidth={1.5} />
              <p className="text-ink-muted font-medium">No schemes yet</p>
              <p className="text-sm text-ink-faint mt-1">Record each scheme circular from the company: supplier, basis, rate, period and products.</p></div>
          ) : (
            <table className="data-table">
              <thead><tr><th>Code</th><th>Scheme</th><th>Supplier</th><th>Basis</th><th>Period</th><th>Claim by</th><th>Products</th><th>Status</th><th></th></tr></thead>
              <tbody>
                {schemes.map((s) => (
                  <tr key={s.id}>
                    <td className="font-mono text-sm">{s.scheme_code}</td>
                    <td className="text-sm"><div>{s.name}</div><div className="text-xs text-ink-faint">{SCHEME_TYPE_LABEL[s.scheme_type]}</div></td>
                    <td className="text-sm">{s.supplier_name}</td>
                    <td className="text-sm">{basisText(s)}</td>
                    <td className="text-sm whitespace-nowrap">{formatDate(s.period_from)} – {formatDate(s.period_to)}</td>
                    <td className={cn("text-sm", overdue(s) && "text-danger-600 font-medium")}>{s.claim_by ? formatDate(s.claim_by) : "—"}{overdue(s) ? " (no claim!)" : ""}</td>
                    <td className="text-sm">{s.product_ids.length === 0 ? "All" : s.product_ids.length}</td>
                    <td><span className={cn("badge text-2xs", s.status === "ACTIVE" ? "badge-success" : "badge-gray")}>{s.status}</span></td>
                    <td className="text-right whitespace-nowrap">
                      {rights.canCreate && <>
                        {s.status === "ACTIVE" && <button onClick={() => { setTab("claims"); newClaim(s); }} className="btn-ghost text-xs">Claim</button>}
                        <button onClick={() => editScheme(s)} className="btn-ghost text-xs">Edit</button>
                        <button onClick={() => toggleScheme(s)} disabled={pending} className="btn-ghost text-xs">{s.status === "ACTIVE" ? "Close" : "Reopen"}</button></>}
                    </td>
                  </tr>))}
              </tbody>
            </table>
          ))}
        </div>
      </div>

      {/* ── scheme editor ── */}
      {sf && (
        <>
          <div className="fixed inset-0 bg-black/50 z-40" onClick={() => setSf(null)} aria-hidden />
          <div className="fixed right-0 top-0 h-full w-full max-w-xl bg-white z-50 shadow-xl p-6 overflow-y-auto space-y-3">
            <div className="flex items-center justify-between"><h2 className="text-lg font-semibold">{sf.id ? "Edit scheme" : "New company scheme"}</h2>
              <button onClick={() => setSf(null)} className="p-1.5 hover:bg-surface-border rounded-lg" aria-label="Close"><X className="w-5 h-5" /></button></div>
            <label className="text-xs text-ink-muted block">Supplier company *
              <select className="form-input w-full" value={sf.supplierId} onChange={(e) => setSf({ ...sf, supplierId: e.target.value })}>
                <option value="">Choose…</option>{options.suppliers.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
            <div className="grid grid-cols-3 gap-3">
              <label className="text-xs text-ink-muted">Code *<input className="form-input w-full" value={sf.schemeCode} onChange={(e) => setSf({ ...sf, schemeCode: e.target.value })} /></label>
              <label className="text-xs text-ink-muted col-span-2">Name / circular *<input className="form-input w-full" value={sf.name} onChange={(e) => setSf({ ...sf, name: e.target.value })} /></label>
            </div>
            <div className="grid grid-cols-2 gap-3">
              <label className="text-xs text-ink-muted">Type *<select className="form-input w-full" value={sf.schemeType} onChange={(e) => setSf({ ...sf, schemeType: e.target.value as SchemeType })}>
                {SCHEME_TYPES.map((t) => <option key={t} value={t}>{SCHEME_TYPE_LABEL[t]}</option>)}</select></label>
              <label className="text-xs text-ink-muted">Basis *<select className="form-input w-full" value={sf.basis} onChange={(e) => setSf({ ...sf, basis: e.target.value as SchemeBasis })}>
                {SCHEME_BASES.map((b) => <option key={b} value={b}>{SCHEME_BASIS_LABEL[b]}</option>)}</select></label>
            </div>
            {sf.basis === "FIXED"
              ? <label className="text-xs text-ink-muted block">Fixed amount (Rs) *<input type="number" step="0.01" min="0" className="form-input w-full" value={sf.fixedAmount} onChange={(e) => setSf({ ...sf, fixedAmount: e.target.value })} /></label>
              : <label className="text-xs text-ink-muted block">{sf.basis === "PER_UNIT" ? "Rate per unit (Rs) *" : "Rate (% of taxable purchase value) *"}
                  <input type="number" step="0.0001" min="0" className="form-input w-full" value={sf.rate} onChange={(e) => setSf({ ...sf, rate: e.target.value })} /></label>}
            <div className="grid grid-cols-3 gap-3">
              <label className="text-xs text-ink-muted">From *<input type="date" className="form-input w-full" value={sf.periodFrom} onChange={(e) => setSf({ ...sf, periodFrom: e.target.value })} /></label>
              <label className="text-xs text-ink-muted">To *<input type="date" className="form-input w-full" value={sf.periodTo} onChange={(e) => setSf({ ...sf, periodTo: e.target.value })} /></label>
              <label className="text-xs text-ink-muted">Claim by<input type="date" className="form-input w-full" value={sf.claimBy} onChange={(e) => setSf({ ...sf, claimBy: e.target.value })} /></label>
            </div>
            <div className="text-xs text-ink-muted">Products covered <span className="text-ink-faint">(none ticked = every product bought from this supplier)</span>
              <div className="mt-1 max-h-48 overflow-y-auto border border-surface-border rounded-lg p-2 grid grid-cols-2 gap-1">
                {options.products.map((p) => (
                  <label key={p.id} className="flex items-center gap-2 text-sm text-ink">
                    <input type="checkbox" checked={sf.productIds.includes(p.id)}
                      onChange={(e) => setSf({ ...sf, productIds: e.target.checked ? [...sf.productIds, p.id] : sf.productIds.filter((x) => x !== p.id) })} />
                    {p.name}</label>))}
              </div></div>
            <label className="text-xs text-ink-muted block">Notes<textarea rows={2} className="form-input w-full" value={sf.notes} onChange={(e) => setSf({ ...sf, notes: e.target.value })} /></label>
            <p className="text-xs text-ink-faint">Once a claim has been submitted, the supplier, basis, rate and period are locked.</p>
            <div className="flex justify-end gap-2 pt-2"><button onClick={() => setSf(null)} className="btn-ghost">Cancel</button>
              <button onClick={saveScheme} disabled={pending} className="btn-primary disabled:opacity-50">{pending ? "Saving…" : "Save scheme"}</button></div>
          </div>
        </>
      )}

      {/* ── new claim ── */}
      {nc && (
        <>
          <div className="fixed inset-0 bg-black/50 z-40" onClick={() => setNc(null)} aria-hidden />
          <div className="fixed z-50 left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2 w-full max-w-lg bg-white rounded-xl shadow-xl p-6 space-y-3">
            <div className="flex items-center justify-between"><h2 className="text-lg font-semibold">New scheme claim</h2>
              <button onClick={() => setNc(null)} className="p-1.5 hover:bg-surface-border rounded-lg" aria-label="Close"><X className="w-5 h-5" /></button></div>
            <label className="text-xs text-ink-muted block">Scheme *
              <select className="form-input w-full" value={nc.schemeId} onChange={(e) => { setPreview(null); setNc({ ...nc, schemeId: e.target.value, amount: "" }); }}>
                {activeSchemes.map((s) => <option key={s.id} value={s.id}>{s.scheme_code} — {s.name} ({s.supplier_name})</option>)}</select></label>
            {scheme && <p className="text-xs text-ink-faint">{basisText(scheme)} · scheme period {formatDate(scheme.period_from)} – {formatDate(scheme.period_to)}</p>}
            <div className="grid grid-cols-3 gap-3">
              <label className="text-xs text-ink-muted">Period from *<input type="date" className="form-input w-full" value={nc.from} onChange={(e) => { setPreview(null); setNc({ ...nc, from: e.target.value }); }} /></label>
              <label className="text-xs text-ink-muted">Period to *<input type="date" className="form-input w-full" value={nc.to} onChange={(e) => { setPreview(null); setNc({ ...nc, to: e.target.value }); }} /></label>
              <label className="text-xs text-ink-muted">Claim date *<input type="date" max={today()} className="form-input w-full" value={nc.date} onChange={(e) => setNc({ ...nc, date: e.target.value })} /></label>
            </div>
            <button onClick={runPreview} disabled={pending || !nc.schemeId} className="btn-secondary btn-sm">Work out entitlement</button>
            {preview && scheme && (
              <div className="text-sm bg-surface-subtle rounded-lg p-3 space-y-0.5">
                <div>{preview.invoices} posted purchase invoice(s), net of returns: <span className="font-mono">{preview.qty}</span> units, <span className="font-mono">{formatCurrency(preview.value)}</span> taxable</div>
                <div className="font-medium">Entitlement: {formatCurrency(schemeEntitlement(scheme.basis, scheme.rate, scheme.fixed_amount, preview.qty, preview.value))}</div>
              </div>)}
            <div className="grid grid-cols-2 gap-3">
              <label className="text-xs text-ink-muted">Amount to claim<input type="number" step="0.01" min="0" className="form-input w-full" placeholder="= entitlement"
                value={nc.amount} onChange={(e) => setNc({ ...nc, amount: e.target.value })} /></label>
              <label className="text-xs text-ink-muted">Remarks{preview && nc.amount && Number(nc.amount) !== preview.amount ? " * (differs)" : ""}
                <input className="form-input w-full" value={nc.remarks} onChange={(e) => setNc({ ...nc, remarks: e.target.value })} /></label>
            </div>
            <p className="text-xs text-ink-faint">A claim is only a register entry: nothing is booked until the company accepts it.</p>
            <div className="flex justify-end gap-2 pt-2"><button onClick={() => setNc(null)} className="btn-ghost">Cancel</button>
              <button onClick={createClaim} disabled={pending || !nc.schemeId} className="btn-primary disabled:opacity-50">{pending ? "Saving…" : "Draft claim"}</button></div>
          </div>
        </>
      )}

      {/* ── claim drawer ── */}
      {open && (
        <>
          <div className="fixed inset-0 bg-black/50 z-40" onClick={() => setOpen(null)} aria-hidden />
          <div className="fixed right-0 top-0 h-full w-full max-w-3xl bg-white z-50 shadow-xl p-6 overflow-y-auto space-y-5">
            <div className="flex items-start justify-between">
              <div><h2 className="text-lg font-semibold">{open.claim_no} <span className={cn("badge text-2xs align-middle", CLAIM_STATUS_BADGE[open.status])}>{open.status.replace(/_/g, " ")}</span></h2>
                <p className="text-sm text-ink-muted">{open.scheme_code} — {open.scheme_name} · {open.supplier_name} · {formatDate(open.period_from)} – {formatDate(open.period_to)}
                  {open.company_ref ? ` · Ref ${open.company_ref}` : ""}</p></div>
              <button onClick={() => setOpen(null)} className="p-1.5 hover:bg-surface-border rounded-lg" aria-label="Close"><X className="w-5 h-5" /></button>
            </div>
            <div className="grid grid-cols-4 gap-3 text-sm">
              <div className="stat-card"><p className="stat-label">Claimed</p><p className="stat-value text-lg">{formatCurrency(Number(open.claimed_amount))}</p>
                <p className="stat-sub">Computed {formatCurrency(Number(open.computed_amount))}</p></div>
              <div className="stat-card"><p className="stat-label">Accepted</p><p className="stat-value text-lg">{open.accepted_date ? formatCurrency(Number(open.accepted_amount)) : "—"}</p>
                {open.accepted_date && <p className="stat-sub">{formatDate(open.accepted_date)}</p>}</div>
              <div className="stat-card"><p className="stat-label">Settled</p><p className="stat-value text-lg">{formatCurrency(Number(open.settled_amount))}</p></div>
              <div className="stat-card"><p className="stat-label">Due</p><p className="stat-value text-lg">{formatCurrency(Number(open.outstanding_amount))}</p>
                {Number(open.written_off_amount) > 0 && <p className="stat-sub">Written off {formatCurrency(Number(open.written_off_amount))}</p>}</div>
            </div>
            <p className="text-xs text-ink-faint">Basis: {open.invoice_count} invoice(s), {Number(open.basis_qty)} units, {formatCurrency(Number(open.basis_value))} taxable (net of returns){open.remarks ? ` · ${open.remarks}` : ""}</p>
            {open.rejection_reason && <p className="text-sm text-danger-600">Rejected: {open.rejection_reason}</p>}
            {open.write_off_reason && <p className="text-sm text-ink-muted">Write-off: {open.write_off_reason}</p>}

            <div className="flex flex-wrap gap-2">
              {open.status === "DRAFT" && rights.canCreate && <>
                <button onClick={() => setMode("submit")} className="btn-primary">Submit to company</button>
                <button onClick={() => act(() => cancelSchemeClaim(open.id), `${open.claim_no} cancelled.`)} disabled={pending} className="btn-ghost text-danger-600">Cancel draft</button></>}
              {open.status === "SUBMITTED" && rights.canPost && <>
                <button onClick={() => setMode("accept")} className="btn-primary">Company accepted</button>
                <button onClick={() => setMode("reject")} className="btn-ghost text-danger-600">Company rejected</button></>}
              {canSettle && rights.canPost && <button onClick={() => setMode("settle")} className="btn-primary">Record credit note / payment</button>}
              {canSettle && rights.isAdmin && <button onClick={() => setMode("writeoff")} className="btn-ghost text-danger-600">Write off balance</button>}
            </div>

            {mode === "submit" && (
              <div className="border border-surface-border rounded-lg p-4 space-y-3 bg-surface-subtle">
                <label className="text-xs text-ink-muted block">Claim letter / portal reference<input className="form-input w-full" value={ref} onChange={(e) => setRef(e.target.value)} /></label>
                <button onClick={() => act(() => submitSchemeClaim(open.id, ref), `${open.claim_no} submitted.`)} disabled={pending} className="btn-primary disabled:opacity-50">Confirm submission</button>
              </div>)}

            {mode === "accept" && (
              <div className="border border-surface-border rounded-lg p-4 space-y-3 bg-surface-subtle">
                <div className="grid grid-cols-3 gap-3">
                  <label className="text-xs text-ink-muted">Accepted amount *<input type="number" step="0.01" min="0" className="form-input w-full" value={acc.amount} onChange={(e) => setAcc({ ...acc, amount: e.target.value })} /></label>
                  <label className="text-xs text-ink-muted">Date *<input type="date" max={today()} className="form-input w-full" value={acc.date} onChange={(e) => setAcc({ ...acc, date: e.target.value })} /></label>
                  <label className="text-xs text-ink-muted">Company reference *<input className="form-input w-full" value={acc.ref} onChange={(e) => setAcc({ ...acc, ref: e.target.value })} /></label>
                </div>
                <p className="text-xs text-ink-faint">Books Scheme &amp; Incentive Receivable (1045, against the supplier) / Scheme &amp; Incentive Income (3025). Accept less than claimed if the company cut the claim.</p>
                <button onClick={() => act(() => acceptSchemeClaim({ claimId: open.id, amount: Number(acc.amount), date: acc.date, companyRef: acc.ref }), "Acceptance posted to the books.")}
                  disabled={pending || !Number(acc.amount)} className="btn-primary disabled:opacity-50">Post acceptance</button>
              </div>)}

            {mode === "reject" && (
              <div className="border border-surface-border rounded-lg p-4 space-y-3 bg-surface-subtle">
                <label className="text-xs text-ink-muted block">Reason given by the company *<textarea rows={2} className="form-input w-full" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
                <p className="text-xs text-ink-faint">Nothing was booked, so nothing is reversed. The period becomes free for a fresh claim.</p>
                <button onClick={() => act(() => rejectSchemeClaim(open.id, reason), `${open.claim_no} marked rejected.`)} disabled={pending || !reason.trim()} className="btn-primary disabled:opacity-50">Confirm rejection</button>
              </div>)}

            {mode === "settle" && (
              <div className="border border-surface-border rounded-lg p-4 space-y-3 bg-surface-subtle">
                <div className="grid grid-cols-3 gap-3">
                  <label className="text-xs text-ink-muted">How *<select className="form-input w-full" value={st.mode} onChange={(e) => setSt({ ...st, mode: e.target.value as SettlementMode })}>
                    {SETTLEMENT_MODES.map((m) => <option key={m} value={m}>{SETTLEMENT_MODE_LABEL[m]}</option>)}</select></label>
                  <label className="text-xs text-ink-muted">Date *<input type="date" max={today()} className="form-input w-full" value={st.date} onChange={(e) => setSt({ ...st, date: e.target.value })} /></label>
                  <label className="text-xs text-ink-muted">{st.mode === "GST_CREDIT_NOTE" ? "Taxable value *" : "Amount *"}
                    <input type="number" step="0.01" min="0" className="form-input w-full" value={st.amount} onChange={(e) => setSt({ ...st, amount: e.target.value })} /></label>
                </div>
                {st.mode === "GST_CREDIT_NOTE" && (
                  <div className="grid grid-cols-3 gap-3">
                    <label className="text-xs text-ink-muted">CGST<input type="number" step="0.01" min="0" className="form-input w-full" value={st.cgst} onChange={(e) => setSt({ ...st, cgst: e.target.value })} /></label>
                    <label className="text-xs text-ink-muted">SGST<input type="number" step="0.01" min="0" className="form-input w-full" value={st.sgst} onChange={(e) => setSt({ ...st, sgst: e.target.value })} /></label>
                    <label className="text-xs text-ink-muted">IGST<input type="number" step="0.01" min="0" className="form-input w-full" value={st.igst} onChange={(e) => setSt({ ...st, igst: e.target.value })} /></label>
                  </div>)}
                <div className="grid grid-cols-2 gap-3">
                  <label className="text-xs text-ink-muted">{st.mode === "BANK_RECEIPT" ? "UTR / reference" : "Credit note no. *"}
                    <input className="form-input w-full" value={st.ref} onChange={(e) => setSt({ ...st, ref: e.target.value })} /></label>
                  {st.mode === "BANK_RECEIPT" && (
                    <label className="text-xs text-ink-muted">Received into<select className="form-input w-full" value={st.account} onChange={(e) => setSt({ ...st, account: e.target.value })}>
                      <option value="">Bank account (default)</option>{options.accounts.map((a) => <option key={a.id} value={a.id}>{a.account_code} — {a.account_name}</option>)}</select></label>)}
                </div>
                <p className="text-xs text-ink-faint">
                  {st.mode === "BANK_RECEIPT" ? "Posts Bank (debit) / Scheme Receivable (credit)."
                    : st.mode === "CREDIT_NOTE" ? `Reduces what you owe the supplier by ${formatCurrency(stDebit)} (Creditors debit / Scheme Receivable credit).`
                    : `Reduces what you owe the supplier by ${formatCurrency(stDebit)} and reverses ${formatCurrency(stDebit - num(st.amount))} input tax credit.`}
                </p>
                <button onClick={() => act(() => recordSchemeSettlement({ claimId: open.id, mode: st.mode, date: st.date, amount: Number(st.amount),
                  cgst: num(st.cgst), sgst: num(st.sgst), igst: num(st.igst), documentRef: st.ref, accountId: st.account }), "Settlement posted to the books.")}
                  disabled={pending || !Number(st.amount)} className="btn-primary disabled:opacity-50">Post settlement</button>
              </div>)}

            {mode === "writeoff" && (
              <div className="border border-surface-border rounded-lg p-4 space-y-3 bg-surface-subtle">
                <label className="text-xs text-ink-muted block">Why will the company not pay the remaining {formatCurrency(Number(open.outstanding_amount))}? *
                  <textarea rows={2} className="form-input w-full" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
                <p className="text-xs text-ink-faint">Reverses the income: Scheme &amp; Incentive Income (debit) / Scheme Receivable (credit). The claim closes.</p>
                <button onClick={() => act(() => writeOffSchemeBalance(open.id, reason), "Balance written off.")} disabled={pending || reason.trim().length < 10} className="btn-primary disabled:opacity-50">Write off</button>
              </div>)}

            <div>
              <h3 className="text-sm font-semibold mb-2">Settlements</h3>
              {!settlements ? <p className="text-sm text-ink-muted">Loading…</p> : settlements.length === 0 ? <p className="text-sm text-ink-muted">Nothing received yet.</p> : (
                <table className="data-table"><thead><tr><th>Date</th><th>How</th><th>Reference</th><th className="text-right">Value</th><th className="text-right">GST</th></tr></thead>
                  <tbody>{settlements.map((s) => <tr key={s.id}><td className="text-sm">{formatDate(s.settlement_date)}</td><td className="text-sm">{SETTLEMENT_MODE_LABEL[s.mode]}</td>
                    <td className="font-mono text-xs">{s.document_ref ?? "—"}</td><td className="text-right font-mono text-sm">{formatCurrency(Number(s.amount))}</td>
                    <td className="text-right font-mono text-sm">{formatCurrency(Number(s.cgst_amount) + Number(s.sgst_amount) + Number(s.igst_amount))}</td></tr>)}</tbody></table>)}
            </div>
          </div>
        </>
      )}
    </div>
  );
}
