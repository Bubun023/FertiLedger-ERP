import { describe, it, expect } from "vitest";
import { parseCsv } from "../csv";
import { mapColumns, buildLines } from "../ifms-stock";

describe("iFMS stock statement: column mapping", () => {
  it("recognises common portal headers in any case or spacing", () => {
    const cm = mapColumns(["Sl No", "Product Code", "Fertilizer Name", "Godown Code", "Opening Stock", "Total Receipt", "Total Sale", "Closing Stock"]);
    expect(cm.missing).toEqual([]);
    expect(cm.map).toEqual({ product_code: 1, product_name: 2, warehouse: 3, opening: 4, receipts: 5, sales: 6, closing: 7 });
  });
  it("reports the required columns it cannot find", () => {
    expect(mapColumns(["Product", "Opening"]).missing).toEqual(["product_code", "closing"]);
  });
  it("never maps two fields to the same column", () => {
    const cm = mapColumns(["Code", "Balance"]);
    expect(cm.map.product_code).toBe(0);
    expect(cm.map.closing).toBe(1);
    expect(cm.map.product_name).toBeUndefined();
  });
});

describe("iFMS stock statement: lines", () => {
  const file = [
    "Product Code,Product,Warehouse,Opening,Receipts,Sales,Closing",
    "U01,Urea 45kg,WH1,10.5,\"1,200\",300,910.5",
    "D02,DAP,,0,,,25",
    ",,,,,,",
    "M03,MOP,,abc,0,0,5",
    "P04,SSP,,0,0,0,",
    "K05,Potash,,-1,0,0,4",
    ",No code,,0,0,0,4",
  ].join("\n");
  const rows = parseCsv(file);
  const { lines, errors } = buildLines(rows, mapColumns(rows[0]));

  it("reads numbers with thousands separators and keeps missing columns empty", () => {
    expect(lines).toEqual([
      { product_code: "U01", product_name: "Urea 45kg", warehouse: "WH1", opening: 10.5, receipts: 1200, sales: 300, closing: 910.5 },
      { product_code: "D02", product_name: "DAP", warehouse: undefined, opening: 0, receipts: undefined, sales: undefined, closing: 25 },
    ]);
  });
  it("reports bad rows with their file line numbers and skips blank rows", () => {
    expect(errors.map((e) => e.row)).toEqual([4, 5, 6, 7]);
    expect(errors[0].message).toMatch(/Opening "abc" is not a number/);
    expect(errors[1].message).toMatch(/Closing quantity is empty/);
    expect(errors[2].message).toMatch(/negative/);
    expect(errors[3].message).toMatch(/Product code is empty/);
  });
});
