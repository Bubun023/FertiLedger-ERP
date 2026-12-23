// Shared by the debit-note action and screen (a "use server" file may only export async functions).
export const DEBIT_NOTE_TYPES = ["QUALITY", "EXCESS", "WRONG_GOODS", "DAMAGED", "EXPIRED", "RATE_DIFFERENCE", "OTHER"] as const;
export type DebitNoteType = (typeof DEBIT_NOTE_TYPES)[number];

export const DEBIT_NOTE_TYPE_LABEL: Record<DebitNoteType, string> = {
  QUALITY: "Quality / not as ordered",
  EXCESS: "Excess supplied",
  WRONG_GOODS: "Wrong goods",
  DAMAGED: "Damaged in transit",
  EXPIRED: "Expired / short expiry",
  RATE_DIFFERENCE: "Rate difference (no goods)",
  OTHER: "Other",
};
