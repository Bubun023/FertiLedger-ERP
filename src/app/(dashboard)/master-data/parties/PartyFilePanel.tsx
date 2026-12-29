"use client";
// One party's documents and change history (migration 076).

import { useCallback, useEffect, useRef, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, Trash2, Upload, X } from "lucide-react";
import { getPartyHistory, type PartyChange, type PartyRecord } from "@/actions/parties";
import { deletePartyDocument, downloadPartyDocument, getPartyDocuments, uploadPartyDocument, type PartyDocument } from "@/actions/party-documents";
import { KYC_DOC_ACCEPT, KYC_DOC_MAX_BYTES } from "@/lib/kyc-document-types";
import { PARTY_DOC_LABEL, PARTY_DOC_TYPES, type PartyDocType } from "@/lib/party-documents";

const show = (v: unknown) => (v == null || v === "" ? "blank" : v === true ? "yes" : v === false ? "no" : String(v));
const FIELD: Record<string, string> = { name: "Concern name", addr_village: "AT", gstin: "GSTIN", pan: "PAN", mfms_id: "FMS ID", mfms_id_retail: "FMS ID (retail)",
                                        approval_status: "Approval", is_active: "Active", loa_applicable: "LOA applicable" };
const fieldLabel = (k: string) => FIELD[k] ?? (k.charAt(0).toUpperCase() + k.slice(1)).replace(/_/g, " ").replace(/^Gst /, "GST ");
const when = (iso: string) => new Date(iso).toLocaleString("en-IN", { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" });

export default function PartyFilePanel({ party, isAdmin, onClose }: { party: PartyRecord; isAdmin: boolean; onClose: () => void }) {
  const router = useRouter();
  const [busy, start] = useTransition();
  const [docs, setDocs] = useState<PartyDocument[] | null>(null);
  const [history, setHistory] = useState<PartyChange[] | null>(null);
  const [docType, setDocType] = useState<PartyDocType>(party.loa_applicable ? "LOA" : "TRADE_LICENCE");
  const [title, setTitle] = useState("");
  const [masked, setMasked] = useState(false);
  const fileRef = useRef<HTMLInputElement>(null);

  const load = useCallback(() => {
    const say = (e: unknown) => { toast.error(e instanceof Error ? e.message : "Could not load"); };
    getPartyDocuments(party.id).then(setDocs).catch(say);
    getPartyHistory(party.id).then(setHistory).catch(say);
  }, [party.id]);
  useEffect(() => { load(); }, [load]);

  function upload() {
    const file = fileRef.current?.files?.[0];
    if (!file) { toast.error("Choose a file to upload"); return; }
    if (file.size > KYC_DOC_MAX_BYTES) { toast.error("The file must be at most 3 MB"); return; }
    const fd = new FormData();
    fd.set("partyId", party.id); fd.set("docType", docType); fd.set("title", title); fd.set("file", file);
    fd.set("masked", String(docType === "AADHAAR_CARD" && masked));
    start(async () => {
      const res = await uploadPartyDocument(fd);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Document uploaded");
      setTitle(""); setMasked(false);
      if (fileRef.current) fileRef.current.value = "";
      load(); router.refresh();
    });
  }

  function download(d: PartyDocument) {
    const purpose = window.prompt("Why do you need this copy? (at least 10 characters)\nYour name, the time and this purpose are printed on every page and logged.");
    if (!purpose) return;
    start(async () => {
      const res = await downloadPartyDocument(d.id, purpose);
      if (!res.success) { toast.error(res.error); return; }
      const a = document.createElement("a");
      a.href = `data:application/pdf;base64,${res.base64}`; a.download = res.filename; a.click();
    });
  }

  function remove(d: PartyDocument) {
    const reason = window.prompt(`Delete "${d.title || d.original_name}"? The stored file is destroyed.\nReason (at least 10 characters):`);
    if (!reason) return;
    start(async () => {
      const res = await deletePartyDocument(d.id, reason);
      if (!res.success) { toast.error(res.error); return; }
      toast.success("Document deleted"); load(); router.refresh();
    });
  }

  return (
    <>
      <div className="fixed inset-0 bg-black/20 z-40" onClick={onClose} aria-hidden="true" />
      <div className="fixed inset-y-0 right-0 z-50 flex w-[560px] max-w-full flex-col bg-white shadow-xl" role="dialog" aria-modal="true" aria-label="Documents and history">
        <div className="flex items-start justify-between gap-3 border-b border-surface-border px-6 py-4">
          <div>
            <h2 className="text-base font-semibold text-ink">Documents and history</h2>
            <p className="text-sm text-ink-muted">{party.display_name ?? party.name}</p>
          </div>
          <button onClick={onClose} className="rounded-md p-1 text-ink-muted hover:bg-surface-subtle" aria-label="Close"><X className="h-5 w-5" /></button>
        </div>
        <div className="flex-1 space-y-6 overflow-y-auto px-6 py-5">
          <section className="space-y-3">
            <h3 className="text-sm font-semibold text-ink">Documents</h3>
            {!docs ? <p className="text-sm text-ink-muted">Loading…</p> : docs.length === 0 ? <p className="text-sm text-ink-muted">No documents yet.</p> : (
              <ul className="divide-y divide-surface-border rounded-lg border border-surface-border">
                {docs.map((d) => (
                  <li key={d.id} className="flex items-center justify-between gap-3 px-3 py-2">
                    <div className="min-w-0">
                      <p className="text-sm font-medium text-ink">{PARTY_DOC_LABEL[d.doc_type]}</p>
                      <p className="truncate text-xs text-ink-muted">{d.title || d.original_name} · {when(d.uploaded_at)}</p>
                    </div>
                    <div className="flex shrink-0 gap-1">
                      <button disabled={busy} onClick={() => download(d)} className="btn-ghost btn-sm"><Download className="h-3.5 w-3.5" /> Copy</button>
                      {isAdmin && <button disabled={busy} onClick={() => remove(d)} className="btn-ghost btn-sm text-danger-600" aria-label="Delete document"><Trash2 className="h-3.5 w-3.5" /></button>}
                    </div>
                  </li>
                ))}
              </ul>
            )}
            <div className="grid grid-cols-2 gap-3 rounded-lg border border-surface-border bg-surface-subtle p-3">
              <label className="text-xs text-ink-muted">Document
                <select className="form-input mt-1 w-full" value={docType} onChange={(e) => setDocType(e.target.value as PartyDocType)}>
                  {PARTY_DOC_TYPES.map((t) => <option key={t} value={t}>{PARTY_DOC_LABEL[t]}</option>)}
                </select>
              </label>
              <label className="text-xs text-ink-muted">Title (optional)
                <input className="form-input mt-1 w-full" maxLength={120} value={title} onChange={(e) => setTitle(e.target.value)} />
              </label>
              <label className="col-span-2 text-xs text-ink-muted">File (PDF, JPG or PNG, at most 3 MB)
                <input ref={fileRef} type="file" accept={KYC_DOC_ACCEPT} className="form-input mt-1 w-full" />
              </label>
              {docType === "AADHAAR_CARD" && (
                <label className="col-span-2 flex items-start gap-2 text-sm">
                  <input type="checkbox" className="mt-0.5" checked={masked} onChange={(e) => setMasked(e.target.checked)} />
                  The first 8 digits are blacked out on this copy (only masked copies are kept)
                </label>
              )}
              <button disabled={busy} onClick={upload} className="btn-primary col-span-2"><Upload className="h-4 w-4" /> {busy ? "Working…" : "Upload"}</button>
            </div>
          </section>

          <section className="space-y-3">
            <h3 className="text-sm font-semibold text-ink">History</h3>
            {!history ? <p className="text-sm text-ink-muted">Loading…</p> : history.length === 0 ? <p className="text-sm text-ink-muted">No changes recorded yet.</p> : (
              <ol className="space-y-3">
                {history.map((h) => (
                  <li key={h.id} className="border-l-2 border-surface-border pl-3">
                    <p className="text-xs text-ink-muted">{when(h.changed_at)} · {h.user_name ?? "system"}</p>
                    {Object.entries(h.changes).map(([k, [from, to]]) => (
                      <p key={k} className="text-sm text-ink">{k === "created" ? "Party added" : <>{fieldLabel(k)}: {show(from)} → {show(to)}</>}</p>
                    ))}
                    {h.note && <p className="text-xs text-ink-muted">{h.note}</p>}
                  </li>
                ))}
              </ol>
            )}
          </section>
        </div>
      </div>
    </>
  );
}
