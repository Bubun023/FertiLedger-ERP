/**
 * The client's O-form register (PARTY_MASTER, sheet MAIN-OFORM) -> parties. The register is a log: a dealer appears once per
 * amendment / renewal, so rows are merged per fertilizer LOA number (the latest entry wins, blanks never overwrite).
 * Contradictions are not guessed at: they are listed for correction. Pure functions, unit tested with made-up data.
 */
import { parseCsv } from "./csv";
import { normaliseHeader, parseDate } from "./data-import";

export type LoaDates = { issue_date: string; renewal_date: string | null; expiry_date: string };
export type RegisterDealer = {
  loa: string; rows: string; name: string; proprietor_name: string; mfms_id: string; phone: string; alt_phone: string;
  fert_authorization: "RETAILER" | "WHOLESALER"; sub_division: string; addr_village: string; post_office: string; police_station: string;
  address: string; district: string; pincode: string; state: string; state_code: string;
  /** null = the dealer can be added, but the LOA cannot be recorded yet */
  dates: LoaDates | null;
  notes: string[];
};
export type RegisterIssue = { rows: string; loa: string; mfms_id: string; proprietor: string; concern: string; problem: string };
export type ParsedRegister = { error?: string; rowCount: number; dealers: RegisterDealer[]; corrections: RegisterIssue[]; applicants: RegisterIssue[] };

const REQUIRED = ["fert_loa", "mfms_id", "prop_name_loa", "concern_name_loa"];
export const isRegisterFile = (headers: string[]) => REQUIRED.every((c) => headers.includes(c));

type Row = Record<string, string> & { _sl: string; _seq: string; _date: string };

/** "M/S " is a form of address, not part of the name. "MS X" only loses it when X is the proprietor. */
export function cleanName(v: string, proprietor = ""): string {
  const s = v.replace(/\s+/g, " ").trim().replace(/^M\s*\/\s*S\b\.?\s*/i, "").trim();
  const bare = s.replace(/^MS\.?\s+/i, "");
  return bare !== s && bare.toUpperCase() === proprietor.toUpperCase() ? bare : s;
}

/** 10-digit mobiles found in the cell (spaces, +91 and two numbers in one cell are common). */
export function mobiles(v: string): string[] {
  const out: string[] = [];
  for (const part of v.split(/[,/;]/)) {
    const d = part.replace(/\D/g, "").replace(/^(?:91|0)(?=[6-9]\d{9}$)/, "");
    if (/^[6-9]\d{9}$/.test(d) && !out.includes(d)) out.push(d);
  }
  return out;
}

