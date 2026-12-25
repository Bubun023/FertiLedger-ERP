/**
 * Party master rules from the client's sheet (migration 071). Pure functions, shared by the party form (live preview),
 * the server action (validation before saving) and the CSV import. The database enforces the same rules again
 * (save_party_loas, licences_loa_format, parties_mfms_id_format, trg_party_derive).
 */

export const LOA_TYPES = ["FERTILIZER", "PESTICIDE", "SEED"] as const;
export type LoaType = (typeof LOA_TYPES)[number];
export const LOA_LABEL: Record<LoaType, string> = { FERTILIZER: "Fertilizer", PESTICIDE: "Pesticide", SEED: "Seed" };
/** form-field prefix per category: loa_fert_number, loa_fert_issue_date, ... */
export const LOA_PREFIX: Record<LoaType, string> = { FERTILIZER: "loa_fert", PESTICIDE: "loa_pest", SEED: "loa_seed" };

export interface LoaInput {
  type: LoaType;
  number: string;
  issue_date: string;
  renewal_date: string | null;
  expiry_date: string;
  verified: boolean;
}

const GSTIN_RE = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

/** MFMS ID: 6 or 7 digits. Returns an error message, or null when valid. */
export function mfmsIdError(v: string): string | null {
  return /^\d{6,7}$/.test(v.trim()) ? null : "MFMS ID must be 6 or 7 digits";
}

/** LOA number: F / P / S (matching the category) followed by 5 digits, e.g. F05189. */
export function loaNumberError(type: LoaType, v: string): string | null {
  const n = v.trim().toUpperCase();
  const letter = type[0];
  if (!/^[FPS]\d{5}$/.test(n)) return `${LOA_LABEL[type]} LOA number must be a letter and 5 digits, e.g. ${letter}05189`;
  if (n[0] !== letter) return `${LOA_LABEL[type]} LOA number must start with ${letter}`;
  return null;
}

/** PAN is characters 3-12 of a valid GSTIN; null when the GSTIN is not valid. */
export function panFromGstin(gstin: string | null | undefined): string | null {
  const g = (gstin ?? "").trim().toUpperCase();
  return GSTIN_RE.test(g) ? g.slice(2, 12) : null;
}

/** Same rule as public._party_display_name in the database (used for the live preview on the form). */
export function partyDisplayName(p: {
  name: string; proprietor_name?: string | null; addr_village?: string | null; mfms_id?: string | null;
  loa_applicable?: boolean; loas?: { type: string; number: string }[];
}): string {
  const concern = (p.name ?? "").trim();
  const prop = (p.proprietor_name ?? "").trim();
  const head = prop ? `${prop}(${concern || prop})` : concern;
  const ids: string[] = [];
  if (p.loa_applicable) {
    const by = (t: string) => p.loas?.find((l) => l.type === t && l.number.trim())?.number.trim().toUpperCase();
    const fert = by("FERTILIZER");
    if (fert) ids.push((p.mfms_id ?? "").trim() || fert);
    const pest = by("PESTICIDE"); if (pest) ids.push(pest);
    const seed = by("SEED"); if (seed) ids.push(seed);
  }
  if (ids.length) return `${head} - ${ids.join(", ")}`;
  const village = (p.addr_village ?? "").trim();
  return village ? `${head} - ${village}` : head;
}

/** Same rule as public._party_gst_name: the name an invoice is billed to. null = no GST details, the LOA name is used. */
export function partyGstName(p: {
  name: string; proprietor_name?: string | null; gstin?: string | null; gst_concern_name?: string | null;
  gst_proprietor_name?: string | null; mfms_id?: string | null;
}): string | null {
  const t = (v: string | null | undefined) => (v ?? "").trim();
  if (!t(p.gstin) && !t(p.gst_concern_name) && !t(p.gst_proprietor_name)) return null;
  const prop = t(p.gst_proprietor_name) || t(p.proprietor_name);
  return `${t(p.gst_concern_name) || t(p.name)}${prop ? `(${prop})` : ""}${t(p.mfms_id) ? `-${t(p.mfms_id)}` : ""}`;
}

/** Everything a party can be searched by: names, codes, LOA / MFMS / GST / PAN numbers, place of business, address, phones. */
export function partySearchText(p: { [k: string]: unknown; loas?: { licence_number: string }[] }): string {
  const r: Record<string, unknown> = p;
  return ["display_name", "name", "proprietor_name", "alias", "code", "gst_name", "gst_concern_name", "gst_proprietor_name", "gst_address",
          "gstin", "pan", "mfms_id", "trade_licence_no", "place_of_business", "addr_village", "post_office", "police_station",
          "sub_division", "district", "state", "pincode", "address", "phone", "phone_contact", "alt_phone", "alt_phone_contact", "email"]
    .map((k) => r[k]).concat((p.loas ?? []).map((l) => l.licence_number))
    .filter((v) => typeof v === "string" && v).join(" | ").toLowerCase();
}

/** Every word typed must be found somewhere ("kalna ghosh"). */
export const matchesSearch = (haystack: string, query: string) =>
  query.trim().toLowerCase().split(/\s+/).every((w) => haystack.includes(w));

const truthy = (v: string | null | undefined) => ["true", "yes", "y", "1", "on"].includes((v ?? "").trim().toLowerCase());

/**
 * Reads the LOA block of a party form (or CSV row). A category counts as ticked when its number is filled in
 * (the form only submits the fields of ticked categories). Returns the LOAs or field errors.
 */
export function readLoas(get: (key: string) => string | null | undefined): {
  applicable: boolean; loas: LoaInput[]; errors: Record<string, string[]>;
} {
  const errors: Record<string, string[]> = {};
  const loas: LoaInput[] = [];
  const anyNumber = LOA_TYPES.some((t) => (get(`${LOA_PREFIX[t]}_number`) ?? "").trim() !== "");
  const flag = get("loa_applicable");
  const applicable = flag == null || flag === "" ? anyNumber : truthy(flag);
  if (!applicable) return { applicable, loas, errors };

  for (const t of LOA_TYPES) {
    const pre = LOA_PREFIX[t];
    const number = (get(`${pre}_number`) ?? "").trim().toUpperCase();
    if (!number) continue;
    const issue = (get(`${pre}_issue_date`) ?? "").trim();
    const renewal = (get(`${pre}_renewal_date`) ?? "").trim();
    const expiry = (get(`${pre}_expiry_date`) ?? "").trim();
    const e = loaNumberError(t, number);
    if (e) errors[`${pre}_number`] = [e];
    if (!DATE_RE.test(issue)) errors[`${pre}_issue_date`] = ["Enter the issue date"];
    if (!DATE_RE.test(expiry)) errors[`${pre}_expiry_date`] = ["Enter the expiry date"];
    else if (DATE_RE.test(issue) && expiry < issue) errors[`${pre}_expiry_date`] = ["Expiry is before the issue date"];
    if (renewal && !DATE_RE.test(renewal)) errors[`${pre}_renewal_date`] = ["Invalid date"];
    else if (renewal && ((DATE_RE.test(issue) && renewal < issue) || (DATE_RE.test(expiry) && renewal > expiry))) {
      errors[`${pre}_renewal_date`] = ["Renewal date must be between the issue and expiry dates"];
    }
    loas.push({ type: t, number, issue_date: issue, renewal_date: renewal || null, expiry_date: expiry,
                verified: truthy(get(`${pre}_verified`)) });
  }
  if (loas.length === 0) errors.loa_applicable = ["LOA is marked applicable: tick Fertilizer, Pesticide or Seed and enter its number"];
  return { applicable, loas, errors };
}
