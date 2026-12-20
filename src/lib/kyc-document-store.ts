// Private Supabase Storage for encrypted KYC documents (migration 064). SERVER ONLY.
// The bucket has no policies: only the service-role client below can read or write it. Each call is made only
// after a database function has checked the signed-in user's rights for that exact document.
import { createAdminClient } from "@/lib/supabase/admin";
import type { SupabaseClient } from "@supabase/supabase-js";

export const KYC_BUCKET = "kyc-documents";

let bucketReady = false;
async function bucket(): Promise<ReturnType<SupabaseClient["storage"]["from"]>> {
  const admin = createAdminClient();
  if (!bucketReady) {
    const { data, error } = await admin.storage.getBucket(KYC_BUCKET);
    if (error || !data) {
      const { error: createErr } = await admin.storage.createBucket(KYC_BUCKET, { public: false, fileSizeLimit: "4MB" });
      if (createErr && !/already exists/i.test(createErr.message)) throw new Error(`Document storage is not available: ${createErr.message}`);
    } else if (data.public) {
      throw new Error("The kyc-documents bucket is public: make it private in Supabase Storage before uploading KYC documents");
    }
    bucketReady = true;
  }
  return admin.storage.from(KYC_BUCKET);
}

export async function putKycObject(path: string, encrypted: Uint8Array): Promise<void> {
  const b = await bucket();
  const { error } = await b.upload(path, encrypted, { contentType: "application/octet-stream", upsert: false });
  if (error) throw new Error(`Could not store the document: ${error.message}`);
}

export async function getKycObject(path: string): Promise<Uint8Array> {
  const b = await bucket();
  const { data, error } = await b.download(path);
  if (error || !data) throw new Error(`The stored document could not be read${error ? `: ${error.message}` : ""}`);
  return new Uint8Array(await data.arrayBuffer());
}

export async function removeKycObjects(paths: string[]): Promise<void> {
  if (paths.length === 0) return;
  const b = await bucket();
  const { error } = await b.remove(paths);
  if (error) throw new Error(`Could not remove stored documents: ${error.message}`);
}
