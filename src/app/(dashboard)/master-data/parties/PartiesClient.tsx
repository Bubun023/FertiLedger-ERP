"use client";
// PartiesClient.tsx — interactive client component for Parties master data.
// Slide-over add/edit panel (concern + proprietor, LOA block, MFMS ID, GST details, AT/PO/PS address),
// list with display names, LOA badges and area filters.

import { useState, useEffect, useCallback, useMemo, useRef, useTransition } from "react";
import { useRouter } from "next/navigation";
import { useFormState, useFormStatus } from "react-dom";
import { toast } from "sonner";
import { Plus, Search, X, Users, Pencil, Archive, Check, Ban, FileText } from "lucide-react";
import {
  addParty,
  updateParty,
  archiveParty,
  approveParties,
  rejectParty,
  type PartyFormState,
  type PartyRecord,
  type PartyLoa,
} from "@/actions/parties";
import { formatCurrency } from "@/lib/utils";
import { LOA_TYPES, LOA_LABEL, LOA_PREFIX, matchesSearch, panFromGstin, partyDisplayName, partyGstName, partySearchText, type LoaType } from "@/lib/party-master";
import PartyFilePanel from "./PartyFilePanel";

type Party = PartyRecord;

interface Props {
  initialData: Party[];
  canVerify: boolean;
}

// ─── Badges ────────────────────────────────────────────────────
function GstBadge({ status }: { status: string }) {
  const map: Record<string, string> = {
    REGULAR: "badge badge-green",
    COMPOSITION: "badge badge-gold",
    UNREGISTERED: "badge badge-gray",
    EXEMPT: "badge badge-memo",
    SUSPENDED: "badge badge-red",
    CANCELLED: "badge badge-red",
  };
  return <span className={map[status] ?? "badge badge-gray"}>{status}</span>;
}

function LoaBadge({ loa }: { loa: PartyLoa }) {
  const expired = loa.status === "EXPIRED" || (loa.valid_to != null && loa.valid_to < new Date().toISOString().slice(0, 10));
  const cls = expired ? "badge badge-red" : loa.verification_status === "VERIFIED" ? "badge badge-green" : "badge badge-gold";
  const title = `${LOA_LABEL[loa.licence_type] ?? loa.licence_type} LOA, ${expired ? "expired" : (loa.verification_status ?? "UNVERIFIED").toLowerCase()}` +
    (loa.valid_to ? `, valid to ${loa.valid_to}` : "");
  return <span className={`${cls} font-mono`} title={title}>{loa.licence_number}</span>;
}

function ApprovalBadge({ party }: { party: Party }) {
  if (party.approval_status === "APPROVED") return null;
  return (
    <div className="mt-1 space-y-0.5">
      <span className={party.approval_status === "REJECTED" ? "badge badge-red" : "badge badge-gold"}>
        {party.approval_status === "REJECTED" ? "Rejected" : "Waiting for approval"}
      </span>
      {party.approval_note && <p className="text-xs text-ink-muted">{party.approval_note}</p>}
      {party.issues.length > 0 && <p className="text-xs text-ink-muted">Missing or to check: {party.issues.join(", ")}</p>}
    </div>
  );
}

// ─── Submit Button ─────────────────────────────────────────────
function SubmitButton({ label }: { label: string }) {
  const { pending } = useFormStatus();
  return (
    <button type="submit" disabled={pending} className="btn btn-primary w-full" aria-busy={pending}>
      {pending ? "Saving…" : label}
    </button>
  );
}

// ─── Role Checkbox ─────────────────────────────────────────────
function RoleCheck({ name, label, checked, onChange }: {
  name: string; label: string; checked: boolean; onChange: (v: boolean) => void;
}) {
  return (
    <label className="flex items-center gap-2 text-sm cursor-pointer select-none">
      <input
        type="checkbox"
        className="h-4 w-4 rounded border-surface-border text-leaf-600 focus:ring-leaf-500"
        checked={checked}
        onChange={(e) => onChange(e.target.checked)}
      />
      <input type="hidden" name={name} value={checked ? "true" : "false"} />
      {label}
    </label>
  );
}

function Field({ id, label, error, hint, children, className }: {
  id: string; label: React.ReactNode; error?: string[]; hint?: React.ReactNode; children: React.ReactNode; className?: string;
}) {
  return (
    <div className={className}>
      <label className="form-label" htmlFor={id}>{label}</label>
      {children}
      {hint && <p className="text-xs text-ink-muted mt-1">{hint}</p>}
      {error && <p className="form-error">{error[0]}</p>}
    </div>
  );
}

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <fieldset className="space-y-3 rounded-lg border border-surface-border p-3">
      <legend className="px-1 text-xs font-semibold uppercase tracking-wide text-ink-muted">{title}</legend>
      {children}
    </fieldset>
  );
}

// ─── Slide-over Form ───────────────────────────────────────────
const INIT: PartyFormState = {};

