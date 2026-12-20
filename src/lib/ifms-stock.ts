/**
 * Maps the columns of an iFMS dealer stock report (CSV) to the import format of import_ifms_stock().
 * Pure functions - unit tested. Header names differ between portal reports, so headers are normalised
 * (lower-case, letters/digits only) and matched against known aliases.
 */
import { parseNumber } from "./fms-import";

export type IfmsField = "product_code" | "product_name" | "warehouse" | "opening" | "receipts" | "sales" | "closing";

const ALIASES: Record<IfmsField, string[]> = {
  product_code: ["productcode", "fmsproductcode", "productid", "fertilizercode", "fertilisercode", "materialcode", "skucode", "code"],
  product_name: ["product", "productname", "fertilizer", "fertiliser", "fertilizername", "fertilisername", "material", "materialname", "grade"],
  warehouse: ["warehouse", "warehousecode", "godown", "godowncode", "storagepoint", "location", "locationcode", "depot", "depotcode"],
  opening: ["opening", "openingstock", "openingbalance", "openingqty", "ob", "openingbalanceqty"],
  receipts: ["receipt", "receipts", "received", "receivedqty", "receiptqty", "inward", "inwardqty", "totalreceipt", "totalreceipts", "purchase", "purchases"],
  sales: ["sale", "sales", "sold", "saleqty", "salesqty", "soldqty", "outward", "outwardqty", "totalsale", "totalsales", "possale", "possales"],
  closing: ["closing", "closingstock", "closingbalance", "closingqty", "cb", "balance", "stockinhand", "availablestock", "currentstock"],
};

export const REQUIRED_FIELDS: IfmsField[] = ["product_code", "closing"];

export const FIELD_LABEL: Record<IfmsField, string> = {
  product_code: "Product code",
  product_name: "Product name",
  warehouse: "Warehouse code",
  opening: "Opening",
  receipts: "Receipts",
  sales: "Sales",
  closing: "Closing",
};

const norm = (h: string) => h.toLowerCase().replace(/[^a-z0-9]/g, "");

export interface ColumnMap {
  map: Partial<Record<IfmsField, number>>;
  missing: IfmsField[];
}

export function mapColumns(headers: string[]): ColumnMap {
  const normalised = headers.map(norm);
  const map: Partial<Record<IfmsField, number>> = {};
  const used = new Set<number>();
  (Object.keys(ALIASES) as IfmsField[]).forEach((field) => {
    const idx = normalised.findIndex((h, i) => !used.has(i) && ALIASES[field].includes(h));
    if (idx >= 0) { map[field] = idx; used.add(idx); }
  });
  return { map, missing: REQUIRED_FIELDS.filter((f) => map[f] === undefined) };
}

export interface IfmsStockLine {
  product_code: string;
  product_name?: string;
  warehouse?: string;
  opening?: number;
  receipts?: number;
  sales?: number;
  closing: number;
}

export interface BuildResult {
  lines: IfmsStockLine[];
  errors: { row: number; message: string }[];   // row = 1-based line number in the file (header = 1)
}

/** rows[0] must be the header row. Blank rows are skipped; numbers that cannot be read are reported, never guessed. */
export function buildLines(rows: string[][], cm: ColumnMap): BuildResult {
  const lines: IfmsStockLine[] = [];
  const errors: BuildResult["errors"] = [];
  const cell = (r: string[], f: IfmsField) => (cm.map[f] === undefined ? "" : (r[cm.map[f]!] ?? "").trim());

  rows.slice(1).forEach((r, i) => {
    const rowNo = i + 2;
    if (r.every((c) => c.trim() === "")) return;
    const code = cell(r, "product_code");
    if (!code) { errors.push({ row: rowNo, message: "Product code is empty" }); return; }

    const nums: Partial<Record<"opening" | "receipts" | "sales" | "closing", number>> = {};
    for (const f of ["opening", "receipts", "sales", "closing"] as const) {
      const raw = cell(r, f);
      if (raw === "") { if (f === "closing") { errors.push({ row: rowNo, message: "Closing quantity is empty" }); return; } continue; }
      const n = parseNumber(raw);
      if (Number.isNaN(n)) { errors.push({ row: rowNo, message: `${FIELD_LABEL[f]} "${raw}" is not a number` }); return; }
      if (n < 0) { errors.push({ row: rowNo, message: `${FIELD_LABEL[f]} is negative` }); return; }
      nums[f] = n;
    }

    lines.push({
      product_code: code,
      product_name: cell(r, "product_name") || undefined,
      warehouse: cell(r, "warehouse") || undefined,
      opening: nums.opening,
      receipts: nums.receipts,
      sales: nums.sales,
      closing: nums.closing!,
    });
  });
  return { lines, errors };
}
