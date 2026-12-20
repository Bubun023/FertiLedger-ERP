// KYC document types and limits (migration 064). Safe to import from client components.

export const KYC_DOC_TYPES = [
  "AADHAAR_CARD", "PAN_CARD", "LAND_RECORD", "KCC", "BANK_PASSBOOK", "CONSENT_FORM", "PHOTO", "OTHER",
] as const;
export type KycDocType = (typeof KYC_DOC_TYPES)[number];

export const KYC_DOC_LABEL: Record<KycDocType, string> = {
  AADHAAR_CARD: "Aadhaar card",
  PAN_CARD: "PAN card",
  LAND_RECORD: "Land record (ROR / patta / khatian)",
  KCC: "Kisan Credit Card",
  BANK_PASSBOOK: "Bank passbook",
  CONSENT_FORM: "Signed consent form",
  PHOTO: "Photograph",
  OTHER: "Other",
};

/** Keep in step with farmer_documents.size_bytes / page_count checks in migration 064. */
export const KYC_DOC_MAX_BYTES = 3 * 1024 * 1024;
export const KYC_DOC_MAX_PAGES = 20;
export const KYC_DOC_ACCEPT = "application/pdf,image/jpeg,image/png,.pdf,.jpg,.jpeg,.png";

/** Identity copies that need farmer_kyc_sensitive.read to download (Aadhaar only when not masked). */
export const isSensitiveDoc = (type: string, aadhaarMasked: boolean) => type === "PAN_CARD" || (type === "AADHAAR_CARD" && !aadhaarMasked);
