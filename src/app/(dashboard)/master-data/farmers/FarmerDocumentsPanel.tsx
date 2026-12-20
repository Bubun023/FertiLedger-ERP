"use client";
// KYC documents of one farmer (migration 064): upload (encrypted on the server), watermarked download with a
// purpose (logged, copy reference printed on every page), admin delete.

import { useCallback, useEffect, useRef, useState, useTransition } from "react";
import { toast } from "sonner";
import { Download, FileText, Trash2, Upload, X } from "lucide-react";
import {
  deleteFarmerDocument, downloadFarmerDocument, getFarmerDocuments, uploadFarmerDocument, type FarmerDocument,
} from "@/actions/farmer-documents";
import type { KycRights } from "@/actions/farmers";
import { KYC_DOC_ACCEPT, KYC_DOC_LABEL, KYC_DOC_MAX_BYTES, KYC_DOC_TYPES, isSensitiveDoc, type KycDocType } from "@/lib/kyc-document-types";
import { formatDate } from "@/lib/utils";

type FarmerRef = { id: string; farmer_code: string; first_name: string; last_name: string | null; is_active: boolean };

const kb = (n: number) => (n >= 1048576 ? `${(n / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1024))} KB`);

function saveBase64Pdf(base64: string, filename: string) {
  const bin = atob(base64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  const url = URL.createObjectURL(new Blob([bytes], { type: "application/pdf" }));
  const a = document.createElement("a");
  a.href = url; a.download = filename; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}

export default function FarmerDocumentsPanel({ farmer, rights, onClose }: { farmer: FarmerRef; rights: KycRights; onClose: () => void }) {
  const [busy, start] = useTransition();
  const [rows, setRows] = useState<FarmerDocument[] | null>(null);
  const [showRemoved, setShowRemoved] = useState(false);
  const [docType, setDocType] = useState<KycDocType>("LAND_RECORD");
  const [title, setTitle] = useState("");
  const [masked, setMasked] = useState(false);
  const fileRef = useRef<HTMLInputElement>(null);
  const canUpload = (rights.can_create || rights.can_update) && farmer.is_active;

  const load = useCallback(() => {
    getFarmerDocuments(farmer.id).then(setRows).catch((x) => toast.error(x instanceof Error ? x.message : "Could not load documents"));
  }, [farmer.id]);
  useEffect(() => { load(); }, [load]);

  function upload() {
    const file = fileRef.current?.files?.[0];
    if (!file) { toast.error("Choose a file to upload"); return; }
    if (file.size > KYC_DOC_MAX_BYTES) { toast.error("The file must be at most 3 MB"); return; }
    const fd = new FormData();
    fd.set("farmerId", farmer.id); fd.set("docType", docType); fd.set("title", title);
    fd.set("aadhaarMasked", docType === "AADHAAR_CARD" && masked ? "true" : "false");
    fd.set("file", file);
    start(async () => {
      const res = await uploadFarmerDocument(fd);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Document uploaded (stored encrypted).");
      setTitle(""); setMasked(false);
      if (fileRef.current) fileRef.current.value = "";
      load();
    });
  }

  function download(d: FarmerDocument) {
    const purpose = window.prompt(
      `Why do you need a copy of this ${KYC_DOC_LABEL[d.doc_type].toLowerCase()}? (at least 10 characters)\n` +
      "Your name, the time and this purpose are printed on every page and logged.");
    if (!purpose) return;
    start(async () => {
      const res = await downloadFarmerDocument(d.id, purpose);
      if (!res.success) { toast.error(res.error); return; }
      saveBase64Pdf(res.base64, res.filename);
      toast.success("Watermarked copy downloaded.");
    });
  }

  function remove(d: FarmerDocument) {
    const reason = window.prompt(`Delete "${d.title || d.original_name}"? The stored file is destroyed.\nReason (at least 10 characters):`);
    if (!reason) return;
    start(async () => {
      const res = await deleteFarmerDocument(d.id, reason);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Document deleted."); load();
    });
  }

  const shown = (rows ?? []).filter((d) => showRemoved || d.status === "ACTIVE");
  const removedCount = (rows ?? []).filter((d) => d.status !== "ACTIVE").length;

  return (
    <div className="card p-5 space-y-3">
      <div className="flex items-center justify-between">
        <h2 className="text-sm font-semibold flex items-center gap-2">
          <FileText className="w-4 h-4" />KYC documents · {farmer.first_name} {farmer.last_name ?? ""} ({farmer.farmer_code})
        </h2>
        <button onClick={onClose} className="text-ink-muted" aria-label="Close documents"><X className="w-4 h-4" /></button>
      </div>
      <p className="text-xs text-ink-muted">
        Files are encrypted before they are stored. Every download is a PDF watermarked with your name, the date and
        time, the purpose and a copy reference that points to the access log.
      </p>

      {!rows ? <p className="text-xs text-ink-muted">Loading…</p> : shown.length === 0 ? (
        <p className="text-xs text-ink-muted">No documents{removedCount > 0 && !showRemoved ? " on file (some were removed)" : ""}.</p>
      ) : (
        <div className="overflow-x-auto">
          <table className="data-table">
            <thead><tr><th>Type</th><th>Title / file</th><th>Size</th><th>Uploaded</th><th>Status</th><th className="text-right"></th></tr></thead>
            <tbody>
              {shown.map((d) => {
                const sensitive = isSensitiveDoc(d.doc_type, d.aadhaar_masked);
                const mayDownload = d.status === "ACTIVE" && rights.can_read && (!sensitive || rights.can_reveal);
                return (
                  <tr key={d.id}>
                    <td className="text-sm">{KYC_DOC_LABEL[d.doc_type] ?? d.doc_type}
                      {d.doc_type === "AADHAAR_CARD" && <div className="text-xs text-ink-muted">{d.aadhaar_masked ? "masked copy" : "full copy"}</div>}</td>
                    <td><div className="text-sm">{d.title || d.original_name}</div>
                      {d.title && <div className="text-xs text-ink-muted">{d.original_name}</div>}</td>
                    <td className="text-xs text-ink-muted whitespace-nowrap">{kb(d.size_bytes)}{d.page_count > 1 ? `, ${d.page_count} pages` : ""}</td>
                    <td className="text-xs">{formatDate(d.uploaded_at)}{d.uploader_name && <div className="text-ink-muted">{d.uploader_name}</div>}</td>
                    <td className="text-xs">
                      {d.status === "ACTIVE" ? <span className="badge badge-green">On file</span>
                        : <span className="badge badge-gray" title={d.remove_reason ?? ""}>{d.status === "DELETED" ? "Deleted" : "Purged"} {d.removed_at ? formatDate(d.removed_at) : ""}</span>}
                    </td>
                    <td>
                      <div className="flex justify-end gap-1">
                        {mayDownload && (
                          <button disabled={busy} onClick={() => download(d)} className="btn-ghost btn-sm" title="Download a watermarked copy (logged)">
                            <Download className="w-3.5 h-3.5" /> Copy</button>
                        )}
                        {d.status === "ACTIVE" && sensitive && !rights.can_reveal && (
                          <span className="text-xs text-ink-muted" title="Needs the sensitive KYC permission">restricted</span>
                        )}
                        {d.status === "ACTIVE" && rights.is_admin && (
                          <button disabled={busy} onClick={() => remove(d)} className="btn-ghost btn-sm text-danger-600" aria-label="Delete document">
                            <Trash2 className="w-3.5 h-3.5" /></button>
                        )}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {removedCount > 0 && (
        <label className="text-xs text-ink-muted flex items-center gap-2">
          <input type="checkbox" checked={showRemoved} onChange={(e) => setShowRemoved(e.target.checked)} /> Show deleted / purged ({removedCount})
        </label>
      )}

      {canUpload && (
        <div className="grid grid-cols-1 sm:grid-cols-6 gap-2 items-end border-t border-surface-border pt-3">
          <label className="text-xs text-ink-muted sm:col-span-2">Document type
            <select className="form-input w-full" value={docType} onChange={(e) => setDocType(e.target.value as KycDocType)}>
              {KYC_DOC_TYPES.map((t) => <option key={t} value={t}>{KYC_DOC_LABEL[t]}</option>)}
            </select>
          </label>
          <label className="text-xs text-ink-muted sm:col-span-2">Title (optional)
            <input className="form-input w-full" maxLength={120} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="e.g. Khatian no. 512, 2025" />
          </label>
          <label className="text-xs text-ink-muted sm:col-span-2">File (PDF, JPG or PNG, max 3 MB)
            <input ref={fileRef} type="file" accept={KYC_DOC_ACCEPT} className="form-input w-full text-xs" />
          </label>
          {docType === "AADHAAR_CARD" && (
            <label className="text-xs sm:col-span-6 flex items-start gap-2">
              <input type="checkbox" className="mt-0.5" checked={masked} onChange={(e) => setMasked(e.target.checked)} />
              <span>The first 8 digits of the Aadhaar number are masked (blacked out) on this copy.
                <span className="text-ink-muted"> An unmasked copy needs the farmer&apos;s written KYC consent and can only be downloaded by users with the sensitive KYC permission.</span></span>
            </label>
          )}
          {docType === "PAN_CARD" && (
            <p className="text-xs text-ink-muted sm:col-span-6">A PAN card copy needs the farmer&apos;s written KYC consent first.</p>
          )}
          <button disabled={busy} onClick={upload} className="btn-primary sm:col-span-6">
            <Upload className="w-4 h-4" /> {busy ? "Working…" : "Upload document"}
          </button>
        </div>
      )}
      {!farmer.is_active && <p className="text-xs text-ink-muted">This farmer is archived: no new documents can be added.</p>}
    </div>
  );
}
