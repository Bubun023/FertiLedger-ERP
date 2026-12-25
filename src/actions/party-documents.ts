"use server";
// Documents of a party: LOA, trade licence, PAN, masked Aadhaar, O-Form... (migration 076). Same handling as farmer
// documents: encrypted here, private bucket, rights checked and logged by the database, watermarked copy on download.

import { createHash, randomUUID } from "crypto";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { decryptKycBytes, encryptKycBytes, kycKey } from "@/lib/kyc-crypto";
import { getKycObject, putKycObject, removeKycObjects } from "@/lib/kyc-document-store";
import { KYC_DOC_MAX_BYTES } from "@/lib/kyc-document-types";
import { inspectKycFile, watermarkKycDocument, type KycMime } from "@/lib/kyc-watermark";
import { PARTY_DOC_LABEL, PARTY_DOC_TYPES, type PartyDocType } from "@/lib/party-documents";
import { getUserContext, writeAuditLog } from "./context";

type Result<T = object> = ({ success: true } & T) | { success: false; error: string };
const fail = (e: unknown, fallback: string) => ({ success: false as const, error: dbErrorMessage(e, fallback) });
const uuid = z.string().uuid();

export type PartyDocument = {
  id: string; doc_type: PartyDocType; title: string | null; original_name: string; size_bytes: number; page_count: number; uploaded_at: string;
};

export async function getPartyDocuments(partyId: string): Promise<PartyDocument[]> {
  if (!uuid.safeParse(partyId).success) throw new Error("Party not found");
  const ctx = await getUserContext();
  const { data, error } = await createClient().from("party_documents")
    .select("id,doc_type,title,original_name,size_bytes,page_count,uploaded_at")
    .eq("tenant_id", ctx.tenantId).eq("party_id", partyId).eq("status", "ACTIVE").order("uploaded_at", { ascending: false });
  if (error) throw new Error(dbErrorMessage(error, "Could not load the documents."));
  return (data ?? []) as PartyDocument[];
}

const UploadSchema = z.object({
  partyId: uuid,
  docType: z.enum(PARTY_DOC_TYPES, { errorMap: () => ({ message: "Choose the document type" }) }),
  title: z.string().trim().max(120).optional(),
  masked: z.boolean(),
});

export async function uploadPartyDocument(formData: FormData): Promise<Result> {
  let storedPath: string | null = null;
  try {
    const p = UploadSchema.safeParse({ partyId: formData.get("partyId"), docType: formData.get("docType"),
                                       title: (formData.get("title") as string | null) ?? undefined, masked: formData.get("masked") === "true" });
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the document details" };
    const file = formData.get("file");
    if (!(file instanceof File) || file.size === 0) return { success: false, error: "Choose a file to upload" };
    if (file.size > KYC_DOC_MAX_BYTES) return { success: false, error: "The file must be at most 3 MB: scan at a lower resolution or split it" };

    const ctx = await getUserContext();
    const key = kycKey();
    const bytes = new Uint8Array(await file.arrayBuffer());
    const { mime, pages } = await inspectKycFile(bytes);

    storedPath = `${ctx.tenantId}/party-${p.data.partyId}/${randomUUID()}.bin`;
    await putKycObject(storedPath, encryptKycBytes(bytes, key));
    const { data, error } = await createClient().rpc("register_party_document", {
      p_party: p.data.partyId, p_doc_type: p.data.docType, p_title: p.data.title || null, p_original_name: file.name || "document",
      p_mime: mime, p_size: bytes.length, p_pages: pages, p_sha256: createHash("sha256").update(bytes).digest("hex"),
      p_storage_path: storedPath, p_aadhaar_masked: p.data.masked,
    });
    if (error) throw new Error(error.message);
    storedPath = null;   // recorded: keep the file
    await writeAuditLog({ ctx, action: "INSERT", tableName: "party_documents", recordId: data as string,
                          newValues: { party_id: p.data.partyId, doc_type: p.data.docType, size: bytes.length, pages } });
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (e) {
    if (storedPath) await removeKycObjects([storedPath]).catch(() => {});
    return fail(e, "Could not upload the document.");
  }
}

interface DownloadGrant {
  storage_path: string; mime_type: KycMime; doc_type: PartyDocType; sha256: string; party_code: string | null; party_name: string;
  copy_ref: string; user_name: string | null; company: string | null;
}

export async function downloadPartyDocument(documentId: string, purpose: string): Promise<Result<{ filename: string; base64: string }>> {
  try {
    if (!uuid.safeParse(documentId).success) return { success: false, error: "Document not found" };
    const ctx = await getUserContext();
    const key = kycKey();
    const { data, error } = await createClient().rpc("authorise_party_document_download", { p_doc: documentId, p_purpose: purpose });
    if (error) throw new Error(error.message);
    const g = data as DownloadGrant;
    const plain = decryptKycBytes(await getKycObject(g.storage_path), key);
    if (createHash("sha256").update(plain).digest("hex") !== g.sha256) {
      throw new Error("The stored document does not match what was uploaded: it was not handed out");
    }
    const pdf = await watermarkKycDocument(plain, g.mime_type, {
      userName: g.user_name || "unknown user", company: g.company || "", farmer: g.party_name,
      docLabel: PARTY_DOC_LABEL[g.doc_type] ?? g.doc_type, purpose: purpose.trim(), copyRef: g.copy_ref,
    });
    await writeAuditLog({ ctx, action: "VIEW_SENSITIVE", tableName: "party_documents", recordId: documentId,
                          newValues: { copy_ref: g.copy_ref }, reason: purpose });
    const safe = (s: string) => s.replace(/[^A-Za-z0-9_-]+/g, "-").replace(/^-|-$/g, "");
    return { success: true, filename: `${safe(g.party_code ?? "party")}-${safe(g.doc_type.toLowerCase())}-${g.copy_ref}.pdf`,
             base64: Buffer.from(pdf).toString("base64") };
  } catch (e) { return fail(e, "Could not download the document."); }
}

export async function deletePartyDocument(documentId: string, reason: string): Promise<Result> {
  try {
    if (!uuid.safeParse(documentId).success) return { success: false, error: "Document not found" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("delete_party_document", { p_doc: documentId, p_reason: reason });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "DELETE", tableName: "party_documents", recordId: documentId, reason });
    // remove the stored files; one that fails stays listed and is retried at the next deletion
    try {
      const { data: rows } = await supabase.rpc("pending_party_document_removals");
      const list = (rows ?? []) as { id: string; storage_path: string }[];
      if (list.length) {
        await removeKycObjects(list.map((r) => r.storage_path));
        await supabase.rpc("mark_party_document_objects_removed", { p_ids: list.map((r) => r.id) });
      }
    } catch (e) { console.warn("Party document removal deferred:", e instanceof Error ? e.message : e); }
    revalidatePath("/master-data/parties");
    return { success: true };
  } catch (e) { return fail(e, "Could not delete the document."); }
}