type Preview = { name: string; proprietor_name: string; addr_village: string; mfms_id: string; loa_applicable: boolean;
                 loas: { type: string; number: string }[];
                 gstin: string; gst_concern_name: string; gst_proprietor_name: string };

function previewFrom(p: Party | null): Preview {
  return {
    name: p?.name ?? "", proprietor_name: p?.proprietor_name ?? "", addr_village: p?.addr_village ?? "",
    mfms_id: p?.mfms_id ?? "", loa_applicable: p?.loa_applicable ?? false,
    loas: (p?.loas ?? []).map((l) => ({ type: l.licence_type, number: l.licence_number })),
    gstin: p?.gstin ?? "", gst_concern_name: p?.gst_concern_name ?? "", gst_proprietor_name: p?.gst_proprietor_name ?? "",
  };
}

function PartySlideOver({ isOpen, editItem, onClose, canVerify }: {
  isOpen: boolean; editItem: Party | null; onClose: () => void; canVerify: boolean;
}) {
  const router = useRouter();
  const formRef = useRef<HTMLFormElement>(null);

  const [roles, setRoles] = useState({
    is_customer: false, is_supplier: false, is_cf_agent: false, is_transporter: false,
    is_wholesaler_licensed: false, is_retailer_licensed: false,
  });
  const [loaApplicable, setLoaApplicable] = useState(false);
  const [ticked, setTicked] = useState<Record<LoaType, boolean>>({ FERTILIZER: false, PESTICIDE: false, SEED: false });
  const [gstin, setGstin] = useState("");
  const [preview, setPreview] = useState<Preview>(previewFrom(null));

  // Sync state when the panel opens or the edited party changes
  useEffect(() => {
    const has = (t: LoaType) => !!editItem?.loas.some((l) => l.licence_type === t);
    if (editItem) {
      setRoles({
        is_customer: editItem.is_customer, is_supplier: editItem.is_supplier, is_cf_agent: editItem.is_cf_agent,
        is_transporter: editItem.is_transporter, is_wholesaler_licensed: editItem.is_wholesaler_licensed,
        is_retailer_licensed: editItem.is_retailer_licensed,
      });
    } else {
      setRoles({ is_customer: true, is_supplier: false, is_cf_agent: false, is_transporter: false, is_wholesaler_licensed: false, is_retailer_licensed: false });
    }
    setLoaApplicable(editItem?.loa_applicable ?? false);
    setTicked({ FERTILIZER: has("FERTILIZER"), PESTICIDE: has("PESTICIDE"), SEED: has("SEED") });
    setGstin(editItem?.gstin ?? "");
    setPreview(previewFrom(editItem));
  }, [editItem, isOpen]);

  const boundAction = editItem ? updateParty.bind(null, editItem.id) : addParty;
  const [state, formAction] = useFormState(boundAction, INIT);

  useEffect(() => {
    if (state.success) {
      if (state.warning) toast.warning(state.warning, { duration: 12000 });
      else toast.success(editItem ? "Party updated" : "Party added");
      router.refresh();
      onClose();
    }
    if (state.error) toast.error(state.error, { duration: 10000 });
    if (state.savedId) router.refresh();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [state]);

  const fe = state.fieldErrors ?? {};
  const loaOf = (t: LoaType) => editItem?.loas.find((l) => l.licence_type === t);
  const derivedPan = panFromGstin(gstin);

  // live display-name preview, read straight from the form
  const refreshPreview = () => {
    const f = formRef.current;
    if (!f) return;
    const fd = new FormData(f);
    const s = (k: string) => String(fd.get(k) ?? "");
    setPreview({
      name: s("name"), proprietor_name: s("proprietor_name"), addr_village: s("addr_village"), mfms_id: s("mfms_id"),
      loa_applicable: s("loa_applicable") === "true",
      loas: LOA_TYPES.map((t) => ({ type: t, number: s(`${LOA_PREFIX[t]}_number`) })),
      gstin: s("gstin"), gst_concern_name: s("gst_concern_name"), gst_proprietor_name: s("gst_proprietor_name"),
    });
  };
  // ticking / unticking changes which inputs exist: recompute after render
  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { refreshPreview(); }, [loaApplicable, ticked]);

  const displayName = partyDisplayName(preview);
  const gstName = partyGstName(preview);

  return (
    <>
      {isOpen && <div className="fixed inset-0 bg-black/20 z-40" onClick={onClose} aria-hidden="true" />}

      <div
        className={`fixed inset-y-0 right-0 w-[560px] max-w-full bg-white shadow-xl z-50 flex flex-col transform transition-transform duration-300 ${isOpen ? "translate-x-0" : "translate-x-full"}`}
        aria-modal="true"
        role="dialog"
        aria-label={editItem ? "Edit Party" : "Add Party"}
      >
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border shrink-0">
          <h2 className="text-base font-semibold text-ink">{editItem ? "Edit Party" : "Add Party"}</h2>
          <button onClick={onClose} className="p-1 rounded-md hover:bg-surface-subtle text-ink-muted" aria-label="Close panel">
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="flex-1 overflow-y-auto px-6 py-5">
          <form
            ref={formRef}
            key={`${editItem?.id ?? "new"}-${isOpen}`}
            action={formAction}
            onInput={refreshPreview}
            className="space-y-4"
          >
            {/* fields this form does not show: carried through so an edit does not wipe them */}
            <input type="hidden" name="state_code" defaultValue={editItem?.state_code ?? ""} />
            <input type="hidden" name="place_of_supply" defaultValue={editItem?.place_of_supply ?? ""} />
            <input type="hidden" name="website" defaultValue={editItem?.website ?? ""} />
            <input type="hidden" name="payment_terms_text" defaultValue={editItem?.payment_terms_text ?? ""} />
            <input type="hidden" name="fms_dealer_id" defaultValue={editItem?.fms_dealer_id ?? ""} />
            <input type="hidden" name="fms_retailer_id" defaultValue={editItem?.fms_retailer_id ?? ""} />

            {/* Display name preview */}
            <div className="rounded-lg bg-surface-subtle px-3 py-2">
              <p className="text-xs text-ink-muted">Shown in lists and pickers as</p>
              <p className="font-medium text-ink break-words">{displayName || "—"}</p>
              <p className="mt-1 text-xs text-ink-muted">Invoice: Bill to <span className="text-ink">{gstName ?? (displayName || "—")}</span></p>
            </div>

            <Section title="Party">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-name" label={<>Concern name (as on LOA) <span className="text-danger-600">*</span></>} error={fe.name} className="col-span-2">
                  <input id="p-name" name="name" defaultValue={editItem?.name ?? ""} className="input w-full" required placeholder="e.g. Maa Tara Traders" />
                </Field>
                <Field id="p-proprietor_name" label="Proprietor name" error={fe.proprietor_name} className="col-span-2"
                       hint="Leave blank if the party is known only by its concern name.">
                  <input id="p-proprietor_name" name="proprietor_name" defaultValue={editItem?.proprietor_name ?? ""} className="input w-full" placeholder="e.g. Ramesh Ghosh" />
                </Field>
                <Field id="p-code" label="Code" error={fe.code}>
                  <input id="p-code" name="code" defaultValue={editItem?.code ?? ""} className="input w-full" placeholder="e.g. RT001" />
                </Field>
                <Field id="p-alias" label="Alias" error={fe.alias}>
                  <input id="p-alias" name="alias" defaultValue={editItem?.alias ?? ""} className="input w-full" placeholder="Short name" />
                </Field>
                <Field id="p-party_type" label="Party type">
                  <select id="p-party_type" name="party_type" defaultValue={editItem?.party_type ?? "CUSTOMER"} className="input w-full">
                    <option value="CUSTOMER">Customer</option>
                    <option value="SUPPLIER">Supplier</option>
                    <option value="CF_AGENT">C&F Agent</option>
                    <option value="BOTH">Both</option>
                  </select>
                </Field>
                <Field id="p-fert_authorization" label="Fertilizer authorization" error={fe.fert_authorization}>
                  <select id="p-fert_authorization" name="fert_authorization" defaultValue={editItem?.fert_authorization ?? ""} className="input w-full">
                    <option value="">Not classified</option>
                    <option value="WHOLESALER">Licensed wholesaler</option>
                    <option value="RETAILER">Licensed retailer</option>
                    <option value="WHOLESALE_RETAIL">Wholesale and retail</option>
                    <option value="COOPERATIVE">Cooperative society</option>
                    <option value="FPO">FPO</option>
                    <option value="INSTITUTIONAL">Institutional consumer</option>
                    <option value="FARMER">Farmer / end user</option>
                  </select>
                </Field>
              </div>
              <div>
                <p className="form-label mb-2">Roles</p>
                <div className="grid grid-cols-3 gap-2 rounded-lg border border-surface-border bg-surface-subtle p-3">
                  {(
                    [
                      ["is_customer", "Customer"],
                      ["is_supplier", "Supplier"],
                      ["is_cf_agent", "C&F Agent"],
                      ["is_transporter", "Transporter"],
                      ["is_wholesaler_licensed", "Wholesaler"],
                      ["is_retailer_licensed", "Retailer"],
                    ] as [keyof typeof roles, string][]
                  ).map(([key, label]) => (
                    <RoleCheck key={key} name={key} label={label} checked={roles[key]}
                               onChange={(v) => setRoles((p) => ({ ...p, [key]: v }))} />
                  ))}
                </div>
              </div>
            </Section>

            <Section title="LOA (letter of authorisation)">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-loa_applicable" label="LOA applicable?" error={fe.loa_applicable}>
                  <select id="p-loa_applicable" name="loa_applicable" value={loaApplicable ? "true" : "false"}
                          onChange={(e) => setLoaApplicable(e.target.value === "true")} className="input w-full">
                    <option value="false">No</option>
                    <option value="true">Yes</option>
                  </select>
                </Field>
                <Field id="p-mfms_id" label={<>MFMS ID{ticked.FERTILIZER && loaApplicable && <span className="text-danger-600"> *</span>}</>}
                       error={fe.mfms_id} hint="6 or 7 digits; required with a fertilizer LOA.">
                  <input id="p-mfms_id" name="mfms_id" defaultValue={editItem?.mfms_id ?? ""} className="input w-full font-mono"
                         inputMode="numeric" maxLength={7} placeholder="e.g. 1234567" />
                </Field>
                {!loaApplicable && (
                  <>
                    <Field id="p-verification_mode" label="Verified by" error={fe.verification_mode}>
                      <select id="p-verification_mode" name="verification_mode" className="input w-full"
                              defaultValue={editItem?.verification_mode === "LOA" ? "" : editItem?.verification_mode ?? ""}>
                        <option value="">Not verified yet</option>
                        <option value="TRADE_LICENCE_PAN">Trade licence + PAN</option>
                        <option value="AADHAAR_PAN">Aadhaar + PAN</option>
                      </select>
                    </Field>
                    <Field id="p-trade_licence_no" label="Trade licence number" error={fe.trade_licence_no}>
                      <input id="p-trade_licence_no" name="trade_licence_no" defaultValue={editItem?.trade_licence_no ?? ""} className="input w-full" />
                    </Field>
                  </>
                )}
                {loaApplicable && <input type="hidden" name="trade_licence_no" defaultValue={editItem?.trade_licence_no ?? ""} />}
              </div>
              {loaApplicable && (
                <div className="space-y-3">
                  <div className="flex gap-4">
                    {LOA_TYPES.map((t) => (
                      <label key={t} className="flex items-center gap-2 text-sm cursor-pointer select-none">
                        <input type="checkbox" className="h-4 w-4 rounded border-surface-border text-leaf-600"
                               checked={ticked[t]} onChange={(e) => setTicked((p) => ({ ...p, [t]: e.target.checked }))} />
                        {LOA_LABEL[t]}
                      </label>
                    ))}
                  </div>
                  {!LOA_TYPES.some((t) => ticked[t]) && !editItem?.loas.length && (
                    <p className="text-xs text-warning-600">
                      <input type="hidden" name="loa_pending" value="true" />
                      Nothing ticked: the party is saved with its LOA details missing, and fertilizer cannot be invoiced to it until they are entered.
                    </p>
                  )}
                  {LOA_TYPES.filter((t) => ticked[t]).map((t) => {
                    const pre = LOA_PREFIX[t];
                    const cur = loaOf(t);
                    return (
                      <div key={t} className="rounded-lg border border-surface-border bg-surface-subtle p-3 space-y-2">
                        <div className="flex items-center justify-between">
                          <p className="text-sm font-medium text-ink">{LOA_LABEL[t]} LOA</p>
                          {cur && (
                            <span className={cur.verification_status === "VERIFIED" ? "badge badge-green" : "badge badge-gold"}>
                              {cur.verification_status ?? "UNVERIFIED"}
                            </span>
                          )}
                        </div>
                        <div className="grid grid-cols-2 gap-3">
                          <Field id={`p-${pre}_number`} label="LOA number" error={fe[`${pre}_number`]}>
                            <input id={`p-${pre}_number`} name={`${pre}_number`} defaultValue={cur?.licence_number ?? ""} required
                                   className="input w-full font-mono uppercase" maxLength={6} placeholder={`${t[0]}05189`} />
                          </Field>
                          <Field id={`p-${pre}_issue_date`} label="Issue date" error={fe[`${pre}_issue_date`]}>
                            <input id={`p-${pre}_issue_date`} name={`${pre}_issue_date`} type="date" required
                                   defaultValue={cur?.valid_from ?? ""} className="input w-full" />
                          </Field>
                          <Field id={`p-${pre}_renewal_date`} label="Renewal date" error={fe[`${pre}_renewal_date`]}>
                            <input id={`p-${pre}_renewal_date`} name={`${pre}_renewal_date`} type="date"
                                   defaultValue={cur?.renewal_date ?? ""} className="input w-full" />
                          </Field>
                          <Field id={`p-${pre}_expiry_date`} label="Expiry date" error={fe[`${pre}_expiry_date`]}>
                            <input id={`p-${pre}_expiry_date`} name={`${pre}_expiry_date`} type="date" required
                                   defaultValue={cur?.valid_to ?? ""} className="input w-full" />
                          </Field>
                        </div>
                        {canVerify ? (
                          <label className="flex items-center gap-2 text-sm cursor-pointer select-none">
                            <input type="checkbox" name={`${pre}_verified`} value="true"
                                   defaultChecked={cur?.verification_status === "VERIFIED"}
                                   className="h-4 w-4 rounded border-surface-border text-leaf-600" />
                            Verified against the original LOA
                          </label>
                        ) : (
                          <p className="text-xs text-ink-muted">An admin verifies the LOA; a fertilizer sale needs a verified LOA. Changing the number or dates needs it verified again.</p>
                        )}
                      </div>
                    );
                  })}
                  <p className="text-xs text-ink-muted">Unticking a category removes its LOA from the party (it stays in the licence history).</p>
                </div>
              )}
            </Section>

            <Section title="GST">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-gstin" label="GSTIN" error={fe.gstin} className="col-span-2">
                  <input id="p-gstin" name="gstin" value={gstin} onChange={(e) => setGstin(e.target.value.toUpperCase())}
                         className="input w-full font-mono" placeholder="19AAAAA0000A1Z5" maxLength={15} />
                </Field>
                <Field id="p-gst_status" label="GST status">
                  <select id="p-gst_status" name="gst_status" defaultValue={editItem?.gst_status ?? "UNREGISTERED"} className="input w-full">
                    {["REGULAR", "COMPOSITION", "UNREGISTERED", "EXEMPT", "SUSPENDED", "CANCELLED"].map((s) => (
                      <option key={s} value={s}>{s}</option>
                    ))}
                  </select>
                </Field>
                <Field id="p-pan" label="PAN" error={fe.pan} hint={derivedPan ? "Taken from the GSTIN." : undefined}>
                  {derivedPan ? (
                    <input key="from-gstin" id="p-pan" value={derivedPan} readOnly className="input w-full font-mono bg-surface-subtle" />
                  ) : (
                    <input key="typed" id="p-pan" name="pan" defaultValue={editItem?.pan ?? ""} className="input w-full font-mono uppercase"
                           placeholder="AAAAA0000A" maxLength={10} />
                  )}
                </Field>
                <Field id="p-gst_concern_name" label="Concern name (as on GST)" error={fe.gst_concern_name}>
                  <input id="p-gst_concern_name" name="gst_concern_name" defaultValue={editItem?.gst_concern_name ?? ""} className="input w-full" />
                </Field>
                <Field id="p-gst_proprietor_name" label="Proprietor name (as on GST)" error={fe.gst_proprietor_name}>
                  <input id="p-gst_proprietor_name" name="gst_proprietor_name" defaultValue={editItem?.gst_proprietor_name ?? ""} className="input w-full" />
                </Field>
                <Field id="p-gst_address" label="Address (as on GST)" error={fe.gst_address} className="col-span-2">
                  <textarea id="p-gst_address" name="gst_address" defaultValue={editItem?.gst_address ?? ""} rows={2} className="input w-full" />
                </Field>
              </div>
            </Section>

            <Section title="Address">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-place_of_business" label="Place of business" error={fe.place_of_business} className="col-span-2"
                       hint="Where the shop really is, if that differs from the village on the documents.">
                  <input id="p-place_of_business" name="place_of_business" defaultValue={editItem?.place_of_business ?? ""} className="input w-full" />
                </Field>
                <Field id="p-addr_village" label="AT (village / town)" error={fe.addr_village}>
                  <input id="p-addr_village" name="addr_village" defaultValue={editItem?.addr_village ?? ""} className="input w-full" />
                </Field>
                <Field id="p-post_office" label="PO (post office)" error={fe.post_office}>
                  <input id="p-post_office" name="post_office" defaultValue={editItem?.post_office ?? ""} className="input w-full" />
                </Field>
                <Field id="p-police_station" label="PS (police station)" error={fe.police_station}>
                  <input id="p-police_station" name="police_station" defaultValue={editItem?.police_station ?? ""} className="input w-full" />
                </Field>
                <Field id="p-sub_division" label="Sub-division" error={fe.sub_division}>
                  <input id="p-sub_division" name="sub_division" defaultValue={editItem?.sub_division ?? ""} className="input w-full" />
                </Field>
                <Field id="p-district" label="District" error={fe.district} hint="Checked against a licence's approved districts.">
                  <input id="p-district" name="district" defaultValue={editItem?.district ?? ""} className="input w-full" />
                </Field>
                <Field id="p-pincode" label="PIN" error={fe.pincode}>
                  <input id="p-pincode" name="pincode" defaultValue={editItem?.pincode ?? ""} className="input w-full" inputMode="numeric" maxLength={6} />
                </Field>
                <Field id="p-state" label="State" error={fe.state}>
                  <input id="p-state" name="state" defaultValue={editItem?.state ?? ""} className="input w-full" placeholder="West Bengal" />
                </Field>
                <Field id="p-address" label="Street / landmark" error={fe.address}>
                  <input id="p-address" name="address" defaultValue={editItem?.address ?? ""} className="input w-full" />
                </Field>
              </div>
            </Section>

            <Section title="Contact and credit">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-phone" label="Phone" error={fe.phone}>
                  <input id="p-phone" name="phone" defaultValue={editItem?.phone ?? ""} className="input w-full" placeholder="9876543210" />
                </Field>
                <Field id="p-phone_contact" label="Whose number" error={fe.phone_contact}>
                  <input id="p-phone_contact" name="phone_contact" defaultValue={editItem?.phone_contact ?? ""} className="input w-full" placeholder="e.g. Proprietor" />
                </Field>
                <Field id="p-alt_phone" label="Second phone" error={fe.alt_phone}>
                  <input id="p-alt_phone" name="alt_phone" defaultValue={editItem?.alt_phone ?? ""} className="input w-full" />
                </Field>
                <Field id="p-alt_phone_contact" label="Whose number" error={fe.alt_phone_contact}>
                  <input id="p-alt_phone_contact" name="alt_phone_contact" defaultValue={editItem?.alt_phone_contact ?? ""} className="input w-full" placeholder="e.g. Shop manager" />
                </Field>
                <Field id="p-email" label="Email" error={fe.email} className="col-span-2">
                  <input id="p-email" name="email" type="email" defaultValue={editItem?.email ?? ""} className="input w-full" />
                </Field>
                <Field id="p-credit_limit" label="Credit limit (₹)" hint="0 = no limit set, sales are not checked" error={fe.credit_limit}>
                  <input id="p-credit_limit" name="credit_limit" type="number" min={0} step={100}
                         defaultValue={editItem?.credit_limit ?? 0} className="input w-full" />
                </Field>
                <Field id="p-credit_days" label="Credit days" error={fe.credit_days}>
                  <input id="p-credit_days" name="credit_days" type="number" min={0} max={365}
                         defaultValue={editItem?.credit_days ?? 0} className="input w-full" />
                </Field>
                <label className="col-span-2 flex items-center gap-2 text-sm cursor-pointer select-none">
                  <input type="checkbox" name="credit_cash_only" value="true" defaultChecked={editItem?.credit_cash_only ?? false} className="h-4 w-4 rounded border-surface-border text-leaf-600" />
                  Cash only: no credit for this party (the limit is ignored)
                </label>
              </div>
            </Section>

            {canVerify && editItem?.approval_status !== "APPROVED" && (
              <Section title="Approval">
                <label className="flex items-center gap-2 text-sm cursor-pointer select-none">
                  <input type="checkbox" name="approve_now" value="true" defaultChecked={editItem?.approval_status !== "REJECTED"}
                         className="h-4 w-4 rounded border-surface-border text-leaf-600" />
                  Approve this party when I save
                </label>
                <Field id="p-approval_note" label="Note" hint="Needed only if details or documents are missing (at least 10 characters).">
                  <input id="p-approval_note" name="approval_note" className="input w-full" placeholder="e.g. Papers seen, copies to follow" />
                </Field>
              </Section>
            )}
            {!canVerify && (
              <p className="text-xs text-ink-muted">
                {editItem ? "Any change except phone, email and contact names must be approved by an admin again." : "An admin approves the party before others can bill it."}
              </p>
            )}

            <div className="pt-2">
              {state.savedId && (
                <p role="alert" className="mb-3 rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-800">
                  {state.error} The party is already in the list: correct it here and press Save again. It will not be added twice.
                </p>
              )}
              <SubmitButton label={editItem ? "Update Party" : state.savedId ? "Save again" : "Add Party"} />
            </div>
          </form>
        </div>
      </div>
    </>
  );
}

