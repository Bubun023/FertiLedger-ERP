"use client";
// FarmersClient.tsx — Farmer master (Phase E). Personal, location, agriculture and identity / consent.
// Full Aadhaar / PAN are typed here once, encrypted on the server, and never sent back except through the
// logged "Show" action (farmer_kyc_sensitive.read).

import { useState, useEffect, useCallback, useTransition } from "react";
import { useRouter } from "next/navigation";
import { useFormState, useFormStatus } from "react-dom";
import { toast } from "sonner";
import { istToday } from "@/lib/daily-work";
import { Plus, Search, X, Sprout, Pencil, Archive, Eye, ShieldCheck, Lock, Download, FileText } from "lucide-react";
import {
  addFarmer, updateFarmer, archiveFarmer, revealFarmerKyc, getFarmerConsents, recordFarmerConsent, withdrawFarmerConsent,
  authoriseFarmerExport, type FarmerConsent, type FarmerFormState, type KycRights,
} from "@/actions/farmers";
import { maskAadhaar, formatDate } from "@/lib/utils";
import { downloadCsv } from "@/lib/csv-export";
import FarmerDocumentsPanel from "./FarmerDocumentsPanel";

// ─── Types ─────────────────────────────────────────────────────
export type Farmer = {
  id: string; farmer_code: string; first_name: string; last_name: string | null; father_spouse_name: string | null;
  phone: string | null; alt_phone: string | null; village: string | null; gram_panchayat: string | null; block_name: string | null;
  district: string | null; state: string | null; pin: string | null; farmer_registration_no: string | null; land_category: string;
  cultivated_area_acres: number | null; primary_crop: string | null; primary_season: string | null; land_record_ref: string | null;
  kisan_credit_card_ref: string | null; fpo_membership_no: string | null; preferred_retailer_id: string | null;
  post_office: string | null; police_station: string | null; farmer_type: "INDEPENDENT" | "LINKED"; linked_retailer_id: string | null;
  aadhaar_last4: string | null; aadhaar_ref: string | null; has_full_aadhaar: boolean; pan_masked: string | null; has_full_pan: boolean;
  kyc_status: string; consent_date: string | null; consent_mode: string | null; kyc_purged_at: string | null;
  is_active: boolean; created_at: string;
};

interface Props {
  initialData: Farmer[];
  rights: KycRights;
  /** active customers without an LOA: the only parties a farmer can be linked to */
  retailers: { id: string; name: string }[];
}

const CONSENT_PURPOSE: Record<string, string> = {
  KYC_IDENTITY: "Keep Aadhaar / PAN (identity)", SUBSIDY_POS: "Subsidised PoS sale", COMMUNICATION: "SMS / calls", OTHER: "Other",
};
const MODE_LABEL: Record<string, string> = { WRITTEN: "Written", DIGITAL: "Digital (eSign / OTP)", THUMB_IMPRESSION: "Thumb impression", VERBAL: "Verbal" };

function KycBadge({ status }: { status: string }) {
  const map: Record<string, string> = { NOT_COLLECTED: "badge badge-red", PARTIAL: "badge badge-gold", COMPLETE: "badge badge-memo", VERIFIED: "badge badge-green" };
  const labels: Record<string, string> = { NOT_COLLECTED: "Not Collected", PARTIAL: "Partial", COMPLETE: "Complete", VERIFIED: "Verified" };
  return <span className={map[status] ?? "badge badge-gray"}>{labels[status] ?? status}</span>;
}

function LandBadge({ cat }: { cat: string }) {
  const map: Record<string, string> = { OWNER: "badge badge-green", TENANT: "badge badge-gold", SHARECROPPER: "badge badge-memo", OTHER: "badge badge-gray" };
  return <span className={map[cat] ?? "badge badge-gray"}>{cat}</span>;
}

function SubmitButton({ label }: { label: string }) {
  const { pending } = useFormStatus();
  return (
    <button type="submit" disabled={pending} className="btn btn-primary w-full" aria-busy={pending}>
      {pending ? "Saving…" : label}
    </button>
  );
}

