"use server";
// Farmer KYC documents (migration 064).
// Upload: the file is checked (real type from its bytes, size, pages, readable), encrypted HERE with the KYC key and
// stored in the private "kyc-documents" bucket; register_farmer_document then checks rights / consent and records it
// (if that refuses, the stored file is removed again). Download: authorise_farmer_document_download checks rights,
// takes the purpose and writes the access log; only then is the file fetched, decrypted, checked against its
// fingerprint and returned as a watermarked PDF carrying the log entry as copy reference.

import { createHash, randomUUID } from "crypto";
import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { decryptKycBytes, encryptKycBytes, kycKey } from "@/lib/kyc-crypto";
import { KYC_DOC_LABEL, KYC_DOC_MAX_BYTES, KYC_DOC_TYPES, type KycDocType } from "@/lib/kyc-document-types";
import { inspectKycFile, watermarkKycDocument, type KycMime } from "@/lib/kyc-watermark";
import { getKycObject, putKycObject, removeKycObjects } from "@/lib/kyc-document-store";

type Result<T = object> = ({ success: true } & T) | { success: false; error: string };
const fail = (e: unknown, fallback: string) => ({ success: false as const, error: e instanceof Error ? e.message : fallback });
const uuid = z.string().uuid();

export interface FarmerDocument {
  id: string; doc_type: KycDocType; title: string | null; original_name: string; mime_type: string; size_bytes: number;
  page_count: number; aadhaar_masked: boolean; status: "ACTIVE" | "DELETED" | "PURGED"; uploaded_at: string;
  uploaded_by: string | null; removed_at: string | null; remove_reason: string | null; uploader_name: string | null;
}

export async function getFarmerDocuments(farmerId: string): Promise<FarmerDocument[]> {
  if (!uuid.safeParse(farmerId).success) throw new Error("Farmer not found");
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("farmer_documents")
    .select("id,doc_type,title,original_name,mime_type,size_bytes,page_count,aadhaar_masked,status,uploaded_at,uploaded_by,removed_at,remove_reason")
    .eq("tenant_id", ctx.tenantId).eq("farmer_id", farmerId)
    .order("status", { ascending: true }).order("uploaded_at", { ascending: false });
  if (error) throw new Error(`Documents error: ${error.message}`);
  const rows = (data ?? []) as Omit<FarmerDocument, "uploader_name">[];
  const ids = Array.from(new Set(rows.map((r) => r.uploaded_by).filter((x): x is string => !!x)));
  const names = new Map<string, string>();
  if (ids.length > 0) {
    const { data: profiles } = await supabase.from("user_profiles").select("id,full_name").in("id", ids);
    for (const p of profiles ?? []) names.set(p.id as string, (p.full_name as string) ?? "");
  }
  return rows.map((r) => ({ ...r, uploader_name: r.uploaded_by ? names.get(r.uploaded_by) ?? null : null }));
}

const UploadSchema = z.object({
  farmerId: uuid,
  docType: z.enum(KYC_DOC_TYPES, { errorMap: () => ({ message: "Choose the document type" }) }),
  title: z.string().trim().max(120).optional(),
  aadhaarMasked: z.boolean(),
});

export async function uploadFarmerDocument(formData: FormData): Promise<Result> {
  let storedPath: string | null = null;
  try {
    const p = UploadSchema.safeParse({
      farmerId: formData.get("farmerId"), docType: formData.get("docType"),
      title: (formData.get("title") as string | null) ?? undefined, aadhaarMasked: formData.get("aadhaarMasked") === "true",
    });
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the document details" };
    const file = formData.get("file");
    if (!(file instanceof File) || file.size === 0) return { success: false, error: "Choose a file to upload" };
    if (file.size > KYC_DOC_MAX_BYTES) return { success: false, error: "The file must be at most 3 MB: scan at a lower resolution or split it" };

    const ctx = await getUserContext();
    const key = kycKey();
    const bytes = new Uint8Array(await file.arrayBuffer());
    const { mime, pages } = await inspectKycFile(bytes);
    const sha256 = createHash("sha256").update(bytes).digest("hex");

    storedPath = `${ctx.tenantId}/${p.data.farmerId}/${randomUUID()}.bin`;
    await putKycObject(storedPath, encryptKycBytes(bytes, key));

    const supabase = createClient();
    const { data, error } = await supabase.rpc("register_farmer_document", {
      p_farmer: p.data.farmerId, p_doc_type: p.data.docType, p_title: p.data.title || null,
      p_original_name: file.name || "document", p_mime: mime, p_size: bytes.length, p_pages: pages,
      p_sha256: sha256, p_storage_path: storedPath, p_aadhaar_masked: p.data.aadhaarMasked,
    });
    if (error) throw new Error(error.message);
    storedPath = null;   // recorded: keep the file
    await writeAuditLog({ ctx, action: "INSERT", tableName: "farmer_documents", recordId: (data as { id?: string } | null)?.id,
      newValues: { farmer_id: p.data.farmerId, doc_type: p.data.docType, size: bytes.length, pages } });
    revalidatePath("/master-data/farmers");
    return { success: true };
  } catch (e) {
    if (storedPath) await removeKycObjects([storedPath]).catch(() => {});
    return fail(e, "Could not upload the document.");
  }
}

