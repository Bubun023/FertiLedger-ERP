/** Shapes and sums of the purchase analytics page (rpt_purchase_analytics, migration 098). Pure. */
export type Measure = "bills" | "tonnes" | "value" | "gross" | "qty";
export type Cell = { bills: number; qty?: number; tonnes: number | null; value: number; gross: number };
export type SupplierKind = "COMPANY" | "WHOLESALER" | "UNMARKED";
export type AnalyticsRow = {
  id: string; name: string; code: string | null; kind: SupplierKind | null; category: string | null; unit: string | null; months: Record<string, Cell>;
};
export type Analytics = {
  rows: AnalyticsRow[]; totals: Record<string, Cell>; not_weighed: string[]; unmarked: number; drafts: number; debit_notes: number;
};
export type GroupBy = "SUPPLIER" | "PRODUCT";

export const KINDS: [SupplierKind, string][] = [["COMPANY", "Companies"], ["WHOLESALER", "Other wholesalers"], ["UNMARKED", "Not marked yet"]];
export const MEASURES: [Measure, string][] = [["bills", "Number of bills"], ["tonnes", "Quantity (tonnes)"], ["qty", "Quantity (own unit)"], ["value", "Amount before GST"], ["gross", "Amount with GST"]];
export const MAX_MONTHS = 24;

/** "2026-10", "2026-11", ... between two dates, both included. */
export function monthsBetween(from: string, to: string): string[] {
  const out: string[] = [];
  let [y, m] = from.split("-").map(Number);
  const end = to.slice(0, 7);
  for (let k = `${y}-${String(m).padStart(2, "0")}`; k <= end && out.length < 240; k = `${y}-${String(m).padStart(2, "0")}`) {
    out.push(k);
    if (++m > 12) { m = 1; y++; }
  }
  return out;
}

const NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
export const monthLabel = (k: string) => `${NAMES[Number(k.slice(5)) - 1]} ${k.slice(0, 4)}`;

const digits: Record<Measure, number> = { bills: 0, tonnes: 3, qty: 3, value: 2, gross: 2 };
export const roundTo = (n: number, m: Measure) => Number((n + Number.EPSILON * Math.sign(n)).toFixed(digits[m])) + 0;

/** The figure of a cell; null = cannot be given (not weighed) or nothing bought. */
export const pick = (c: Cell | undefined, m: Measure): number | null => (c ? c[m] ?? null : null);

/** Sum over months; null when there is no figure at all. */
export function sumCells(months: Record<string, Cell>, m: Measure): number | null {
  const v = Object.values(months).map((c) => pick(c, m)).filter((x): x is number => x !== null);
  return v.length ? roundTo(v.reduce((a, b) => a + b, 0), m) : null;
}

/** One row's months added up over several rows (a supplier group). Bills of different suppliers are different bills. */
export function addRows(rows: AnalyticsRow[], month: string, m: Measure): number | null {
  const v = rows.map((r) => pick(r.months[month], m)).filter((x): x is number => x !== null);
  return v.length ? roundTo(v.reduce((a, b) => a + b, 0), m) : null;
}

export const show = (n: number | null, m: Measure) => (n === null ? "–" : n.toLocaleString("en-IN", m === "value" || m === "gross" ? { minimumFractionDigits: 2, maximumFractionDigits: 2 } : { maximumFractionDigits: 3 }));

/** First day of ranges offered as buttons, for a given "today" (Indian date). */
export function presets(today: string): [string, string, string][] {
  const [y, m] = today.split("-").map(Number);
  const back = (n: number) => { const t = y * 12 + (m - 1) - n; return `${Math.floor(t / 12)}-${String((t % 12) + 1).padStart(2, "0")}-01`; };
  const fy = m >= 4 ? y : y - 1;
  return [["This month", back(0), today], ["Last 3 months", back(2), today], [`FY ${fy}-${String(fy + 1).slice(2)}`, `${fy}-04-01`, today],
          [`FY ${fy - 1}-${String(fy).slice(2)}`, `${fy - 1}-04-01`, `${fy}-03-31`]];
}
