"use client";
// LicencesClient.tsx — interactive client for Licences master data.
// Expiry highlighting: RED if expired, AMBER ≤30 days, GREEN if valid.

import { useState, useEffect, useCallback } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useFormState, useFormStatus } from "react-dom";
import { toast } from "sonner";
import { Plus, Search, X, FileCheck, AlertTriangle } from "lucide-react";
import {
  addLicence,
  updateLicence,
  type LicenceFormState,
} from "@/actions/licences";
import { formatDate, daysUntil } from "@/lib/utils";
import { MasterActions } from "@/components/entries/EntryActions";
import ArchivedToggle from "@/components/entries/ArchivedToggle";
import type { EntryRight } from "@/lib/entries";

// ─── Types ─────────────────────────────────────────────────────
type Licence = {
  id: string;
  licence_number: string;
  licence_type: string;
  entity_type: string;
  entity_id: string | null;
  valid_from: string;
  valid_to: string;
  issuing_authority: string | null;
  approved_premises: string | null;
  renewal_reminder_days: number;
  is_loa: boolean;
  approved_categories: string[];
  approved_districts: string[] | null;
  verification_status: string;
  status: string;
  is_active: boolean;
  created_at: string;
};

type PartyOption = { id: string; name: string };

interface Props {
  initialData: Licence[];
  parties: PartyOption[];
  locations: PartyOption[];
  right: EntryRight;
  archived: boolean;
}

// ─── Expiry Cell ───────────────────────────────────────────────
function ExpiryCell({ validTo }: { validTo: string }) {
  const days = daysUntil(validTo);
  if (days === null) return <span className="text-ink-muted">{formatDate(validTo)}</span>;

  if (days < 0) {
    return (
      <div className="flex items-center gap-1.5">
        <span className="font-medium text-danger-600">{formatDate(validTo)}</span>
        <span className="badge badge-red">Expired</span>
      </div>
    );
  }
  if (days <= 30) {
    return (
      <div className="flex items-center gap-1.5">
        <span className="font-medium text-warning-600">{formatDate(validTo)}</span>
        <span className="badge badge-gold">{days}d left</span>
      </div>
    );
  }
  return (
    <div className="flex items-center gap-1.5">
      <span className="text-ink">{formatDate(validTo)}</span>
      <span className="badge badge-green">{days}d left</span>
    </div>
  );
}

