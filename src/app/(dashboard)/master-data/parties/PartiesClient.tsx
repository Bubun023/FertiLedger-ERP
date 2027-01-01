"use client";
// PartiesClient.tsx — interactive client component for Parties master data.
// Slide-over add/edit panel (what the party is, name, licences, address, phone, GST, credit; the rest under More details),
// list with display names, LOA badges and area filters.

import { istToday } from "@/lib/ist";
import { useState, useEffect, useCallback, useMemo, useRef, useTransition } from "react";
import { useRouter } from "next/navigation";
import { useFormState, useFormStatus } from "react-dom";
import { toast } from "sonner";
import { Plus, Search, X, Users, Check, Ban, FileText, ChevronDown } from "lucide-react";
import {
  addParty,
  updateParty,
  approveParties,
  rejectParty,
  type PartyFormState,
  type PartyRecord,
  type PartyLoa,
} from "@/actions/parties";
import { formatCurrency } from "@/lib/utils";
import {
  BUYER_KINDS, LOA_LABEL, LOA_SLOTS, fmsIdText, fmsIdsOf, inSlot, matchesSearch, panFromGstin, partyDisplayName, partyGstName, partyRoles,
  partySearchText, type LoaSlot,
} from "@/lib/party-master";
import PartyFilePanel from "./PartyFilePanel";
import { MasterActions } from "@/components/entries/EntryActions";
import ArchivedToggle from "@/components/entries/ArchivedToggle";
import type { EntryRight } from "@/lib/entries";

type Party = PartyRecord;