/** "AT-X, JL:1, PO-Y, PS-Z, BLOCK-B, DIST-D, PIN-123456" (also "AT+PO-X"). JL / DAG / ward and the block go to the address line. */
export function splitAddress(v: string) {
  const out = { addr_village: "", post_office: "", police_station: "", address: "", district: "", pincode: "" };
  const extra: string[] = [];
  const place = (s: string) => {
    const m = /^([^,(]*)(.*)$/.exec(s.trim())!;
    const rest = m[2].replace(/^[,\s]+/, "").replace(/^\((.*?)\)/, "$1").replace(/^[,\s]+/, "").trim();
    if (rest) extra.push(rest);
    return m[1].trim();
  };
  const parts = v.replace(/\s+/g, " ").trim().split(/,\s*(?=(?:AT\s*\+\s*PO|AT|PO|PS|BLOCK|DIST|PIN)\s*-)/i);
  let block = "";
  for (const p of parts) {
    const m = /^(AT\s*\+\s*PO|AT|PO|PS|BLOCK|DIST|PIN)\s*-\s*(.*)$/i.exec(p.trim());
    if (!m) { if (p.trim()) extra.push(p.trim()); continue; }
    const key = m[1].toUpperCase().replace(/\s/g, "");
    const val = m[2].replace(/^AT\s*-\s*/i, "").trim();
    if (key === "AT+PO") out.addr_village = out.post_office = place(val);
    else if (key === "AT") out.addr_village = place(val);
    else if (key === "PO") out.post_office = place(val);
    else if (key === "PS") out.police_station = place(val);
    else if (key === "BLOCK") block = val.replace(/\s*-\s*/g, "-");
    else if (key === "DIST") out.district = val;
    else if (/^\d{6}$/.test(val)) out.pincode = val;
  }
  out.address = [...extra, block && `BLOCK ${block}`].filter(Boolean).join(", ");
  return out;
}

export function subDivision(authority: string, agri: string): string {
  const a = /^A\.?D\.?A\.?\s*\(ADMN\.?\)\s*(.+)$/i.exec(authority.trim())?.[1] ?? /^ADA\s+(.+)$/i.exec(agri.trim())?.[1] ?? "";
  const s = a.toUpperCase().replace(/\s*SUB-?\s*DIVISION$/, "").trim();
  return s === "MEDINIPUR" ? "MEDINIPUR SADAR" : s;
}

const COMMON = new Set(["KUMAR", "KRISHI", "BHANDAR", "BHANDER", "KENDRA", "STORE", "STORES", "TRADERS", "TRADER", "TRADING", "FERTILIZER", "FERTILISER",
  "FERTILIZERS", "ENTERPRISE", "GHAR", "AGRO", "SEEDS", "CHANDRA", "NATH"]);
/** the first letters of the distinctive words: spellings vary (Subodh / Subhodh, Pal / Paul) */
const words = (r: Row) => new Set(`${r.prop_name_loa} ${r.concern_name_loa}`.toUpperCase().split(/[^A-Z]+/).filter((w) => w.length >= 4 && !COMMON.has(w)).map((w) => w.slice(0, 3)));
const AADHAAR = /(?<!\d)\d{4}\s?\d{4}\s?\d{4}(?!\d)/;

export function readDates(r: Record<string, string>): { dates: LoaDates | null; problem: string | null } {
  const raw = (k: string) => (/^(na|n\/a|-|nil)?$/i.test(r[k] ?? "") ? "" : r[k]);
  const [i, n, e] = ["issue_date", "renewal_date", "valid_upto_date"].map(raw);
  if (!i && !n && !e) return { dates: null, problem: null };
  const [issue, renewal, expiry] = [i, n, e].map((x) => (x ? parseDate(x) : ""));
  if (issue === null || renewal === null || expiry === null) return { dates: null, problem: "an LOA date cannot be read" };
  if (!issue || !expiry) return { dates: null, problem: `the ${!issue ? "issue" : "expiry"} date of the LOA is missing` };
  if (expiry <= issue || (renewal && (renewal < issue || renewal > expiry))) {      // renewal = expiry is how a first-term LOA is written (renewal due)
    return { dates: null, problem: `the LOA dates do not fit together (issue ${i}, renewal ${n || "none"}, valid up to ${e})` };
  }
  return { dates: { issue_date: issue, renewal_date: renewal || null, expiry_date: expiry }, problem: null };
}

export function parseRegister(text: string): ParsedRegister {
  const out: ParsedRegister = { rowCount: 0, dealers: [], corrections: [], applicants: [] };
  const table = parseCsv(text);
  const headers = (table[0] ?? []).map(normaliseHeader);
  if (!isRegisterFile(headers)) {
    return { ...out, error: "This is not the O-form register: the first row must have the columns FERT_LOA, MFMS_ID, PROP_NAME_LOA and CONCERN_NAME_LOA." };
  }
  const slCol = headers.findIndex((h) => /^sl/.test(h));
  const rows: Row[] = [];
  table.slice(1).forEach((cells, i) => {
    const r = { _sl: (slCol >= 0 && cells[slCol]?.trim()) || String(i + 1), _seq: String(i).padStart(6, "0"), _date: "" } as Row;
    headers.forEach((h, c) => { if (h) r[h] = (cells[c] ?? "").trim(); });
    if (!["fert_loa", "mfms_id", "prop_name_loa", "concern_name_loa"].some((k) => r[k])) return;      // only a serial number
    r._date = parseDate(r.dated ?? "") ?? "";
    rows.push(r);
  });
  out.rowCount = rows.length;
  const issue = (rs: Row[], problem: string): RegisterIssue => {
    const last = rs[rs.length - 1];
    const safe = (s: string) => s.replace(new RegExp(AADHAAR, "g"), "[Aadhaar number removed]");
    return { rows: rs.map((r) => r._sl).join(", "), loa: last.fert_loa, mfms_id: last.mfms_id, proprietor: safe(last.prop_name_loa), concern: safe(last.concern_name_loa), problem };
  };

  const byLoa = new Map<string, Row[]>();
  const noLoa: Row[] = [];
  for (const r of rows) {
    const loa = /^\W*F\s?(\d{5})\W*$/i.exec(r.fert_loa)?.[1];
    if (loa) byLoa.set(`F${loa}`, [...(byLoa.get(`F${loa}`) ?? []), r]); else noLoa.push(r);
  }
  const validMfms = (v: string) => /^\d{6,7}$/.test(v);
  const mfmsLoas = new Map<string, Set<string>>();
  byLoa.forEach((rs, loa) => rs.forEach((r) => { if (validMfms(r.mfms_id)) mfmsLoas.set(r.mfms_id, (mfmsLoas.get(r.mfms_id) ?? new Set()).add(loa)); }));

  byLoa.forEach((rs, loa) => {
    rs.sort((a, b) => a._date.localeCompare(b._date) || a._seq.localeCompare(b._seq));
    const latest = (k: string, ok: (v: string) => boolean = (v) => v !== "") => [...rs].reverse().find((r) => ok(r[k] ?? ""))?.[k] ?? "";
    const problems: string[] = [];

    const ids = Array.from(new Set(rs.map((r) => r.mfms_id).filter(validMfms)));
    if (ids.length > 1) problems.push(`LOA ${loa} has different MFMS IDs: ${ids.join(", ")}`);
    for (const id of ids) {
      const others = Array.from(mfmsLoas.get(id)!).filter((l) => l !== loa);
      if (others.length) problems.push(`MFMS ID ${id} is also on LOA ${others.join(", ")}`);
    }
    const sets = rs.map(words).filter((s) => s.size);
    if (sets.some((a, i) => sets.slice(i + 1).some((b) => !Array.from(a).some((w) => b.has(w))))) problems.push(`LOA ${loa} is entered for different people`);
    const named = (v: string) => /[A-Za-z]{2}/.test(v) && !AADHAAR.test(v);
    const prop = cleanName(latest("prop_name_loa", named));
    const concern = cleanName(latest("concern_name_loa", named), prop) || prop;
    if (!concern) problems.push("the dealer has no name");
    if (problems.length) { out.corrections.push(issue(rs, problems.join("; "))); return; }

    const notes: string[] = [];
    // the renewal that runs longest is the current LOA
    const read = rs.map(readDates);
    let dates = read.map((d) => d.dates).filter((d): d is LoaDates => !!d).sort((a, b) => a.expiry_date.localeCompare(b.expiry_date)).pop() ?? null;
    if (!dates) notes.push(read.map((d) => d.problem).filter(Boolean).pop() ?? "the LOA dates are missing");
    if (!ids.length) { notes.push("the MFMS ID is missing"); dates = null; }
    const phoneCell = latest("phone");
    const phones = mobiles(phoneCell);
    if (phoneCell && !phones.length) notes.push(`the phone number "${phoneCell}" is not a 10-digit mobile`);
    const authority = latest("license_authority");
    const wb = /MEDINIPUR|GHATAL|KHARAGPUR/i.test(authority);
    out.dealers.push({
      loa, rows: rs.map((r) => r._sl).join(", "), name: concern, proprietor_name: prop, mfms_id: ids[0] ?? "",
      phone: phones[0] ?? "", alt_phone: phones[1] ?? "",
      fert_authorization: /^w/i.test(latest("dealer_type")) ? "WHOLESALER" : "RETAILER",
      sub_division: subDivision(authority, latest("agri_sub_division")), ...splitAddress(latest("address")),
      state: wb ? "West Bengal" : "", state_code: wb ? "19" : "", dates, notes,
    });
  });
  out.dealers.sort((a, b) => a.loa.localeCompare(b.loa));

  // no LOA number: a new application is not a dealer yet; anything else needs its number
  const known = new Set(Array.from(byLoa.values()).flat().map((r) => cleanName(r.prop_name_loa).toUpperCase()).filter(Boolean));
  for (const r of noLoa) {
    if (validMfms(r.mfms_id) && mfmsLoas.has(r.mfms_id)) continue;                // the same dealer has an LOA row
    if (/^NEW/i.test(r.fert_loa)) {
      if (!known.has(cleanName(r.prop_name_loa).toUpperCase())) out.applicants.push(issue([r], "New licence applied for; no LOA number yet"));
    } else out.corrections.push(issue([r], r.fert_loa ? `"${r.fert_loa}" is not an LOA number (F and 5 digits)` : "the LOA number is missing"));
  }
  return out;
}
