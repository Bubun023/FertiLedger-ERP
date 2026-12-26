// The daily printed pack: sums over rows that come from the same reports as the GST and ledger screens.
const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;

export type SaleLine = {
  doc_type: string; doc_number: string; original_number: string | null; party: string | null; product: string | null; unit: string | null;
  qty: number | null; taxable: number; cgst: number; sgst: number; igst: number; cess: number; doc_total: number | null;
};
export type PackDoc = { key: string; type: string; number: string; ref: string | null; party: string | null; taxable: number; gst: number; total: number };
export type PackGoods = { product: string; unit: string; qty: number; taxable: number };

const SALE_LABEL: Record<string, string> = {
  INVOICE: "Tax invoice", COUNTER_MEMO: "Counter memo", CREDIT_NOTE: "Credit note", FARMER_SALE: "Farmer sale", FARMER_SALE_CANCEL: "Farmer sale cancelled",
};
/** One row per document from line-wise rows; an invoice also says cash or credit. */
export function saleDocs(lines: SaleLine[], saleTypes: Map<string, string>): PackDoc[] {
  const docs = new Map<string, PackDoc>();
  for (const l of lines) {
    const key = `${l.doc_type}|${l.doc_number}`;
    const st = l.doc_type === "INVOICE" ? saleTypes.get(l.doc_number) : undefined;
    const d = docs.get(key) ?? { key, type: (SALE_LABEL[l.doc_type] ?? l.doc_type) + (st ? `, ${st.toLowerCase().replace(/_/g, " ")}` : ""),
      number: l.doc_number, ref: l.original_number, party: l.party, taxable: 0, gst: 0, total: 0 };
    d.taxable = r2(d.taxable + Number(l.taxable));
    d.gst = r2(d.gst + Number(l.cgst) + Number(l.sgst) + Number(l.igst) + Number(l.cess));
    d.total = r2(d.total + Number(l.doc_total ?? 0));
    docs.set(key, d);
  }
  return Array.from(docs.values());
}

/** Net quantity and value sold per product (returned goods deducted). Lines without a product are value adjustments. */
export function goodsSold(lines: SaleLine[]): PackGoods[] {
  const m = new Map<string, PackGoods>();
  for (const l of lines) {
    if (!l.product) continue;
    const key = `${l.product}|${l.unit ?? ""}`;
    const g = m.get(key) ?? { product: l.product, unit: l.unit ?? "", qty: 0, taxable: 0 };
    g.qty = Math.round((g.qty + Number(l.qty ?? 0)) * 1000) / 1000;
    g.taxable = r2(g.taxable + Number(l.taxable));
    m.set(key, g);
  }
  return Array.from(m.values()).sort((a, b) => a.product.localeCompare(b.product));
}

/** Total per type / payment mode, in the order they first appear. */
export function totalsBy<T>(rows: T[], label: (r: T) => string, amount: (r: T) => number): { label: string; count: number; total: number }[] {
  const m = new Map<string, { label: string; count: number; total: number }>();
  for (const r of rows) {
    const t = m.get(label(r)) ?? { label: label(r), count: 0, total: 0 };
    t.count++; t.total = r2(t.total + amount(r));
    m.set(t.label, t);
  }
  return Array.from(m.values());
}
export const sumOf = <T,>(rows: T[], amount: (r: T) => number) => r2(rows.reduce((a, r) => a + amount(r), 0));

/** The day to print: a real date not after today, otherwise today. */
export function packDate(wanted: string | undefined, today: string): string {
  if (!wanted || !/^\d{4}-\d{2}-\d{2}$/.test(wanted) || wanted > today) return today;
  const d = new Date(`${wanted}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === wanted ? wanted : today;
}
export const dayBefore = (iso: string) => new Date(Date.parse(`${iso}T00:00:00Z`) - 864e5).toISOString().slice(0, 10);
