// Party document types (migration 076). Safe to import from client components. File limits are those of kyc-document-types.
export const PARTY_DOC_TYPES = ["LOA", "TRADE_LICENCE", "GST_CERTIFICATE", "PAN_CARD", "AADHAAR_CARD", "O_FORM", "OTHER"] as const;
export type PartyDocType = (typeof PARTY_DOC_TYPES)[number];
export const PARTY_DOC_LABEL: Record<PartyDocType, string> = {
  LOA: "LOA", TRADE_LICENCE: "Trade licence", GST_CERTIFICATE: "GST certificate", PAN_CARD: "PAN card",
  AADHAAR_CARD: "Aadhaar card (masked)", O_FORM: "O-Form", OTHER: "Other",
};
export const isIdentityDoc = (t: PartyDocType) => t === "PAN_CARD" || t === "AADHAAR_CARD";