function Section({ title }: { title: string }) {
  return (
    <div className="relative flex items-center gap-3 py-1">
      <span className="text-xs font-semibold uppercase tracking-wider text-ink-muted">{title}</span>
      <div className="flex-1 border-t border-surface-border" />
    </div>
  );
}

function Field({ label, name, def, fe, ...rest }: { label: string; name: string; def?: string | number | null; fe?: Record<string, string[]> } &
  React.InputHTMLAttributes<HTMLInputElement>) {
  return (
    <div className={rest.className?.includes("col-span-2") ? "col-span-2" : undefined}>
      <label className="form-label" htmlFor={`fm-${name}`}>{label}</label>
      <input id={`fm-${name}`} name={name} defaultValue={def ?? ""} {...rest} className="input w-full" />
      {fe?.[name] && <p className="form-error">{fe[name][0]}</p>}
    </div>
  );
}

// ─── Slide-over Form ───────────────────────────────────────────
const INIT: FarmerFormState = {};

function FarmerForm({ editItem, retailers, onClose }: { editItem: Farmer | null; retailers: Props["retailers"]; onClose: () => void }) {
  const router = useRouter();
  const boundAction = editItem ? updateFarmer.bind(null, editItem.id) : addFarmer;
  const [state, formAction] = useFormState(boundAction, INIT);
  const [aadhaarFull, setAadhaarFull] = useState("");
  const [panFull, setPanFull] = useState("");
  const [farmerType, setFarmerType] = useState<"INDEPENDENT" | "LINKED">(editItem?.farmer_type ?? "INDEPENDENT");

  useEffect(() => {
    if (state.success) {
      toast.success(editItem ? "Farmer updated" : "Farmer added");
      router.refresh();
      onClose();
    }
    if (state.error) toast.error(state.error, { duration: 10000 });
    if (state.savedId) router.refresh();
  }, [state]); // eslint-disable-line react-hooks/exhaustive-deps

  const fe = state.fieldErrors ?? {};
  const e = editItem;
  const needsConsent = aadhaarFull.trim() !== "" || panFull.trim() !== "";
  const consentNeeded = !e?.has_full_aadhaar && !e?.has_full_pan, star = consentNeeded ? " *" : "";

  return (
    <form action={formAction} className="space-y-4" autoComplete="off">
      <Section title="Farmer Type" />
      <input type="hidden" name="farmer_type" value={farmerType} />
      <div className="grid grid-cols-2 gap-2">
        {([["INDEPENDENT", "Independent", "Buys directly from us"], ["LINKED", "Linked", "Buys through a non-LOA retailer"]] as const).map(([v, label, hint]) => (
          <label key={v} className={`flex cursor-pointer items-start gap-2 rounded-lg border p-3 text-sm ${farmerType === v ? "border-leaf-500 bg-leaf-50" : "border-surface-border"}`}>
            <input type="radio" name="farmer_type_choice" className="mt-0.5" checked={farmerType === v} onChange={() => setFarmerType(v)} />
            <span><span className="font-medium text-ink">{label}</span><span className="block text-xs text-ink-muted">{hint}</span></span>
          </label>
        ))}
      </div>
      {farmerType === "LINKED" && (
        <div>
          <label className="form-label" htmlFor="fm-linked_retailer">Linked retailer *</label>
          <select id="fm-linked_retailer" name="linked_retailer_id" defaultValue={e?.linked_retailer_id ?? ""} className="input w-full" required>
            <option value="">— pick the retailer —</option>
            {retailers.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
          </select>
          <p className="text-xs text-ink-muted mt-1">Only active customers marked &quot;LOA applicable: No&quot; are listed.</p>
          {fe.linked_retailer_id && <p className="form-error">{fe.linked_retailer_id[0]}</p>}
        </div>
      )}

      <Section title="Personal Information" />
      <Field label="First Name *" name="first_name" def={e?.first_name} fe={fe} required placeholder="Rajesh" />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Last Name" name="last_name" def={e?.last_name} fe={fe} />
        <Field label="Father / Spouse Name" name="father_spouse_name" def={e?.father_spouse_name} fe={fe} />
        <Field label="Mobile" name="phone" def={e?.phone} fe={fe} placeholder="9876543210" maxLength={10} inputMode="numeric" />
        <Field label="Alternate Mobile" name="alt_phone" def={e?.alt_phone} fe={fe} maxLength={10} inputMode="numeric" />
      </div>

      <Section title="Location" />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Village (AT)" name="village" def={e?.village} fe={fe} />
        <Field label="Post Office (PO)" name="post_office" def={e?.post_office} fe={fe} />
        <Field label="Police Station (PS)" name="police_station" def={e?.police_station} fe={fe} />
        <Field label="Gram Panchayat" name="gram_panchayat" def={e?.gram_panchayat} fe={fe} />
        <Field label="Block" name="block_name" def={e?.block_name} fe={fe} />
        <Field label="District" name="district" def={e?.district} fe={fe} />
        <Field label="State" name="state" def={e?.state} fe={fe} placeholder="Maharashtra" />
        <Field label="PIN Code" name="pin" def={e?.pin} fe={fe} maxLength={6} inputMode="numeric" />
      </div>

      <Section title="Agriculture" />
      <div className="grid grid-cols-2 gap-3">
        <div>
          <label className="form-label" htmlFor="fm-land_cat">Land Category</label>
          <select id="fm-land_cat" name="land_category" defaultValue={e?.land_category ?? "OWNER"} className="input w-full">
            <option value="OWNER">Owner</option><option value="TENANT">Tenant</option>
            <option value="SHARECROPPER">Sharecropper</option><option value="OTHER">Other</option>
          </select>
        </div>
        <Field label="Cultivated Area (acres)" name="cultivated_area_acres" def={e?.cultivated_area_acres} fe={fe} type="number" min={0} step={0.01} />
        <Field label="Primary Crop" name="primary_crop" def={e?.primary_crop} fe={fe} placeholder="Wheat" />
        <Field label="Primary Season" name="primary_season" def={e?.primary_season} fe={fe} placeholder="Rabi" />
        <Field label="Farmer Registration No." name="farmer_registration_no" def={e?.farmer_registration_no} fe={fe} />
        <Field label="Land Record Ref (ROR / Khata)" name="land_record_ref" def={e?.land_record_ref} fe={fe} />
        <Field label="Kisan Credit Card No." name="kisan_credit_card_ref" def={e?.kisan_credit_card_ref} fe={fe} />
        <Field label="FPO / Cooperative Membership No." name="fpo_membership_no" def={e?.fpo_membership_no} fe={fe} />
      </div>

      <Section title="Identity (KYC)" />
      <p className="text-xs text-ink-muted">
        Collect Aadhaar / PAN only when needed (e.g. DBT subsidy sale). A full number is encrypted on the server and is never shown
        again except to authorised users, who must give a reason (logged). Only the last 4 digits appear on screens and reports.
      </p>
      {e?.has_full_aadhaar && (
        <p className="text-xs flex items-center gap-1 text-success-600"><Lock className="w-3 h-3" />
          Full Aadhaar on file (encrypted), ending {e.aadhaar_last4}. Enter a new full number only to replace it.</p>
      )}
      {e?.kyc_purged_at && !e.has_full_aadhaar && (
        <p className="text-xs text-ink-muted">Stored numbers were removed on {formatDate(e.kyc_purged_at)} (consent withdrawn or retention).</p>
      )}
      <div className="grid grid-cols-2 gap-3">
        <div className="col-span-2">
          <label className="form-label" htmlFor="fm-aadhaar_full">Full Aadhaar (12 digits, optional)</label>
          <input id="fm-aadhaar_full" name="aadhaar_full" value={aadhaarFull} onChange={(x) => setAadhaarFull(x.target.value)}
                 className="input w-full font-mono" inputMode="numeric" maxLength={14} autoComplete="off" placeholder="XXXX XXXX XXXX" />
          {fe.aadhaar_full && <p className="form-error">{fe.aadhaar_full[0]}</p>}
        </div>
        {!aadhaarFull && !e?.has_full_aadhaar && (
          <Field label="…or Aadhaar last 4 only" name="aadhaar_last4" def={e?.aadhaar_last4} fe={fe} maxLength={4} inputMode="numeric" placeholder="4321" />
        )}
        <Field label="Aadhaar verification ref / VID ref" name="aadhaar_ref" def={e?.aadhaar_ref} fe={fe} />
        {aadhaarFull && <Field label="Why is the full Aadhaar needed? *" name="aadhaar_purpose" fe={fe} className="col-span-2" required minLength={5} placeholder="DBT subsidy sale" />}
        <div className="col-span-2">
          <label className="form-label" htmlFor="fm-pan_full">PAN (optional){e?.pan_masked ? ` · on file: ${e.pan_masked}` : ""}</label>
          <input id="fm-pan_full" name="pan_full" value={panFull} onChange={(x) => setPanFull(x.target.value.toUpperCase())}
                 className="input w-full font-mono" maxLength={10} autoComplete="off" placeholder="ABCDE1234F" />
          {fe.pan_full && <p className="form-error">{fe.pan_full[0]}</p>}
        </div>
        {panFull && <Field label="Why is the PAN needed? *" name="pan_purpose" fe={fe} className="col-span-2" required minLength={5} />}
        <div>
          <label className="form-label" htmlFor="fm-kyc">KYC Status</label>
          <select id="fm-kyc" name="kyc_status" defaultValue={e?.kyc_status ?? "NOT_COLLECTED"} className="input w-full">
            <option value="NOT_COLLECTED">Not Collected</option><option value="PARTIAL">Partial</option>
            <option value="COMPLETE">Complete</option><option value="VERIFIED">Verified</option>
          </select>
        </div>
      </div>

      {needsConsent && (
        <div className="rounded-lg border border-warning-100 bg-warning-50 p-3 space-y-2">
          <p className="text-xs text-ink-muted">
            {consentNeeded
              ? <>The full Aadhaar / PAN can be kept only with the farmer&apos;s signed consent. Fill in all three boxes{e ? ", unless it is already recorded under Consents" : ""}.</>
              : <>The farmer&apos;s consent is on file. Fill this in only for a new consent.</>}
          </p>
          <div className="grid grid-cols-3 gap-2">
            <div>
              <label className="form-label" htmlFor="fm-cmode">Consent given by{star}</label>
              <select id="fm-cmode" name="consent_mode" defaultValue="" required={!e} className="input w-full">
                <option value="">—</option><option value="WRITTEN">Written form</option>
                <option value="DIGITAL">Digital (eSign / OTP)</option><option value="THUMB_IMPRESSION">Thumb impression</option>
              </select>
              {fe.consent_mode && <p className="form-error">{fe.consent_mode[0]}</p>}
            </div>
            <Field label={`Date${star}`} name="consent_date" fe={fe} type="date" required={!e} max={istToday()} />
            <Field label={`Consent form no.${star}`} name="consent_doc_ref" fe={fe} required={!e} maxLength={100} placeholder="CF-001" />
          </div>
          <p className="text-xs text-ink-muted">Consent form no. = the number on the signed form, or the eSign / OTP reference. If your forms have no number, write your own on each form (CF-001, CF-002…).</p>
        </div>
      )}

      {state.savedId && (
        <p role="alert" className="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-800">
          {state.error} The farmer is already in the list: correct it here and press Save again. It will not be added twice.
        </p>
      )}
      <div className="pt-2"><SubmitButton label={editItem ? "Update Farmer" : state.savedId ? "Save again" : "Add Farmer"} /></div>
    </form>
  );
}

function FarmerSlideOver({ isOpen, editItem, retailers, onClose }: { isOpen: boolean; editItem: Farmer | null; retailers: Props["retailers"]; onClose: () => void }) {
  return (
    <>
      {isOpen && <div className="fixed inset-0 bg-black/20 z-40" onClick={onClose} aria-hidden="true" />}
      <div className={`fixed inset-y-0 right-0 w-[520px] bg-white shadow-xl z-50 flex flex-col transform transition-transform duration-300 ${isOpen ? "translate-x-0" : "translate-x-full"}`}
           role="dialog" aria-modal="true" aria-label={editItem ? "Edit Farmer" : "Add Farmer"}>
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border shrink-0">
          <h2 className="text-base font-semibold text-ink">{editItem ? `Edit Farmer · ${editItem.farmer_code}` : "Add Farmer"}</h2>
          <button onClick={onClose} className="p-1 rounded-md hover:bg-surface-subtle text-ink-muted" aria-label="Close"><X className="w-5 h-5" /></button>
        </div>
        <div className="flex-1 overflow-y-auto px-6 py-5">
          {/* remount per farmer so every field is pre-filled from the record (an update writes all fields) */}
          {isOpen && <FarmerForm key={editItem?.id ?? "new"} editItem={editItem} retailers={retailers} onClose={onClose} />}
        </div>
      </div>
    </>
  );
}

// ─── Consents panel ────────────────────────────────────────────
function ConsentsPanel({ farmer, canEdit, onClose }: { farmer: Farmer; canEdit: boolean; onClose: () => void }) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const [rows, setRows] = useState<FarmerConsent[] | null>(null);
  const [f, setF] = useState({ purpose: "SUBSIDY_POS", mode: "WRITTEN", date: new Date().toISOString().slice(0, 10), noticeVersion: "", documentRef: "" });

  const load = useCallback(() => {
    getFarmerConsents(farmer.id).then(setRows).catch((x) => toast.error(x instanceof Error ? x.message : "Could not load consents"));
  }, [farmer.id]);
  useEffect(() => { load(); }, [load]);

  function add() {
    start(async () => {
      const res = await recordFarmerConsent({ farmerId: farmer.id, ...f, purpose: f.purpose as "SUBSIDY_POS", mode: f.mode as "WRITTEN" });
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Consent recorded."); load(); router.refresh();
    });
  }
  function withdraw(c: FarmerConsent) {
    const reason = window.prompt(`Withdraw "${CONSENT_PURPOSE[c.purpose]}" consent?${c.purpose === "KYC_IDENTITY" ? " The stored Aadhaar / PAN will be deleted." : ""}\nReason:`);
    if (!reason) return;
    start(async () => {
      const res = await withdrawFarmerConsent(c.id, reason);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Consent withdrawn."); load(); router.refresh();
    });
  }

  return (
    <div className="card p-5 space-y-3">
      <div className="flex items-center justify-between">
        <h2 className="text-sm font-semibold flex items-center gap-2"><ShieldCheck className="w-4 h-4" />Consents · {farmer.first_name} {farmer.last_name ?? ""} ({farmer.farmer_code})</h2>
        <button onClick={onClose} className="text-ink-muted"><X className="w-4 h-4" /></button>
      </div>
      {!rows ? <p className="text-xs text-ink-muted">Loading…</p> : rows.length === 0 ? <p className="text-xs text-ink-muted">No consent recorded.</p> : (
        <table className="data-table">
          <thead><tr><th>Purpose</th><th>How</th><th>Date</th><th>Notice / form</th><th>Status</th><th></th></tr></thead>
          <tbody>
            {rows.map((c) => (
              <tr key={c.id}>
                <td>{CONSENT_PURPOSE[c.purpose] ?? c.purpose}</td>
                <td className="text-xs">{MODE_LABEL[c.consent_mode] ?? c.consent_mode}</td>
                <td>{formatDate(c.consent_date)}</td>
                <td className="text-xs">{[c.notice_version, c.document_ref].filter(Boolean).join(" · ") || "—"}</td>
                <td className="text-xs">{c.status === "ACTIVE" ? <span className="badge badge-green">Active</span>
                  : <span title={c.withdrawn_reason ?? ""} className="badge badge-gray">Withdrawn {c.withdrawn_at ? formatDate(c.withdrawn_at) : ""}</span>}</td>
                <td>{canEdit && c.status === "ACTIVE" && <button disabled={busy} onClick={() => withdraw(c)} className="text-xs px-2 py-1 border rounded text-danger-600">Withdraw</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {canEdit && (
        <div className="grid grid-cols-2 sm:grid-cols-6 gap-2 items-end">
          <label className="text-xs text-ink-muted sm:col-span-2">Purpose
            <select className="form-input w-full" value={f.purpose} onChange={(x) => setF({ ...f, purpose: x.target.value })}>
              {Object.entries(CONSENT_PURPOSE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted">How
            <select className="form-input w-full" value={f.mode} onChange={(x) => setF({ ...f, mode: x.target.value })}>
              {Object.entries(MODE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted">Date
            <input type="date" className="form-input w-full" value={f.date} onChange={(x) => setF({ ...f, date: x.target.value })} />
          </label>
          <label className="text-xs text-ink-muted">Notice version
            <input className="form-input w-full" value={f.noticeVersion} onChange={(x) => setF({ ...f, noticeVersion: x.target.value })} />
          </label>
          <label className="text-xs text-ink-muted">Form ref
            <input className="form-input w-full" value={f.documentRef} onChange={(x) => setF({ ...f, documentRef: x.target.value })} />
          </label>
          <button disabled={busy} onClick={add} className="btn-primary sm:col-span-6 disabled:opacity-50">Record consent</button>
        </div>
      )}
    </div>
  );
}

// ─── Main Client Component ─────────────────────────────────────
export default function FarmersClient({ initialData, rights, retailers }: Props) {
  const router = useRouter();
  const [search, setSearch] = useState("");
  const [isOpen, setIsOpen] = useState(false);
  const [editItem, setEditItem] = useState<Farmer | null>(null);
  const [consentsFor, setConsentsFor] = useState<Farmer | null>(null);
  const [docsFor, setDocsFor] = useState<Farmer | null>(null);
  const [revealed, setRevealed] = useState<{ id: string; text: string } | null>(null);
  const [busy, start] = useTransition();

  const openAdd = useCallback(() => { setEditItem(null); setIsOpen(true); }, []);
  const openEdit = useCallback((f: Farmer) => { setEditItem(f); setIsOpen(true); }, []);
  const closePanel = useCallback(() => setIsOpen(false), []);

  // a revealed number disappears after 30 seconds
  useEffect(() => {
    if (!revealed) return;
    const t = setTimeout(() => setRevealed(null), 30000);
    return () => clearTimeout(t);
  }, [revealed]);

  const handleArchive = async (id: string, name: string) => {
    if (!confirm(`Archive farmer "${name}"? Statutory records are retained.`)) return;
    const res = await archiveFarmer(id);
    if (res.success) { toast.success("Farmer archived"); router.refresh(); }
    else toast.error(res.error ?? "Failed");
  };

  function reveal(f: Farmer, field: "AADHAAR" | "PAN") {
    const purpose = window.prompt(`Show the full ${field === "AADHAAR" ? "Aadhaar" : "PAN"} of ${f.first_name} (${f.farmer_code}).\nThis is logged. Purpose (at least 10 characters):`);
    if (!purpose) return;
    start(async () => {
      const res = await revealFarmerKyc(f.id, field, purpose);
      if (!res.success) { toast.error(res.error); return; }
      setRevealed({ id: f.id, text: `${field === "AADHAAR" ? "Aadhaar" : "PAN"}: ${res.value}` });
    });
  }

  const retailerName = new Map(retailers.map((r) => [r.id, r.name]));
  const filtered = initialData.filter(
    (f) =>
      `${f.first_name} ${f.last_name ?? ""}`.toLowerCase().includes(search.toLowerCase()) ||
      f.farmer_code.toLowerCase().includes(search.toLowerCase()) ||
      (f.phone ?? "").includes(search) ||
      (f.village ?? "").toLowerCase().includes(search.toLowerCase())
  );

  function exportCsv() {
    const purpose = window.prompt(`Export ${filtered.length} farmer records (identity numbers stay masked). This is logged.\nPurpose (at least 10 characters):`);
    if (!purpose) return;
    start(async () => {
      const res = await authoriseFarmerExport(filtered.length, purpose);
      if (!res.success) { toast.error(res.error); return; }
      downloadCsv(`farmers-${new Date().toISOString().slice(0, 10)}.csv`,
        ["Code", "First name", "Last name", "Father / spouse", "Mobile", "Village", "PO", "PS", "Gram Panchayat", "Block", "District", "State", "PIN",
         "Land category", "Area (acres)", "Crop", "Season", "Registration no", "Aadhaar (masked)", "PAN (masked)", "KYC status"],
        filtered.map((f) => [f.farmer_code, f.first_name, f.last_name, f.father_spouse_name, f.phone, f.village, f.post_office, f.police_station, f.gram_panchayat, f.block_name,
          f.district, f.state, f.pin, f.land_category, f.cultivated_area_acres, f.primary_crop, f.primary_season, f.farmer_registration_no,
          f.aadhaar_last4 ? maskAadhaar(f.aadhaar_last4) : "", f.pan_masked ?? "", f.kyc_status]));
    });
  }

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Farmers</h1>
          <p className="page-subtitle">Farmer master: profile, land, identity (masked) and consent records</p>
        </div>
        <div className="flex gap-2">
          {rights.bulk_export && (
            <button onClick={exportCsv} disabled={busy} className="btn border border-surface-border inline-flex items-center gap-1 text-sm"><Download className="w-4 h-4" />CSV</button>
          )}
          {rights.can_create && (
            <button onClick={openAdd} className="btn btn-primary inline-flex items-center gap-2"><Plus className="w-4 h-4" /> Add Farmer</button>
          )}
        </div>
      </div>

      <div className="relative max-w-md">
        <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-ink-muted" />
        <input type="text" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search by name, code, phone or village…"
          className="w-full pl-9 pr-4 py-2 bg-white border border-surface-border rounded-lg text-sm focus:outline-none focus:ring-2 focus:ring-leaf-500/20 focus:border-leaf-500 placeholder:text-ink-faint shadow-sm"
          aria-label="Search farmers" />
      </div>

      {consentsFor && <ConsentsPanel farmer={consentsFor} canEdit={rights.can_update || rights.can_create} onClose={() => setConsentsFor(null)} />}
      {docsFor && <FarmerDocumentsPanel key={docsFor.id} farmer={docsFor} rights={rights} onClose={() => setDocsFor(null)} />}

      <div className="card overflow-hidden">
        <div className="overflow-x-auto">
          <table className="data-table">
            <thead>
              <tr>
                <th>Code</th><th>Name</th><th>Phone</th><th>Location</th><th>Land</th><th className="text-right">Area (ac)</th>
                <th>Identity</th><th>KYC</th><th className="text-right">Actions</th>
              </tr>
            </thead>
            <tbody>
              {filtered.length === 0 ? (
                <tr>
                  <td colSpan={9} className="py-16 text-center">
                    <Sprout className="mx-auto mb-3 h-10 w-10 text-ink-faint" />
                    <p className="text-sm font-medium text-ink">{search ? "No farmers match your search" : "No farmers registered yet"}</p>
                    {!search && rights.can_create && <button onClick={openAdd} className="mt-3 text-xs text-leaf-600 hover:underline">Add your first farmer</button>}
                  </td>
                </tr>
              ) : (
                filtered.map((f) => (
                  <tr key={f.id}>
                    <td className="font-mono text-xs text-ink-muted">{f.farmer_code}</td>
                    <td><div className="font-medium text-ink">{f.first_name} {f.last_name ?? ""}</div>
                      {f.father_spouse_name && <div className="text-xs text-ink-muted">c/o {f.father_spouse_name}</div>}
                      {f.farmer_type === "LINKED" && (
                        <div className="text-xs text-ink-muted"><span className="badge badge-gold">Linked</span>{" "}
                          {(f.linked_retailer_id && retailerName.get(f.linked_retailer_id)) ?? "retailer (now LOA / inactive)"}</div>
                      )}</td>
                    <td className="text-ink-muted">{f.phone ?? "—"}</td>
                    <td><div className="text-sm text-ink">{f.village ?? "—"}</div>
                      {(f.post_office || f.police_station) && (
                        <div className="text-xs text-ink-muted">{[f.post_office && `PO ${f.post_office}`, f.police_station && `PS ${f.police_station}`].filter(Boolean).join(", ")}</div>
                      )}
                      <div className="text-xs text-ink-muted">{[f.block_name, f.district, f.state].filter(Boolean).join(" › ")}</div></td>
                    <td><LandBadge cat={f.land_category} /></td>
                    <td className="text-right tabular-nums text-ink-muted">{f.cultivated_area_acres != null ? Number(f.cultivated_area_acres).toFixed(2) : "—"}</td>
                    <td className="font-mono text-xs text-ink-muted whitespace-nowrap">
                      <div className="flex items-center gap-1">{f.aadhaar_last4 ? maskAadhaar(f.aadhaar_last4) : "—"}
                        {f.has_full_aadhaar && <Lock className="w-3 h-3 text-success-600" aria-label="Full number stored encrypted" />}</div>
                      {f.pan_masked && <div className="flex items-center gap-1">{f.pan_masked}{f.has_full_pan && <Lock className="w-3 h-3 text-success-600" />}</div>}
                      {revealed?.id === f.id && <div className="mt-1 px-1.5 py-0.5 rounded bg-warning-100 text-ink font-semibold">{revealed.text}</div>}
                    </td>
                    <td><KycBadge status={f.kyc_status} /></td>
                    <td>
                      <div className="flex items-center justify-end gap-1">
                        {rights.can_reveal && f.has_full_aadhaar && (
                          <button disabled={busy} onClick={() => reveal(f, "AADHAAR")}
                            className="p-1.5 rounded hover:bg-surface-subtle text-ink-muted hover:text-ink" title="Show full Aadhaar (logged)"
                            aria-label={`Show Aadhaar of ${f.first_name}`}><Eye className="w-4 h-4" /></button>
                        )}
                        {rights.can_reveal && f.has_full_pan && (
                          <button disabled={busy} onClick={() => reveal(f, "PAN")}
                            className="px-1.5 py-1 rounded hover:bg-surface-subtle text-[10px] font-semibold text-ink-muted hover:text-ink" title="Show full PAN (logged)"
                            aria-label={`Show PAN of ${f.first_name}`}>PAN</button>
                        )}
                        {rights.can_read && (
                          <button onClick={() => setConsentsFor(f)} className="p-1.5 rounded hover:bg-surface-subtle text-ink-muted hover:text-ink" title="Consents"
                            aria-label={`Consents of ${f.first_name}`}><ShieldCheck className="w-4 h-4" /></button>
                        )}
                        {rights.can_read && (
                          <button onClick={() => setDocsFor(f)} className="p-1.5 rounded hover:bg-surface-subtle text-ink-muted hover:text-ink" title="KYC documents"
                            aria-label={`Documents of ${f.first_name}`}><FileText className="w-4 h-4" /></button>
                        )}
                        {(rights.can_update || rights.can_create) && (
                          <>
                            <button onClick={() => openEdit(f)} className="p-1.5 rounded hover:bg-surface-subtle text-ink-muted hover:text-ink" aria-label={`Edit ${f.first_name}`}>
                              <Pencil className="w-4 h-4" /></button>
                            <button onClick={() => handleArchive(f.id, `${f.first_name} ${f.last_name ?? ""}`)}
                              className="p-1.5 rounded hover:bg-danger-50 text-ink-muted hover:text-danger-600" aria-label={`Archive ${f.first_name}`}>
                              <Archive className="w-4 h-4" /></button>
                          </>
                        )}
                      </div>
                    </td>
                  </tr>
                ))
              )}
            </tbody>
          </table>
        </div>
        {filtered.length > 0 && (
          <div className="border-t border-surface-border px-4 py-3 text-xs text-ink-muted">{filtered.length} of {initialData.length} farmers</div>
        )}
      </div>

      <FarmerSlideOver isOpen={isOpen} editItem={editItem} retailers={retailers} onClose={closePanel} />
    </div>
  );
}