interface Props {
  right: EntryRight;
  /** the list shows what was archived */
  archived: boolean;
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
  const expired = loa.status === "EXPIRED" || (loa.valid_to != null && loa.valid_to < istToday());
  const cls = expired ? "badge badge-red" : loa.verification_status === "VERIFIED" ? "badge badge-green" : "badge badge-gold";
  const title = `${LOA_LABEL[loa.licence_type] ?? loa.licence_type} licence, ${expired ? "expired" : (loa.verification_status ?? "UNVERIFIED").toLowerCase()}` +
    (loa.valid_to ? `, valid to ${loa.valid_to}` : "");
  const level = loa.loa_level ? { WHOLESALE: "Wholesale", RETAIL: "Retail", BOTH: "Wholesale + retail" }[loa.loa_level] : null;
  return <span className={cls} title={title}><span className="font-mono">{loa.licence_number}</span>{level && <span className="ml-1">{level}</span>}</span>;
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

// ─── Tick with an explanation ──────────────────────────────────
function Tick({ name, label, note, checked, onChange }: {
  name: string; label: string; note?: string; checked: boolean; onChange: (v: boolean) => void;
}) {
  return (
    <label className={`flex cursor-pointer select-none items-start gap-2 rounded-lg border p-2.5 text-sm ${checked ? "border-leaf-500 bg-leaf-50" : "border-surface-border"}`}>
      <input type="checkbox" className="mt-0.5 h-4 w-4 rounded border-surface-border text-leaf-600 focus:ring-leaf-500"
             checked={checked} onChange={(e) => onChange(e.target.checked)} />
      <input type="hidden" name={name} value={checked ? "true" : "false"} />
      <span><span className="font-medium text-ink">{label}</span>{note && <span className="block text-xs text-ink-muted">{note}</span>}</span>
    </label>
  );
}

// ─── One licence: the number is always there, the dates open when it is typed ───
function LicenceBox({ slot, current, number, onNumber, fe, canVerify, fmsId }: {
  slot: LoaSlot; current?: PartyLoa; number: string; onNumber: (v: string) => void; fe: Record<string, string[]>; canVerify: boolean;
  /** fertilizer only: the FMS ID that goes with this licence */
  fmsId?: string;
}) {
  const pre = slot.prefix;
  const fmsName = slot.level === "RETAIL" ? "mfms_retail" : "mfms_wholesale";
  const date = (key: "issue_date" | "expiry_date" | "renewal_date", label: string, value: string | null | undefined, required: boolean) => (
    <Field id={`p-${pre}_${key}`} label={label} error={fe[`${pre}_${key}`]}>
      <input id={`p-${pre}_${key}`} name={`${pre}_${key}`} type="date" required={required} defaultValue={value ?? ""} className="input w-full" />
    </Field>
  );
  return (
    <div className={number ? "space-y-3 rounded-lg border border-leaf-500 bg-leaf-50 p-3" : ""}>
      <div className={fmsId === undefined ? "" : "grid grid-cols-2 gap-3"}>
        <Field id={`p-${pre}_number`} error={fe[`${pre}_number`]}
               label={<>{slot.label} number{current && number && (
                 <span className={`ml-2 ${current.verification_status === "VERIFIED" ? "badge badge-green" : "badge badge-gold"}`}>
                   {current.verification_status === "VERIFIED" ? "Verified" : "Not verified"}
                 </span>)}</>}>
          <input id={`p-${pre}_number`} name={`${pre}_number`} value={number} onChange={(e) => onNumber(e.target.value.toUpperCase())}
                 className="input w-full font-mono" maxLength={6} placeholder={`e.g. ${slot.type[0]}05189`} />
        </Field>
        {fmsId !== undefined && slot.level && (
          <Field id={`p-${fmsName}`} error={fe[fmsName]}
                 label={<>{slot.level === "RETAIL" ? "Retail" : "Wholesale"} FMS ID{number.trim() && <span className="text-danger-600"> *</span>}</>}>
            <input id={`p-${fmsName}`} name={fmsName} defaultValue={fmsId} className="input w-full font-mono" inputMode="numeric" maxLength={7} placeholder="e.g. 1234567" />
          </Field>
        )}
      </div>
      {number.trim() !== "" && (
        <>
          <div className="grid grid-cols-3 gap-3">
            {date("issue_date", "Issued on *", current?.valid_from, true)}
            {date("expiry_date", "Valid till *", current?.valid_to, true)}
            {date("renewal_date", "Renewed on", current?.renewal_date, false)}
          </div>
          {canVerify && (
            <label className="flex cursor-pointer select-none items-center gap-2 text-sm">
              <input type="checkbox" name={`${pre}_verified`} value="true" defaultChecked={current?.verification_status === "VERIFIED"}
                     className="h-4 w-4 rounded border-surface-border text-leaf-600" />
              I have checked the original paper
            </label>
          )}
        </>
      )}
    </div>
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
const MORE_FIELDS = ["code", "alias", "address", "place_of_business", "phone_contact", "alt_phone", "alt_phone_contact", "email"];

type Preview = { name: string; proprietor_name: string; addr_village: string; mfms_id: string; loa_applicable: boolean;
                 loas: { type: string; number: string }[];
                 gstin: string; gst_concern_name: string; gst_proprietor_name: string };

function previewFrom(p: Party | null): Preview {
  return {
    name: p?.name ?? "", proprietor_name: p?.proprietor_name ?? "", addr_village: p?.addr_village ?? "",
    mfms_id: fmsIdText(p?.mfms_id, p?.mfms_id_retail), loa_applicable: p?.loa_applicable ?? false,
    loas: (p?.loas ?? []).map((l) => ({ type: l.licence_type, number: l.licence_number })),
    gstin: p?.gstin ?? "", gst_concern_name: p?.gst_concern_name ?? "", gst_proprietor_name: p?.gst_proprietor_name ?? "",
  };
}

function PartySlideOver({ isOpen, editItem, onClose, canVerify }: {
  isOpen: boolean; editItem: Party | null; onClose: () => void; canVerify: boolean;
}) {
  const router = useRouter();
  const formRef = useRef<HTMLFormElement>(null);

  // the panel is mounted afresh each time it is opened (key), so the first values are those of the party
  const [roles, setRoles] = useState(editItem ? partyRoles(editItem)
    : { is_customer: true, is_supplier: false, is_cf_agent: false, is_transporter: false });
  const auth = editItem?.fert_authorization ?? "";
  const [kind, setKind] = useState<string>(editItem?.is_distributor ? "DISTRIBUTOR" : BUYER_KINDS.some(([k]) => k === auth) ? auth : "SHOP");
  const [shop, setShop] = useState({
    is_retailer_licensed: !!editItem && (editItem.is_retailer_licensed || ["RETAILER", "WHOLESALE_RETAIL"].includes(auth)),
    is_wholesaler_licensed: !!editItem && (editItem.is_wholesaler_licensed || ["WHOLESALER", "WHOLESALE_RETAIL"].includes(auth)),
  });
  const fms = editItem ? fmsIdsOf(editItem) : { wholesale: "", retail: "" };
  const loaOf = (slot: LoaSlot) => editItem?.loas.find((l) => inSlot(slot, l, auth));
  const [numbers, setNumbers] = useState<Record<string, string>>(() => Object.fromEntries(LOA_SLOTS.map((x) => [x.prefix, loaOf(x)?.licence_number ?? ""])));
  const [noLicence, setNoLicence] = useState(
    editItem?.loa_applicable && editItem.loas.length === 0 ? "PENDING" : editItem?.verification_mode === "LOA" ? "" : editItem?.verification_mode ?? "");
  const [gstin, setGstin] = useState(editItem?.gstin ?? "");
  const [gstStatus, setGstStatus] = useState(editItem?.gst_status ?? "UNREGISTERED");
  const [preview, setPreview] = useState<Preview>(previewFrom(editItem));
  const [more, setMore] = useState(false);

  const licensed = LOA_SLOTS.some((x) => numbers[x.prefix]?.trim());
  // a transporter or an agent has no dealer licence; what is on file stays visible
  const showLicences = roles.is_customer || roles.is_supplier || !!editItem?.loas.length || !!editItem?.mfms_id;

  const askTradeLicence = showLicences && !licensed && roles.is_customer && noLicence === "TRADE_LICENCE_PAN";

  // a licence number says what the shop is
  const setNumber = (slot: LoaSlot, v: string) => {
    setNumbers((n) => ({ ...n, [slot.prefix]: v }));
    if (v && slot.level) setShop((x) => ({ ...x, [slot.level === "RETAIL" ? "is_retailer_licensed" : "is_wholesaler_licensed"]: true }));
  };
  const typeGstin = (v: string) => {
    setGstin(v.toUpperCase());
    setGstStatus((x) => (v.trim() && x === "UNREGISTERED" ? "REGULAR" : !v.trim() && x === "REGULAR" ? "UNREGISTERED" : x));
  };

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
  const derivedPan = panFromGstin(gstin);

  // live display-name preview, read straight from the form
  const refreshPreview = () => {
    const f = formRef.current;
    if (!f) return;
    const fd = new FormData(f);
    const s = (k: string) => String(fd.get(k) ?? "");
    setPreview({
      name: s("name"), proprietor_name: s("proprietor_name"), addr_village: s("addr_village"), mfms_id: fmsIdText(s("mfms_wholesale"), s("mfms_retail")),
      loa_applicable: LOA_SLOTS.some((x) => s(`${x.prefix}_number`).trim()),
      loas: LOA_SLOTS.map((x) => ({ type: x.type, number: s(`${x.prefix}_number`) })),
      gstin: s("gstin"), gst_concern_name: s("gst_concern_name"), gst_proprietor_name: s("gst_proprietor_name"),
    });
  };
  // the numbers are kept in state: recompute after they are rendered
  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { refreshPreview(); }, [numbers, gstin]);
  // a mistake in a closed part of the form must be seen
  useEffect(() => { if (MORE_FIELDS.some((k) => state.fieldErrors?.[k])) setMore(true); }, [state]);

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
            {displayName && (
              <div className="rounded-lg bg-surface-subtle px-3 py-2">
                <p className="text-xs text-ink-muted">Shown in lists and pickers as</p>
                <p className="font-medium text-ink break-words">{displayName || "—"}</p>
                <p className="mt-1 text-xs text-ink-muted">Invoice: Bill to <span className="text-ink">{gstName ?? (displayName || "—")}</span></p>
              </div>
            )}

            <Section title="What is this party?">
              <div className="grid grid-cols-2 gap-2">
                <Tick name="is_customer" label="Customer" note="We sell to them" checked={roles.is_customer} onChange={(v) => setRoles((x) => ({ ...x, is_customer: v }))} />
                <Tick name="is_supplier" label="Supplier" note="We buy from them" checked={roles.is_supplier} onChange={(v) => setRoles((x) => ({ ...x, is_supplier: v }))} />
                <Tick name="is_cf_agent" label="C&F agent" note="Keeps stock for the company" checked={roles.is_cf_agent} onChange={(v) => setRoles((x) => ({ ...x, is_cf_agent: v }))} />
                <Tick name="is_transporter" label="Transporter" note="Carries our goods" checked={roles.is_transporter} onChange={(v) => setRoles((x) => ({ ...x, is_transporter: v }))} />
              </div>
              <p className="text-xs text-ink-muted">Tick all that apply.</p>
              {fe.roles && <p className="form-error">{fe.roles[0]}</p>}
              <input type="hidden" name="buyer_kind" value={kind} />
              {roles.is_supplier && (
                <Field id="p-supplier_kind" label="What kind of supplier?" hint="Used in Purchase Analytics">
                  <select id="p-supplier_kind" name="supplier_kind" defaultValue={editItem?.supplier_kind ?? ""} className="input w-full">
                    <option value="">Choose…</option>
                    <option value="COMPANY">Company (makes or imports the goods)</option>
                    <option value="WHOLESALER">Another wholesaler</option>
                  </select>
                </Field>
              )}
              {roles.is_customer && (
                <>
                  <Field id="p-buyer_kind" label="What kind of customer?">
                    <select id="p-buyer_kind" value={kind} onChange={(e) => setKind(e.target.value)} className="input w-full">
                      {BUYER_KINDS.map(([k, label]) => <option key={k} value={k}>{label}</option>)}
                    </select>
                  </Field>
                  {kind === "DISTRIBUTOR" && (
                    <p className="text-xs text-ink-muted">Sells to other shops in its own area. Fertilizer can be invoiced only on its valid, checked <strong>wholesale</strong> licence.</p>
                  )}
                  {kind === "SHOP" && (
                    <div>
                      <p className="form-label">The shop is a</p>
                      <div className="grid grid-cols-2 gap-2">
                        <Tick name="is_retailer_licensed" label="Retailer" note="Sells to farmers" checked={shop.is_retailer_licensed} onChange={(v) => setShop((x) => ({ ...x, is_retailer_licensed: v }))} />
                        <Tick name="is_wholesaler_licensed" label="Wholesaler" note="Sells to other shops" checked={shop.is_wholesaler_licensed} onChange={(v) => setShop((x) => ({ ...x, is_wholesaler_licensed: v }))} />
                      </div>
                      <p className="mt-1 text-xs text-ink-muted">Tick both if it is both.</p>
                      {fe.shop && <p className="form-error">{fe.shop[0]}</p>}
                    </div>
                  )}
                </>
              )}
            </Section>

            <Section title="Name">
              <Field id="p-name" label={<>{roles.is_customer && kind !== "SHOP" && kind !== "DISTRIBUTOR" ? "Name" : "Shop / company name"} <span className="text-danger-600">*</span></>} error={fe.name}
                     hint={showLicences ? "As written on the licence, if there is one." : undefined}>
                <input id="p-name" name="name" defaultValue={editItem?.name ?? ""} className="input w-full" required placeholder="e.g. Maa Tara Traders" />
              </Field>
              <Field id="p-proprietor_name" label="Owner's name" error={fe.proprietor_name} hint="Leave blank for a company.">
                <input id="p-proprietor_name" name="proprietor_name" defaultValue={editItem?.proprietor_name ?? ""} className="input w-full" placeholder="e.g. Ramesh Ghosh" />
              </Field>
            </Section>

            {showLicences ? (
              <Section title="Licences">
                <p className="text-xs text-ink-muted">Fill in only the licences this party has and leave the others blank. A shop that is wholesaler and retailer has two separate fertilizer licence numbers.</p>
                <p className="text-xs text-ink-muted">Each fertilizer licence has its own FMS (MFMS) ID, 6 or 7 digits.</p>
                {LOA_SLOTS.map((x) => (
                  <LicenceBox key={x.prefix} slot={x} current={loaOf(x)} number={numbers[x.prefix] ?? ""} onNumber={(v) => setNumber(x, v)} fe={fe} canVerify={canVerify}
                              fmsId={x.level === "WHOLESALE" ? fms.wholesale : x.level === "RETAIL" ? fms.retail : undefined} />
                ))}
                {licensed && !canVerify && (
                  <p className="text-xs text-ink-muted">An admin checks the papers afterwards. Fertilizer can be invoiced only after that.</p>
                )}
                {!licensed && roles.is_customer && (
                  <Field id="p-no_licence" label="No licence number? Say why" error={fe.verification_mode ?? fe.loa_applicable}
                         hint={noLicence === "PENDING" ? "Saved now, numbers later. Fertilizer cannot be invoiced until then." : undefined}>
                    <select id="p-no_licence" name="no_licence" value={noLicence} onChange={(e) => setNoLicence(e.target.value)} className="input w-full">
                      <option value="">Choose…</option>
                      <option value="PENDING">Has a licence, papers not received yet</option>
                      <option value="TRADE_LICENCE_PAN">No licence: checked with trade licence and PAN</option>
                      <option value="AADHAAR_PAN">No licence: checked with Aadhaar and PAN</option>
                    </select>
                  </Field>
                )}
                {askTradeLicence && (
                  <Field id="p-trade_licence_no" label="Trade licence number" error={fe.trade_licence_no}>
                    <input id="p-trade_licence_no" name="trade_licence_no" defaultValue={editItem?.trade_licence_no ?? ""} className="input w-full" />
                  </Field>
                )}
                {!licensed && !roles.is_customer && <input type="hidden" name="no_licence" value={noLicence} />}
              </Section>
            ) : <input type="hidden" name="no_licence" value={noLicence} />}
            {!askTradeLicence && <input type="hidden" name="trade_licence_no" defaultValue={editItem?.trade_licence_no ?? ""} />}

            <Section title="Address and phone">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-addr_village" label="Village / town" error={fe.addr_village}>
                  <input id="p-addr_village" name="addr_village" defaultValue={editItem?.addr_village ?? ""} className="input w-full" />
                </Field>
                <Field id="p-post_office" label="Post office" error={fe.post_office}>
                  <input id="p-post_office" name="post_office" defaultValue={editItem?.post_office ?? ""} className="input w-full" />
                </Field>
                <Field id="p-police_station" label="Police station" error={fe.police_station}>
                  <input id="p-police_station" name="police_station" defaultValue={editItem?.police_station ?? ""} className="input w-full" />
                </Field>
                <Field id="p-sub_division" label="Sub-division" error={fe.sub_division}>
                  <input id="p-sub_division" name="sub_division" defaultValue={editItem?.sub_division ?? ""} className="input w-full" />
                </Field>
                <Field id="p-district" label="District" error={fe.district}>
                  <input id="p-district" name="district" defaultValue={editItem?.district ?? ""} className="input w-full" />
                </Field>
                <Field id="p-pincode" label="PIN code" error={fe.pincode}>
                  <input id="p-pincode" name="pincode" defaultValue={editItem?.pincode ?? ""} className="input w-full" inputMode="numeric" maxLength={6} />
                </Field>
                <Field id="p-state" label="State" error={fe.state}>
                  <input id="p-state" name="state" defaultValue={editItem?.state ?? ""} className="input w-full" placeholder="West Bengal" />
                </Field>
                <Field id="p-phone" label="Phone" error={fe.phone}>
                  <input id="p-phone" name="phone" defaultValue={editItem?.phone ?? ""} className="input w-full" inputMode="tel" placeholder="9876543210" />
                </Field>
              </div>
            </Section>

            <Section title="GST and PAN">
              <div className="grid grid-cols-2 gap-3">
                <Field id="p-gstin" label="GSTIN" error={fe.gstin} className="col-span-2" hint={gstin ? undefined : "Leave blank if the party has no GST registration."}>
                  <input id="p-gstin" name="gstin" value={gstin} onChange={(e) => typeGstin(e.target.value)}
                         className="input w-full font-mono" placeholder="19AAAAA0000A1Z5" maxLength={15} />
                </Field>
                <Field id="p-pan" label="PAN" error={fe.pan} hint={derivedPan ? "Taken from the GSTIN." : undefined}>
                  {derivedPan ? (
                    <input key="from-gstin" id="p-pan" value={derivedPan} readOnly className="input w-full font-mono bg-surface-subtle" />
                  ) : (
                    <input key="typed" id="p-pan" name="pan" defaultValue={editItem?.pan ?? ""} className="input w-full font-mono uppercase"
                           placeholder="AAAAA0000A" maxLength={10} />
                  )}
                </Field>
                <Field id="p-gst_status" label="GST status">
                  <select id="p-gst_status" name="gst_status" value={gstStatus} onChange={(e) => setGstStatus(e.target.value)} className="input w-full">
                    {[["REGULAR", "Regular"], ["COMPOSITION", "Composition"], ["UNREGISTERED", "Not registered"], ["EXEMPT", "Exempt"], ["SUSPENDED", "Suspended"], ["CANCELLED", "Cancelled"]].map(([k, label]) => (
                      <option key={k} value={k}>{label}</option>
                    ))}
                  </select>
                </Field>
              </div>
              {gstin || editItem?.gst_concern_name || editItem?.gst_proprietor_name || editItem?.gst_address ? (
                <div className="grid grid-cols-2 gap-3">
                  <Field id="p-gst_concern_name" label="Shop name on the GST certificate" error={fe.gst_concern_name} className="col-span-2" hint="Printed on the invoice. Blank = the name above.">
                    <input id="p-gst_concern_name" name="gst_concern_name" defaultValue={editItem?.gst_concern_name ?? ""} className="input w-full" />
                  </Field>
                  <Field id="p-gst_proprietor_name" label="Owner's name on the GST certificate" error={fe.gst_proprietor_name} className="col-span-2">
                    <input id="p-gst_proprietor_name" name="gst_proprietor_name" defaultValue={editItem?.gst_proprietor_name ?? ""} className="input w-full" />
                  </Field>
                  <Field id="p-gst_address" label="Address on the GST certificate" error={fe.gst_address} className="col-span-2">
                    <textarea id="p-gst_address" name="gst_address" defaultValue={editItem?.gst_address ?? ""} rows={2} className="input w-full" />
                  </Field>
                </div>
              ) : null}
            </Section>

            {roles.is_customer ? (
              <Section title="Credit">
                <div className="grid grid-cols-2 gap-3">
                  <Field id="p-credit_limit" label="Credit limit (₹)" hint="0 = no limit. Over the limit you only get a warning." error={fe.credit_limit}>
                    <input id="p-credit_limit" name="credit_limit" type="number" min={0} step={100} defaultValue={editItem?.credit_limit ?? 0} className="input w-full" />
                  </Field>
                  <Field id="p-credit_days" label="Days to pay" error={fe.credit_days}>
                    <input id="p-credit_days" name="credit_days" type="number" min={0} max={365} defaultValue={editItem?.credit_days ?? 0} className="input w-full" />
                  </Field>
                  <label className="col-span-2 flex items-center gap-2 text-sm cursor-pointer select-none">
                    <input type="checkbox" name="credit_cash_only" value="true" defaultChecked={editItem?.credit_cash_only ?? false} className="h-4 w-4 rounded border-surface-border text-leaf-600" />
                    Cash only, no credit for this party
                  </label>
                </div>
              </Section>
            ) : (
              <>
                <input type="hidden" name="credit_limit" defaultValue={editItem?.credit_limit ?? 0} />
                <input type="hidden" name="credit_days" defaultValue={editItem?.credit_days ?? 0} />
                <input type="hidden" name="credit_cash_only" defaultValue={String(editItem?.credit_cash_only ?? false)} />
              </>
            )}

            <button type="button" onClick={() => setMore((x) => !x)} aria-expanded={more} aria-controls="p-more"
                    className="flex w-full items-center justify-between rounded-lg border border-surface-border px-3 py-2 text-sm font-medium text-ink hover:bg-surface-subtle">
              <span>More details <span className="font-normal text-ink-muted">(code, second phone, email…)</span></span>
              <ChevronDown className={`h-4 w-4 transition-transform ${more ? "rotate-180" : ""}`} />
            </button>
            <div id="p-more" className={more ? "grid grid-cols-2 gap-3" : "hidden"}>
              <Field id="p-code" label="Party code" error={fe.code}>
                <input id="p-code" name="code" defaultValue={editItem?.code ?? ""} className="input w-full" placeholder="e.g. RT001" />
              </Field>
              <Field id="p-alias" label="Short name" error={fe.alias}>
                <input id="p-alias" name="alias" defaultValue={editItem?.alias ?? ""} className="input w-full" />
              </Field>
              <Field id="p-phone_contact" label="Phone belongs to" error={fe.phone_contact}>
                <input id="p-phone_contact" name="phone_contact" defaultValue={editItem?.phone_contact ?? ""} className="input w-full" placeholder="e.g. Owner" />
              </Field>
              <Field id="p-email" label="Email" error={fe.email}>
                <input id="p-email" name="email" type="text" inputMode="email" defaultValue={editItem?.email ?? ""} className="input w-full" />
              </Field>
              <Field id="p-alt_phone" label="Second phone" error={fe.alt_phone}>
                <input id="p-alt_phone" name="alt_phone" defaultValue={editItem?.alt_phone ?? ""} className="input w-full" inputMode="tel" />
              </Field>
              <Field id="p-alt_phone_contact" label="Second phone belongs to" error={fe.alt_phone_contact}>
                <input id="p-alt_phone_contact" name="alt_phone_contact" defaultValue={editItem?.alt_phone_contact ?? ""} className="input w-full" placeholder="e.g. Shop manager" />
              </Field>
              <Field id="p-address" label="Street / landmark" error={fe.address} className="col-span-2">
                <input id="p-address" name="address" defaultValue={editItem?.address ?? ""} className="input w-full" />
              </Field>
              <Field id="p-place_of_business" label="Shop address, if different" error={fe.place_of_business} className="col-span-2" hint="Only if the shop is not in the village written above.">
                <input id="p-place_of_business" name="place_of_business" defaultValue={editItem?.place_of_business ?? ""} className="input w-full" />
              </Field>
            </div>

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
export default function PartiesClient({ initialData, canVerify, right, archived }: Props) {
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

      <ArchivedToggle archived={archived} />

      <div className="flex flex-wrap items-center gap-3">
        <div className="relative w-full max-w-md">
          <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-ink-muted" />
          <input
            type="text"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Name, place, licence, FMS ID, GSTIN, PAN, phone…"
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
                <th>What they are</th>
                <th>Licences</th>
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
                      {search || district || subDivision || approval ? "No parties match your filters" : archived ? "Nothing is archived" : "No parties yet"}
                    </p>
                    {!search && !archived && !district && !subDivision && !approval && (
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
                        {p.is_distributor && <span className="badge badge-navy">Distributor</span>}
                        {p.is_wholesaler_licensed && !p.is_distributor && <span className="badge badge-green">Wholesaler</span>}
                        {p.is_retailer_licensed && <span className="badge badge-green">Retailer</span>}
                      </div>
                    </td>
                    <td>
                      {p.loa_applicable ? (
                        <div className="flex flex-wrap gap-1">
                          {p.loas.map((l) => <LoaBadge key={l.id} loa={l} />)}
                          {p.loas.length === 0 && <span className="badge badge-red">Licence numbers missing</span>}
                          {p.mfms_id && <span className="badge badge-gray font-mono" title="FMS (MFMS) ID">FMS {fmsIdText(p.mfms_id, p.mfms_id_retail)}</span>}
                        </div>
                      ) : (
                        <span className="text-xs text-ink-muted">No licence</span>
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
                        <MasterActions type="parties" id={p.id} name={p.display_name ?? p.name} active={p.is_active} createdAt={p.created_at} right={right} onEdit={() => openEdit(p)} />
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
