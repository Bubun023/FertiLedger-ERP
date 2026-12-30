/** The voucher list is read one page at a time; the filters live in the address (?status=&q=&from=&to=&page=). */

export const VOUCHER_PAGE_SIZE = 50;
export const VOUCHER_STATUSES = ["DRAFT", "POSTED", "CANCELLED"] as const;
export type VoucherStatus = (typeof VOUCHER_STATUSES)[number];
export type VoucherFilters = { status: VoucherStatus | "ALL"; q: string; from: string; to: string; page: number };

const isDate = (v: string) => /^\d{4}-\d{2}-\d{2}$/.test(v) && !Number.isNaN(Date.parse(v)) && new Date(v).toISOString().slice(0, 10) === v;

export type RawFilters = Record<string, string | string[] | undefined>;
/** One of the allowed values, in any case; anything else is "ALL". */
export function oneOf<T extends string>(raw: RawFilters, key: string, allowed: readonly T[]): T | "ALL" {
  const v = raw[key], s = (Array.isArray(v) ? v[0] : v ?? "").trim().toUpperCase();
  return allowed.find((a) => a === s) ?? "ALL";
}

/** Reads the filters from an address; anything that makes no sense is left out. */
export function voucherFilters(raw: Record<string, string | string[] | undefined> = {}): VoucherFilters {
  const s = (k: string) => { const v = raw[k]; return (Array.isArray(v) ? v[0] : v ?? "").trim(); };
  const status = s("status").toUpperCase();
  const page = Number(s("page"));
  return {
    status: (VOUCHER_STATUSES as readonly string[]).includes(status) ? (status as VoucherStatus) : "ALL",
    q: s("q").slice(0, 100), from: isDate(s("from")) ? s("from") : "", to: isDate(s("to")) ? s("to") : "",
    page: Number.isInteger(page) && page > 0 && page < 1_000_000 ? page : 1,
  };
}

/** The address of the list with these filters; what is not set stays out of it. */
export function voucherQuery(f: VoucherFilters): string {
  const p = new URLSearchParams();
  if (f.status !== "ALL") p.set("status", f.status);
  if (f.q.trim()) p.set("q", f.q.trim());
  if (f.from) p.set("from", f.from);
  if (f.to) p.set("to", f.to);
  if (f.page > 1) p.set("page", String(f.page));
  return p.size ? `?${p}` : "";
}

/** "contains this text" in any of the columns, for PostgREST's or(): the text is taken literally (%, _, comma, quote). */
export function containsAny(columns: string[], text: string): string {
  const like = `%${text.replace(/[\\%_]/g, "\\$&")}%`;
  const quoted = `"${like.replace(/[\\"]/g, "\\$&")}"`;
  return columns.map((c) => `${c}.ilike.${quoted}`).join(",");
}