interface DownloadGrant {
  storage_path: string; mime_type: KycMime; doc_type: KycDocType; original_name: string; sha256: string;
  farmer_code: string | null; farmer_name: string; copy_ref: string; log_id: string; user_name: string | null; company: string | null;
}

export async function downloadFarmerDocument(documentId: string, purpose: string): Promise<Result<{ filename: string; base64: string }>> {
  try {
    if (!uuid.safeParse(documentId).success) return { success: false, error: "Document not found" };
    const ctx = await getUserContext();
    const key = kycKey();
    const supabase = createClient();
    const { data, error } = await supabase.rpc("authorise_farmer_document_download", { p_doc: documentId, p_purpose: purpose });
    if (error) throw new Error(error.message);
    const g = data as DownloadGrant;

    let plain: Buffer;
    try {
      plain = decryptKycBytes(await getKycObject(g.storage_path), key);
    } catch (e) {
      if (e instanceof Error && /unable to authenticate|bad decrypt/i.test(e.message)) {
        throw new Error("The stored document cannot be read with the current KYC key (was the key changed?)");
      }
      throw e;
    }
    if (createHash("sha256").update(plain).digest("hex") !== g.sha256) {
      throw new Error("The stored document does not match what was uploaded: it was not handed out");
    }
    const farmer = [g.farmer_name, g.farmer_code ? `(${g.farmer_code})` : ""].filter(Boolean).join(" ");
    const pdf = await watermarkKycDocument(plain, g.mime_type, {
      userName: g.user_name || "unknown user", company: g.company || "", farmer, docLabel: KYC_DOC_LABEL[g.doc_type] ?? g.doc_type,
      purpose: purpose.trim(), copyRef: g.copy_ref,
    });
    await writeAuditLog({ ctx, action: "VIEW_SENSITIVE", tableName: "farmer_documents", recordId: documentId,
      newValues: { copy_ref: g.copy_ref }, reason: purpose });
    const safe = (s: string) => s.replace(/[^A-Za-z0-9_-]+/g, "-").replace(/^-|-$/g, "");
    const filename = `${safe(g.farmer_code ?? "farmer")}-${safe(g.doc_type.toLowerCase())}-${g.copy_ref}.pdf`;
    return { success: true, filename, base64: Buffer.from(pdf).toString("base64") };
  } catch (e) { return fail(e, "Could not download the document."); }
}

export async function deleteFarmerDocument(documentId: string, reason: string): Promise<Result> {
  try {
    if (!uuid.safeParse(documentId).success) return { success: false, error: "Document not found" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("delete_farmer_document", { p_doc: documentId, p_reason: reason });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "DELETE", tableName: "farmer_documents", recordId: documentId, reason });
    await flushKycDocumentRemovals();
    revalidatePath("/master-data/farmers");
    return { success: true };
  } catch (e) { return fail(e, "Could not delete the document."); }
}

/**
 * Removes the stored files of documents that were deleted or purged (consent withdrawal, retention). Best effort:
 * anything not removed now stays listed by pending_document_removals and is retried on the next call.
 */
export async function flushKycDocumentRemovals(): Promise<{ removed: number; pending: number }> {
  try {
    await getUserContext();
    const supabase = createClient();
    const { data, error } = await supabase.rpc("pending_document_removals");
    if (error || !data) return { removed: 0, pending: 0 };
    const rows = data as { id: string; storage_path: string }[];
    if (rows.length === 0) return { removed: 0, pending: 0 };
    await removeKycObjects(rows.map((r) => r.storage_path));
    const { data: n } = await supabase.rpc("mark_document_objects_removed", { p_ids: rows.map((r) => r.id) });
    return { removed: Number(n ?? 0), pending: rows.length - Number(n ?? 0) };
  } catch (e) {
    console.warn("KYC document removal deferred:", e instanceof Error ? e.message : e);
    return { removed: 0, pending: -1 };
  }
}