// ─── Main Client Component ─────────────────────────────────────
export default function PartiesClient({ initialData, canVerify }: Props) {
  const router = useRouter();
  const [search, setSearch] = useState("");
  const [district, setDistrict] = useState("");
  const [subDivision, setSubDivision] = useState("");
  const [approval, setApproval] = useState("");
  const [fileOf, setFileOf] = useState<Party | null>(null);
  const [busy, startTransition] = useTransition();
  const [isOpen, setIsOpen] = useState(false);
  const [opened, setOpened] = useState(0);      // a fresh form each time: nothing of the last party may stay behind
  const [editItem, setEditItem] = useState<Party | null>(null);

  const openAdd = useCallback(() => { setEditItem(null); setOpened((x) => x + 1); setIsOpen(true); }, []);
  const openEdit = useCallback((p: Party) => { setEditItem(p); setOpened((x) => x + 1); setIsOpen(true); }, []);
  const closePanel = useCallback(() => setIsOpen(false), []);

  const handleArchive = async (id: string, name: string) => {
    if (!confirm(`Archive "${name}"? It will no longer appear in active lists.`)) return;
    const res = await archiveParty(id);
    if (res.success) {
      toast.success("Party archived");
      router.refresh();
    } else {
      toast.error(res.error ?? "Failed to archive");
    }
  };

  // complete parties are approved straight away; for the others a note is asked for and they are tried once more
  const handleApprove = (rows: Party[]) => startTransition(async () => {
    let approved = 0;
    let left = rows;
    const complete = rows.filter((p) => p.issues.length === 0);
    if (complete.length) {
      const r = await approveParties(complete.map((p) => p.id), "");
      if (!r.success) { toast.error(r.error); return; }
      approved = r.approved;
      left = rows.filter((p) => p.issues.length > 0);
    }
    if (left.length) {
      const what = left.length === 1 ? `${left[0].display_name ?? left[0].name}: ${left[0].issues.join(", ")}` : `${left.length} parties have details missing or a possible duplicate`;
      const note = window.prompt(`${what}.\nTo approve anyway, write why (at least 10 characters):`)?.trim();
      if (note) {
        const r = await approveParties(left.map((p) => p.id), note);
        if (!r.success) toast.error(r.error); else approved += r.approved;
      }
    }
    if (approved) toast.success(approved === 1 ? "Party approved" : `${approved} parties approved`);
    router.refresh();
  });

  const handleReject = (p: Party) => {
    const reason = window.prompt(`Reject "${p.display_name ?? p.name}"? Nobody can bill it any more.\nReason (at least 10 characters):`)?.trim();
    if (!reason) return;
    startTransition(async () => {
      const r = await rejectParty(p.id, reason);
      if (r.success) { toast.success("Party rejected"); router.refresh(); } else toast.error(r.error ?? "Could not reject");
    });
  };

  const districts = useMemo(
    () => Array.from(new Set(initialData.map((p) => p.district?.trim()).filter((d): d is string => !!d))).sort(),
    [initialData],
  );
  const subDivisions = useMemo(
    () => Array.from(new Set(initialData
      .filter((p) => !district || p.district?.trim() === district)
      .map((p) => p.sub_division?.trim()).filter((d): d is string => !!d))).sort(),
    [initialData, district],
  );

  const haystack = useMemo(() => new Map(initialData.map((p) => [p.id, partySearchText(p)])), [initialData]);
  const waiting = initialData.filter((p) => p.approval_status === "PENDING").length;
  const filtered = initialData.filter((p) =>
    (!approval || p.approval_status === approval) &&
    (!district || p.district?.trim() === district) &&
    (!subDivision || p.sub_division?.trim() === subDivision) &&
    matchesSearch(haystack.get(p.id) ?? "", search),
  );

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Parties</h1>
          <p className="page-subtitle">Customers, suppliers, retailers, C&F agents, FPOs</p>
        </div>
        <button onClick={openAdd} className="btn btn-primary inline-flex items-center gap-2">
          <Plus className="w-4 h-4" />
          Add Party
        </button>
      </div>

      <div className="flex flex-wrap items-center gap-3">
        <div className="relative w-full max-w-md">
          <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-ink-muted" />
          <input
            type="text"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Name, place, LOA, MFMS ID, GSTIN, PAN, phone…"
            className="w-full pl-9 pr-4 py-2 bg-white border border-surface-border rounded-lg text-sm focus:outline-none focus:ring-2 focus:ring-leaf-500/20 focus:border-leaf-500 placeholder:text-ink-faint shadow-sm"
            aria-label="Search parties"
          />
        </div>
        <select value={district} onChange={(e) => { setDistrict(e.target.value); setSubDivision(""); }}
                className="input w-48" aria-label="Filter by district">
          <option value="">All districts</option>
          {districts.map((d) => <option key={d} value={d}>{d}</option>)}
        </select>
        <select value={subDivision} onChange={(e) => setSubDivision(e.target.value)}
                className="input w-48" aria-label="Filter by sub-division">
          <option value="">All sub-divisions</option>
          {subDivisions.map((d) => <option key={d} value={d}>{d}</option>)}
        </select>
        <select value={approval} onChange={(e) => setApproval(e.target.value)} className="input w-56" aria-label="Filter by approval">
          <option value="">Any approval</option>
          <option value="PENDING">Waiting for approval ({waiting})</option>
          <option value="APPROVED">Approved</option>
          <option value="REJECTED">Rejected</option>
        </select>
        {canVerify && approval === "PENDING" && filtered.length > 0 && (
          <button onClick={() => handleApprove(filtered)} disabled={busy} className="btn-secondary">
            <Check className="h-4 w-4" /> {busy ? "Working…" : `Approve ${filtered.length} shown`}
          </button>
        )}
      </div>

      <div className="card overflow-hidden">
        <div className="overflow-x-auto">
          <table className="data-table">
            <thead>
              <tr>
                <th>Code</th>
                <th>Party</th>
                <th>Roles</th>
                <th>LOA</th>
                <th>Area</th>
                <th>GSTIN</th>
                <th>GST Status</th>
                <th className="text-right">Credit Limit</th>
                <th>Phone</th>
                <th className="text-right">Actions</th>
              </tr>
            </thead>
            <tbody>
              {filtered.length === 0 ? (
                <tr>
                  <td colSpan={10} className="py-16 text-center">
                    <Users className="mx-auto mb-3 h-10 w-10 text-ink-faint" />
                    <p className="text-sm font-medium text-ink">
                      {search || district || subDivision || approval ? "No parties match your filters" : "No parties yet"}
                    </p>
                    {!search && !district && !subDivision && !approval && (
                      <button onClick={openAdd} className="mt-3 text-xs text-leaf-600 hover:underline">
                        Add your first party
                      </button>
                    )}
                  </td>
                </tr>
              ) : (
                filtered.map((p) => (
                  <tr key={p.id}>
                    <td className="font-mono text-xs text-ink-muted">{p.code ?? "—"}</td>
                    <td>
                      <div className="font-medium text-ink">{p.display_name ?? p.name}</div>
                      {p.alias && <div className="text-xs text-ink-muted">{p.alias}</div>}
                      {p.gst_name && <div className="text-xs text-ink-muted">GST: {p.gst_name}</div>}
                      <ApprovalBadge party={p} />
                    </td>
                    <td>
                      <div className="flex flex-wrap gap-1">
                        {p.is_customer && <span className="badge badge-memo">Customer</span>}
                        {p.is_supplier && <span className="badge badge-navy">Supplier</span>}
                        {p.is_cf_agent && <span className="badge badge-gold">C&F</span>}
                        {p.is_transporter && <span className="badge badge-gray">Transport</span>}
                        {p.is_wholesaler_licensed && <span className="badge badge-green">Wholesale</span>}
                        {p.is_retailer_licensed && <span className="badge badge-green">Retail</span>}
                      </div>
                    </td>
                    <td>
                      {p.loa_applicable ? (
                        <div className="flex flex-wrap gap-1">
                          {p.loas.map((l) => <LoaBadge key={l.id} loa={l} />)}
                          {p.loas.length === 0 && <span className="badge badge-red">LOA details missing</span>}
                          {p.mfms_id && <span className="badge badge-gray font-mono" title="MFMS ID">{p.mfms_id}</span>}
                        </div>
                      ) : (
                        <span className="text-xs text-ink-muted">Non-LOA</span>
                      )}
                    </td>
                    <td className="text-xs text-ink-muted">
                      {[p.sub_division, p.district].filter(Boolean).join(", ") || "—"}
                      {p.place_of_business && <div>Shop at {p.place_of_business}</div>}
                    </td>
                    <td className="font-mono text-xs">{p.gstin ?? "—"}</td>
                    <td><GstBadge status={p.gst_status} /></td>
                    <td className="text-right tabular-nums text-ink-muted">{formatCurrency(p.credit_limit)}</td>
                    <td className="text-ink-muted">
                      <div>{p.phone ?? "—"}{p.phone_contact && <span className="text-xs"> ({p.phone_contact})</span>}</div>
                      {p.alt_phone && <div>{p.alt_phone}{p.alt_phone_contact && <span className="text-xs"> ({p.alt_phone_contact})</span>}</div>}
                    </td>
                    <td>
                      <div className="flex items-center justify-end gap-1">
                        {canVerify && p.approval_status !== "APPROVED" && (
                          <button onClick={() => handleApprove([p])} disabled={busy} title="Approve"
                                  className="p-1.5 rounded hover:bg-surface-subtle text-leaf-600" aria-label={`Approve ${p.name}`}>
                            <Check className="w-4 h-4" />
                          </button>
                        )}
                        {canVerify && p.approval_status !== "REJECTED" && (
                          <button onClick={() => handleReject(p)} disabled={busy} title="Reject"
                                  className="p-1.5 rounded hover:bg-danger-50 text-ink-muted hover:text-danger-600" aria-label={`Reject ${p.name}`}>
                            <Ban className="w-4 h-4" />
                          </button>
                        )}
                        <button onClick={() => setFileOf(p)} title="Documents and history"
                                className="p-1.5 rounded hover:bg-surface-subtle text-ink-muted hover:text-ink" aria-label={`Documents and history of ${p.name}`}>
                          <FileText className="w-4 h-4" />
                        </button>
                        <button
                          onClick={() => openEdit(p)}
                          className="p-1.5 rounded hover:bg-surface-subtle text-ink-muted hover:text-ink transition-colors"
                          aria-label={`Edit ${p.name}`}
                        >
                          <Pencil className="w-4 h-4" />
                        </button>
                        <button
                          onClick={() => handleArchive(p.id, p.display_name ?? p.name)}
                          className="p-1.5 rounded hover:bg-danger-50 text-ink-muted hover:text-danger-600 transition-colors"
                          aria-label={`Archive ${p.name}`}
                        >
                          <Archive className="w-4 h-4" />
                        </button>
                      </div>
                    </td>
                  </tr>
                ))
              )}
            </tbody>
          </table>
        </div>
        {filtered.length > 0 && (
          <div className="border-t border-surface-border px-4 py-3 text-xs text-ink-muted">
            {filtered.length} of {initialData.length} parties
          </div>
        )}
      </div>

      {fileOf && <PartyFilePanel key={fileOf.id} party={fileOf} isAdmin={canVerify} onClose={() => setFileOf(null)} />}
      <PartySlideOver key={opened} isOpen={isOpen} editItem={editItem} onClose={closePanel} canVerify={canVerify} />
    </div>
  );
}