// ─── Status Badge ──────────────────────────────────────────────
function StatusBadge({ status }: { status: string }) {
  const map: Record<string, string> = {
    ACTIVE:          "badge badge-green",
    EXPIRED:         "badge badge-red",
    SUSPENDED:       "badge badge-gold",
    CANCELLED:       "badge badge-red",
    PENDING_RENEWAL: "badge badge-memo",
  };
  return <span className={map[status] ?? "badge badge-gray"}>{status.replace(/_/g, " ")}</span>;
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

// ─── Slide-over Form ───────────────────────────────────────────
const INIT: LicenceFormState = {};

function LicenceSlideOver({
  isOpen,
  editItem,
  onClose,
  parties,
  locations,
}: {
  isOpen: boolean;
  editItem: Licence | null;
  onClose: () => void;
  parties: PartyOption[];
  locations: PartyOption[];
}) {
  const router = useRouter();
  // Which entity the licence belongs to; a PARTY licence needs the party picked.
  const [entityType, setEntityType] = useState(editItem?.entity_type ?? "ORGANISATION");
  useEffect(() => {
    setEntityType(editItem?.entity_type ?? "ORGANISATION");
  }, [editItem, isOpen]);
  const boundAction = editItem ? updateLicence.bind(null, editItem.id) : addLicence;
  const [state, formAction] = useFormState(boundAction, INIT);

  useEffect(() => {
    if (state.success) {
      toast.success(editItem ? "Licence updated" : "Licence added");
      router.refresh();
      onClose();
    }
    if (state.error) toast.error(state.error);
  }, [state]);

  const fe = state.fieldErrors ?? {};

  return (
    <>
      {isOpen && (
        <div className="fixed inset-0 bg-black/20 z-40" onClick={onClose} aria-hidden="true" />
      )}
      <div
        className={`fixed inset-y-0 right-0 w-[480px] max-w-full bg-white shadow-xl z-50 flex flex-col transform transition-transform duration-300 ${isOpen ? "translate-x-0" : "translate-x-full"}`}
        role="dialog"
        aria-modal="true"
        aria-label={editItem ? "Edit Licence" : "Add Licence"}
      >
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border shrink-0">
          <h2 className="text-base font-semibold text-ink">
            {editItem ? "Edit Licence" : "Add Licence"}
          </h2>
          <button onClick={onClose} className="p-1 rounded-md hover:bg-surface-subtle text-ink-muted" aria-label="Close">
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="flex-1 overflow-y-auto px-6 py-5">
          <form key={`${editItem?.id ?? "new"}-${isOpen}`} action={formAction} className="space-y-4">
            <div>
              <label className="form-label" htmlFor="lic-no">
                Licence Number <span className="text-danger-600">*</span>
              </label>
              <input
                id="lic-no"
                name="licence_number"
                defaultValue={editItem?.licence_number ?? ""}
                className="input w-full font-mono"
                required
                placeholder="MH/FERT/2024/001"
              />
              {fe.licence_number && <p className="form-error">{fe.licence_number[0]}</p>}
            </div>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="form-label" htmlFor="lic-type">
                  Licence Type <span className="text-danger-600">*</span>
                </label>
                <select
                  id="lic-type"
                  name="licence_type"
                  defaultValue={editItem?.licence_type ?? "FERTILIZER"}
                  className="input w-full"
                  required
                >
                  {[
                    "FERTILIZER", "PESTICIDE", "SEED", "RETAIL",
                    "FERTILIZER_WHOLESALE", "FERTILIZER_RETAIL", "INSECTICIDE", "STORAGE"
                  ].map((t) => (
                    <option key={t} value={t}>{t.replace(/_/g, " ")}</option>
                  ))}
                </select>
                {fe.licence_type && <p className="form-error">{fe.licence_type[0]}</p>}
              </div>

              <div>
                <label className="form-label" htmlFor="lic-entity">Entity Type</label>
                <select
                  id="lic-entity"
                  name="entity_type"
                  value={entityType}
                  onChange={(e) => setEntityType(e.target.value)}
                  className="input w-full"
                >
                  <option value="ORGANISATION">Organisation</option>
                  <option value="PARTY">Party</option>
                  <option value="BRANCH">Branch</option>
                  <option value="LOCATION">Location</option>
                </select>
              </div>

              {entityType === "PARTY" && (
                <div>
                  <label className="form-label" htmlFor="lic-party">
                    Party <span className="text-danger-600">*</span>
                  </label>
                  <select
                    id="lic-party"
                    name="entity_id"
                    defaultValue={editItem?.entity_type === "PARTY" ? editItem?.entity_id ?? "" : ""}
                    className="input w-full"
                    required
                  >
                    <option value="">Choose a party</option>
                    {editItem?.entity_type === "PARTY" && editItem.entity_id && !parties.some((p) => p.id === editItem.entity_id) && <option value={editItem.entity_id}>Its present party (archived)</option>}
                    {parties.map((p) => (
                      <option key={p.id} value={p.id}>{p.name}</option>
                    ))}
                  </select>
                  {fe.entity_id && <p className="form-error">{fe.entity_id[0]}</p>}
                  <p className="form-hint">Fertilizer sales to this party are checked against this licence.</p>
                </div>
              )}

              {entityType === "LOCATION" && (
                <div>
                  <label className="form-label" htmlFor="lic-location">Location</label>
                  <select
                    id="lic-location"
                    name="entity_id"
                    defaultValue={editItem?.entity_type === "LOCATION" ? editItem?.entity_id ?? "" : ""}
                    className="input w-full"
                    onChange={(e) => { const h = e.currentTarget.form?.elements.namedItem("location_id"); if (h instanceof HTMLInputElement) h.value = e.target.value; }}
                  >
                    <option value="">Choose the godown / shop this licence covers</option>
                    {locations.map((l) => (
                      <option key={l.id} value={l.id}>{l.name}</option>
                    ))}
                  </select>
                  <input type="hidden" name="location_id" defaultValue={editItem?.entity_type === "LOCATION" ? editItem?.entity_id ?? "" : ""} />
                </div>
              )}

              <div>
                <label className="form-label" htmlFor="lic-from">
                  Valid From <span className="text-danger-600">*</span>
                </label>
                <input
                  id="lic-from"
                  name="valid_from"
                  type="date"
                  defaultValue={editItem?.valid_from ?? ""}
                  className="input w-full"
                  required
                />
                {fe.valid_from && <p className="form-error">{fe.valid_from[0]}</p>}
              </div>

              <div>
                <label className="form-label" htmlFor="lic-to">
                  Valid To <span className="text-danger-600">*</span>
                </label>
                <input
                  id="lic-to"
                  name="valid_to"
                  type="date"
                  defaultValue={editItem?.valid_to ?? ""}
                  className="input w-full"
                  required
                />
                {fe.valid_to && <p className="form-error">{fe.valid_to[0]}</p>}
              </div>
            </div>

            <div>
              <label className="form-label" htmlFor="lic-authority">Issuing Authority</label>
              <input id="lic-authority" name="issuing_authority" defaultValue={editItem?.issuing_authority ?? ""} className="input w-full" placeholder="Dept. of Agriculture, Maharashtra" />
            </div>

            <div>
              <label className="form-label" htmlFor="lic-premises">Approved Premises</label>
              <textarea id="lic-premises" name="approved_premises" defaultValue={editItem?.approved_premises ?? ""} rows={2} className="input w-full" />
            </div>

            <div>
              <label className="form-label" htmlFor="lic-cats">Approved Categories</label>
              <input
                id="lic-cats"
                name="approved_categories"
                defaultValue={(editItem?.approved_categories ?? []).join(", ")}
                className="input w-full"
                placeholder="FERTILIZER, PESTICIDE (comma separated)"
              />
              <p className="form-hint">Comma-separated product categories covered by this licence</p>
            </div>

            <div>
              <label className="form-label" htmlFor="lic-districts">Approved Districts</label>
              <input
                id="lic-districts"
                name="approved_districts"
                defaultValue={(editItem?.approved_districts ?? []).join(", ")}
                className="input w-full"
                placeholder="Pune, Satara (comma separated; leave blank for no district limit)"
              />
              <p className="form-hint">A sale to a party outside these districts is blocked. Blank = no district limit.</p>
            </div>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label className="form-label" htmlFor="lic-reminder">Renewal Reminder (days)</label>
                <input id="lic-reminder" name="renewal_reminder_days" type="number" min={1} max={180} defaultValue={editItem?.renewal_reminder_days ?? 30} className="input w-full" />
              </div>
              <div>
                <label className="form-label" htmlFor="lic-status">Status</label>
                <select
                  id="lic-status"
                  name="status"
                  defaultValue={editItem?.status ?? "ACTIVE"}
                  className="input w-full"
                >
                  <option value="ACTIVE">Active</option>
                  <option value="EXPIRED">Expired</option>
                  <option value="SUSPENDED">Suspended</option>
                  <option value="CANCELLED">Cancelled</option>
                  <option value="PENDING_RENEWAL">Pending Renewal</option>
                </select>
              </div>
            </div>

            <div>
              <label className="form-label" htmlFor="lic-verification">Verification</label>
              <select
                id="lic-verification"
                name="verification_status"
                defaultValue={editItem?.verification_status ?? "UNVERIFIED"}
                className="input w-full"
              >
                <option value="UNVERIFIED">Unverified</option>
                <option value="PENDING_VERIFICATION">Pending verification</option>
                <option value="VERIFIED">Verified (admin only)</option>
                <option value="REJECTED">Rejected</option>
              </select>
              <p className="form-hint">Fertilizer sales are allowed only on a verified licence; otherwise they need a compliance override. A verified licence that somebody other than an admin changes has to be verified again.</p>
            </div>

            <div className="pt-2">
              <SubmitButton label={editItem ? "Update Licence" : "Add Licence"} />
            </div>
          </form>
        </div>
      </div>
    </>
  );
}

// ─── Main Client Component ─────────────────────────────────────
export default function LicencesClient({ initialData, parties, locations, right, archived }: Props) {
  const [search, setSearch] = useState("");
  const [isOpen, setIsOpen] = useState(false);
  const [editItem, setEditItem] = useState<Licence | null>(null);

  const openAdd = useCallback(() => { setEditItem(null); setIsOpen(true); }, []);
  const openEdit = useCallback((l: Licence) => { setEditItem(l); setIsOpen(true); }, []);
  const closePanel = useCallback(() => setIsOpen(false), []);

  const holder = (l: Licence) => (l.entity_type === "PARTY" ? parties : l.entity_type === "LOCATION" ? locations : []).find((x) => x.id === l.entity_id)?.name;
  // Count expiring-soon for alert banner
  const expiringSoon = archived ? 0 : initialData.filter((l) => {
    const d = daysUntil(l.valid_to);
    return d !== null && d >= 0 && d <= 30 && l.status === "ACTIVE";
  }).length;

  const filtered = initialData.filter(
    (l) =>
      l.licence_number.toLowerCase().includes(search.toLowerCase()) ||
      l.licence_type.toLowerCase().includes(search.toLowerCase()) ||
      (holder(l) ?? "").toLowerCase().includes(search.toLowerCase()) ||
      (l.issuing_authority ?? "").toLowerCase().includes(search.toLowerCase())
  );

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Licences</h1>
          <p className="page-subtitle">Regulatory licences — fertilizer, pesticide, seed, storage</p>
        </div>
        <button onClick={openAdd} className="btn btn-primary inline-flex items-center gap-2">
          <Plus className="w-4 h-4" /> Add Licence
        </button>
      </div>

      {/* Expiry warning banner */}
      {expiringSoon > 0 && (
        <div
          role="alert"
          className="flex items-center gap-3 rounded-lg border border-warning-300 bg-warning-50 px-4 py-3 text-sm text-warning-800"
        >
          <AlertTriangle className="h-4 w-4 shrink-0 text-warning-600" />
          <span>
            <strong>{expiringSoon}</strong> licence{expiringSoon !== 1 ? "s" : ""} expiring within 30 days. Renew promptly to avoid compliance risk.
          </span>
        </div>
      )}

      <div className="relative max-w-md">
        <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-ink-muted" />
        <input
          type="text"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          placeholder="Search by number, holder, type or authority…"
          className="w-full pl-9 pr-4 py-2 bg-white border border-surface-border rounded-lg text-sm focus:outline-none focus:ring-2 focus:ring-leaf-500/20 focus:border-leaf-500 placeholder:text-ink-faint shadow-sm"
          aria-label="Search licences"
        />
      </div>

      <ArchivedToggle archived={archived} />

      <div className="card overflow-hidden">
        <div className="overflow-x-auto">
          <table className="data-table">
            <thead>
              <tr>
                <th>Licence No.</th>
                <th>Type</th>
                <th>Holder</th>
                <th>Valid From</th>
                <th>Valid To</th>
                <th>Status</th>
                <th>Categories</th>
                <th className="text-right">Actions</th>
              </tr>
            </thead>
            <tbody>
              {filtered.length === 0 ? (
                <tr>
                  <td colSpan={8} className="py-16 text-center">
                    <FileCheck className="mx-auto mb-3 h-10 w-10 text-ink-faint" />
                    <p className="text-sm font-medium text-ink">
                      {search ? "No licences match your search" : archived ? "Nothing is archived" : "No licences recorded"}
                    </p>
                    {!search && !archived && (
                      <button onClick={openAdd} className="mt-3 text-xs text-leaf-600 hover:underline">
                        Add your first licence
                      </button>
                    )}
                  </td>
                </tr>
              ) : (
                filtered.map((l) => (
                  <tr key={l.id}>
                    <td className="font-mono text-sm font-medium text-navy-700">{l.licence_number}</td>
                    <td>
                      <span className="badge badge-navy">{l.licence_type.replace(/_/g, " ")}</span>
                    </td>
                    <td className="text-ink-muted text-xs">{holder(l) && <div className="text-sm text-ink">{holder(l)}</div>}{l.entity_type.toLowerCase()}</td>
                    <td className="text-ink-muted text-xs">{formatDate(l.valid_from)}</td>
                    <td>
                      <ExpiryCell validTo={l.valid_to} />
                    </td>
                    <td>
                      <StatusBadge status={l.status} />
                    </td>
                    <td className="max-w-[160px]">
                      <p className="truncate text-xs text-ink-muted">
                        {l.approved_categories?.length ? l.approved_categories.join(", ") : "—"}
                      </p>
                    </td>
                    <td>
                      <div className="flex items-center justify-end gap-1">
                        {l.is_loa
                          ? <Link href="/master-data/parties" className="text-xs text-leaf-700 underline">LOA: change it on the party</Link>
                          : <MasterActions type="licences" id={l.id} name={l.licence_number} active={l.is_active} createdAt={l.created_at} right={right} onEdit={() => openEdit(l)} />}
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
            {filtered.length} of {initialData.length} licences
          </div>
        )}
      </div>

      <LicenceSlideOver isOpen={isOpen} editItem={editItem} onClose={closePanel} parties={parties} locations={locations} />
    </div>
  );
}
