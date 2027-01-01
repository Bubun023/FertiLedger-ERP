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

/**
 * The licence boxes of the party form (090). A shop may be wholesaler AND retailer, with a fertilizer licence for each.
 * loa_fert (no level) is the CSV file and the dealer register: there the party's classification says which one it is.
 */
export type LoaLevel = "WHOLESALE" | "RETAIL" | "BOTH";
export type LoaSlot = { prefix: string; type: LoaType; level?: LoaLevel; label: string };
export const FERT_WHOLESALE: LoaSlot = { prefix: "loa_fertw", type: "FERTILIZER", level: "WHOLESALE", label: "Fertilizer wholesale licence" };
export const FERT_RETAIL: LoaSlot = { prefix: "loa_fertr", type: "FERTILIZER", level: "RETAIL", label: "Fertilizer retail licence" };
export const LOA_SLOTS: LoaSlot[] = [FERT_WHOLESALE, FERT_RETAIL,
  { prefix: "loa_pest", type: "PESTICIDE", label: "Pesticide licence" }, { prefix: "loa_seed", type: "SEED", label: "Seed licence" }];

/** Which box a licence on file belongs to; an older entry marked BOTH shows in both until corrected. */
export function inSlot(s: LoaSlot, l: { licence_type: string; loa_level?: string | null }, fertAuthorization?: string | null): boolean {
  if (l.licence_type !== s.type) return false;
  if (!s.level) return true;
  const level = l.loa_level ?? (fertAuthorization === "WHOLESALER" ? "WHOLESALE" : "RETAIL");
  return level === "BOTH" || level === s.level;
}

