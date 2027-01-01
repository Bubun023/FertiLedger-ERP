import { oneOf, type RawFilters } from "./voucher-list";

/** The Farmers list, one page at a time by name (rpt_farmers, migration 104); the filters live in the address. */
export const FARMER_KYC = ["NOT_COLLECTED", "PARTIAL", "COMPLETE", "VERIFIED"] as const;
export type FarmerKyc = (typeof FARMER_KYC)[number];
export type FarmerFilters = { archived: boolean; kyc: FarmerKyc | "ALL"; district: string; q: string; page: number };
export type FarmerRecord = {
  id: string; farmer_code: string; first_name: string; last_name: string | null; father_spouse_name: string | null;
  phone: string | null; alt_phone: string | null; village: string | null; gram_panchayat: string | null; block_name: string | null;
  district: string | null; state: string | null; pin: string | null; farmer_registration_no: string | null; land_category: string;
  cultivated_area_acres: number | null; primary_crop: string | null; primary_season: string | null; land_record_ref: string | null;
  kisan_credit_card_ref: string | null; fpo_membership_no: string | null; preferred_retailer_id: string | null;
  post_office: string | null; police_station: string | null; farmer_type: "INDEPENDENT" | "LINKED"; linked_retailer_id: string | null;
  aadhaar_last4: string | null; aadhaar_ref: string | null; has_full_aadhaar: boolean; pan_masked: string | null; has_full_pan: boolean;
  kyc_status: string; consent_date: string | null; consent_mode: string | null; kyc_purged_at: string | null;
  is_active: boolean; created_at: string;
  linked_retailer_name: string | null;
  /** the linked retailer is still an active customer without an LOA */
  linked_retailer_ok: boolean;
};
export type FarmerList = {
  rows: FarmerRecord[]; total: number;
  /** farmers in the list without any filter */
  all: number;
  /** per KYC status, with the other filters as they are */
  counts: Partial<Record<FarmerKyc, number>>;
  districts: string[];
  filters: FarmerFilters;
};

export function farmerFilters(raw: RawFilters = {}): FarmerFilters {
  const s = (k: string) => { const v = raw[k]; return (Array.isArray(v) ? v[0] : v ?? "").trim().slice(0, 100); };
  const page = Number(s("page"));
  return { archived: s("archived") === "1", kyc: oneOf(raw, "kyc", FARMER_KYC), district: s("district"), q: s("q"),
           page: Number.isInteger(page) && page > 0 && page < 1_000_000 ? page : 1 };
}

export function farmerQuery(f: FarmerFilters): string {
  const p = new URLSearchParams();
  if (f.archived) p.set("archived", "1");
  if (f.kyc !== "ALL") p.set("kyc", f.kyc.toLowerCase());
  if (f.district) p.set("district", f.district);
  if (f.q.trim()) p.set("q", f.q.trim());
  if (f.page > 1) p.set("page", String(f.page));
  return p.size ? `?${p}` : "";
}
