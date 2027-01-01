import type { PartyRecord } from "@/actions/parties";
import { oneOf, type RawFilters } from "./voucher-list";

/** The Parties list, one page at a time by name (rpt_parties, migration 103); the filters live in the address. */
export const PARTY_APPROVALS = ["PENDING", "APPROVED", "REJECTED"] as const;
export type PartyApproval = (typeof PARTY_APPROVALS)[number];
export type PartyFilters = { archived: boolean; approval: PartyApproval | "ALL"; district: string; sub: string; q: string; page: number };
export type PartyList = {
  rows: PartyRecord[]; total: number;
  /** parties in the list without any filter */
  all: number;
  /** per approval, with the other filters as they are */
  counts: Partial<Record<PartyApproval, number>>;
  /** [district, sub-division] pairs that occur */
  areas: [string | null, string | null][];
  /** ids of everything that matches, only when the filter is "waiting for approval" */
  waiting: string[];
  filters: PartyFilters;
};

export function partyFilters(raw: RawFilters = {}): PartyFilters {
  const s = (k: string) => { const v = raw[k]; return (Array.isArray(v) ? v[0] : v ?? "").trim().slice(0, 100); };
  const page = Number(s("page"));
  return { archived: s("archived") === "1", approval: oneOf(raw, "approval", PARTY_APPROVALS), district: s("district"), sub: s("sub"), q: s("q"),
           page: Number.isInteger(page) && page > 0 && page < 1_000_000 ? page : 1 };
}

export function partyQuery(f: PartyFilters): string {
  const p = new URLSearchParams();
  if (f.archived) p.set("archived", "1");
  if (f.approval !== "ALL") p.set("approval", f.approval.toLowerCase());
  if (f.district) p.set("district", f.district);
  if (f.sub) p.set("sub", f.sub);
  if (f.q.trim()) p.set("q", f.q.trim());
  if (f.page > 1) p.set("page", String(f.page));
  return p.size ? `?${p}` : "";
}

/** Districts, and the sub-divisions of the chosen district, for the two filters. */
export function partyAreas(areas: PartyList["areas"], district: string): { districts: string[]; subs: string[] } {
  const uniq = (v: (string | null)[]) => Array.from(new Set(v.filter((x): x is string => !!x))).sort();
  return { districts: uniq(areas.map((a) => a[0])), subs: uniq(areas.filter((a) => !district || a[0] === district).map((a) => a[1])) };
}