export interface LoaInput {
  type: LoaType;
  level?: LoaLevel;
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

/** Same rule as public._party_fms_ids: both FMS IDs of a wholesaler-retailer, otherwise the only one. */
export function fmsIdText(main: string | null | undefined, retail: string | null | undefined): string {
  const m = (main ?? "").trim(), r = (retail ?? "").trim();
  return m && r && m !== r ? `${m}/${r}` : m || r;
}

/** The IDs per box of the form. mfms_id is the wholesale (or the only) one; older records do not say which it is. */
export function fmsIdsOf(p: { mfms_id: string | null; mfms_id_retail: string | null; fert_authorization: string | null }): { wholesale: string; retail: string } {
  const m = p.mfms_id ?? "", r = p.mfms_id_retail ?? "";
  if (r) return { wholesale: m === r ? "" : m, retail: r };
  return p.fert_authorization === "WHOLESALER" || p.fert_authorization === "WHOLESALE_RETAIL" ? { wholesale: m, retail: "" } : { wholesale: "", retail: m };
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
          "gstin", "pan", "mfms_id", "mfms_id_retail", "trade_licence_no", "place_of_business", "addr_village", "post_office", "police_station",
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
  const slots: LoaSlot[] = [{ prefix: LOA_PREFIX.FERTILIZER, type: "FERTILIZER", label: "Fertilizer licence" }, ...LOA_SLOTS];
  const anyNumber = slots.some((s) => (get(`${s.prefix}_number`) ?? "").trim() !== "");
  const flag = get("loa_applicable");
  const applicable = flag == null || flag === "" ? anyNumber : truthy(flag);
  if (!applicable) return { applicable, loas, errors };

  for (const { prefix: pre, type: t, level } of slots) {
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
    loas.push({ type: t, ...(level && { level }), number, issue_date: issue, renewal_date: renewal || null, expiry_date: expiry,
                verified: truthy(get(`${pre}_verified`)) });
  }
  // wholesale and retail are two licences with two numbers (client, 2026-12-29)
  const w = loas.find((l) => l.level === "WHOLESALE"), r = loas.find((l) => l.level === "RETAIL");
  if (w && r && w.number === r.number) {
    errors[`${FERT_RETAIL.prefix}_number`] = ["Wholesale and retail have separate licence numbers: enter the retail number here, or clear the box that does not apply"];
  }
  if (loas.length === 0) errors.loa_applicable = ["LOA is marked applicable: tick Fertilizer, Pesticide or Seed and enter its number"];
  return { applicable, loas, errors };
}

// ─── The simple form (090) ────────────────────────────────────
/** What a customer is. A shop also says Retailer, Wholesaler or both. */
export const BUYER_KINDS = [
  ["SHOP", "Shop / dealer"], ["DISTRIBUTOR", "Distributor of another area"], ["FARMER", "Farmer"], ["COOPERATIVE", "Co-operative society"], ["FPO", "Farmer producer company (FPO)"],
  ["INSTITUTIONAL", "Institution / company, own use"],
] as const;

/** The ticks a party on file stands for: older records say it in party_type, in the flags or in both. */
export function partyRoles(p: { party_type: string; is_customer: boolean; is_supplier: boolean; is_cf_agent: boolean; is_transporter: boolean }) {
  return {
    is_customer: p.is_customer || p.party_type === "BOTH" || (p.party_type === "CUSTOMER" && !p.is_supplier && !p.is_cf_agent && !p.is_transporter),
    is_supplier: p.is_supplier || p.party_type === "SUPPLIER" || p.party_type === "BOTH",
    is_cf_agent: p.is_cf_agent || p.party_type === "CF_AGENT",
    is_transporter: p.is_transporter,
  };
}

/**
 * The form asks once what a party is; the columns the rest of the application reads (party_type, fert_authorization, the
 * wholesaler / retailer flags, loa_applicable, verification_mode) follow from the answers. null = not the simple form (CSV).
 */
export function readSimpleParty(get: (key: string) => string | null | undefined): null | {
  values: Record<string, string>; errors: Record<string, string[]>;
} {
  const kind = get("buyer_kind");
  if (kind == null) return null;
  const errors: Record<string, string[]> = {};
  const on = (k: string) => truthy(get(k));
  const has = (s: LoaSlot) => (get(`${s.prefix}_number`) ?? "").trim() !== "";
  const customer = on("is_customer"), supplier = on("is_supplier"), agent = on("is_cf_agent"), transporter = on("is_transporter");
  if (!customer && !supplier && !agent && !transporter) errors.roles = ["Tick what this party is: customer, supplier, C&F agent or transporter"];

  // a distributor (102) is a wholesaler, whatever is ticked; it may hold a retail licence too
  const distributor = customer && kind === "DISTRIBUTOR";
  const shop = !customer || kind === "SHOP" || distributor;
  const wNo = has(FERT_WHOLESALE), rNo = has(FERT_RETAIL);
  const w = shop && (distributor || (customer && on("is_wholesaler_licensed")) || wNo), r = shop && ((customer && !distributor && on("is_retailer_licensed")) || rNo);
  if (customer && shop && !w && !r) errors.shop = ["Tick Retailer, Wholesaler or both"];
  // for fertilizer the licences on file count; without any, what the shop says it is
  if (distributor && rNo && !wNo) errors[`${FERT_WHOLESALE.prefix}_number`] = ["A distributor needs a wholesale licence: enter its number here"];
  const level = distributor ? [true, rNo] : wNo || rNo ? [wNo, rNo] : [w, r];
  const authorization = !shop ? kind! : level[0] && level[1] ? "WHOLESALE_RETAIL" : level[0] ? "WHOLESALER" : level[1] ? "RETAILER" : "";

  // each fertilizer licence has its own FMS ID (091)
  const fmsW = (get("mfms_wholesale") ?? "").trim(), fmsR = (get("mfms_retail") ?? "").trim();
  for (const [key, id, no, what] of [["mfms_wholesale", fmsW, wNo, "wholesale"], ["mfms_retail", fmsR, rNo, "retail"]] as const) {
    if (id && mfmsIdError(id)) errors[key] = [`The ${what} FMS ID must be 6 or 7 digits`];
    else if (no && !id) errors[key] = [`Enter the ${what} FMS ID: it goes with the ${what} licence`];
  }
  if (fmsW && fmsW === fmsR) errors.mfms_retail = ["Wholesale and retail have separate FMS IDs: enter the retail ID here, or clear the box that does not apply"];

  const licensed = LOA_SLOTS.some(has);
  const reason = get("no_licence") ?? "";
  const pending = !licensed && reason === "PENDING";
  return {
    errors,
    values: {
      // a transporter is paid like a supplier
      party_type: customer ? (supplier ? "BOTH" : "CUSTOMER") : supplier ? "SUPPLIER" : agent ? "CF_AGENT" : "SUPPLIER",
      is_wholesaler_licensed: String(w), is_retailer_licensed: String(r), is_institutional: String(!shop && kind === "INSTITUTIONAL"),
      fert_authorization: authorization, is_distributor: String(distributor),
      mfms_id: fmsW || fmsR, mfms_id_retail: fmsR,
      loa_applicable: String(licensed || pending), loa_pending: String(pending),
      verification_mode: licensed || pending ? "" : reason,
    },
  };
}
