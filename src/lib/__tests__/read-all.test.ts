import { describe, it, expect } from "vitest";
import { createClient } from "@supabase/supabase-js";
import { fullOrder, plainColumns, readAllFetch } from "../supabase/read-all";

type Row = { id: number; day: string };
const table = (n: number): Row[] => Array.from({ length: n }, (_, i) => ({ id: i, day: "2026-12-01" }));

/** An API that cuts every answer at 1000 rows without saying so. `shaky` = ties come in another order on each page. */
function api(rows: Row[], opts: { shaky?: boolean; failFrom?: number } = {}) {
  const calls: { method: string; url: URL }[] = [];
  const base = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input)); calls.push({ method: init?.method ?? "GET", url });
    const at = Number(url.searchParams.get("offset") ?? 0);
    if (opts.failFrom !== undefined && at >= opts.failFrom) return new Response(JSON.stringify({ message: "statement timeout" }), { status: 500 });
    const limit = Math.min(1000, Number(url.searchParams.get("limit") ?? 1000));
    const fixed = (url.searchParams.get("order") ?? "").includes("id.asc");
    const all = opts.shaky && !fixed && at > 0 ? [...rows].reverse() : rows;
    const part = all.slice(at, at + limit);
    return new Response(JSON.stringify(part), { status: 200, headers: { "content-range": part.length ? `${at}-${at + part.length - 1}/*` : "*/*" } });
  }) as typeof fetch;
  return { calls, db: createClient("http://x.test", "k", { global: { fetch: readAllFetch(base) }, auth: { persistSession: false } }) };
}
const distinct = (d: Row[] | null) => new Set((d ?? []).map((r) => r.id)).size;

describe("reading more rows than the API gives per request", () => {
  it("reads everything, and asks only once when nothing was cut", async () => {
    for (const [n, asked] of [[0, 1], [999, 1], [1000, 2], [1001, 2], [2500, 3]]) {
      const { db, calls } = api(table(n));
      const { data, error } = await db.from("t").select("id, day").order("id");
      expect(error).toBeNull();
      expect(data).toHaveLength(n); expect(distinct(data as Row[])).toBe(n);
      expect(calls).toHaveLength(asked);
    }
  });
  it("finds rows that a list with equal dates would lose between two pages", async () => {
    const { db } = api(table(2300), { shaky: true });
    const { data } = await db.from("t").select("id, day").order("day");
    expect(data).toHaveLength(2300); expect(distinct(data as Row[])).toBe(2300);
  });
  it("keeps limits and ranges, below and above 1000", async () => {
    const { db } = api(table(5000));
    expect((await db.from("t").select("id").limit(1000)).data).toHaveLength(1000);
    expect((await db.from("t").select("id").limit(1500)).data).toHaveLength(1500);
    const r = (await db.from("t").select("id, day").range(500, 2099)).data as Row[];
    expect([r.length, r[0].id, r[1599].id]).toEqual([1600, 500, 2099]);
  });
  it("fails as a whole when a later page fails", async () => {
    const { data, error } = await api(table(3000), { failFrom: 2000 }).db.from("t").select("id");
    expect(data).toBeNull(); expect(error?.message).toBe("statement timeout");
  });
  it("continues report functions but never calls a function that writes twice", async () => {
    expect((await api(table(1200)).db.rpc("rpt_stock_valuation")).data).toHaveLength(1200);
    const w = api(table(1200));
    await w.db.rpc("post_sales_invoice");
    await w.db.from("t").insert({ id: 1 }).select();
    expect(w.calls).toHaveLength(2);
  });
});

describe("the fixed order", () => {
  it("uses the table's own columns only", () => {
    expect(plainColumns("id,name,p:parties!fk(name,code),qty::text,total:amount,lines(id,x(y))")).toEqual(["id", "name"]);
    expect(plainColumns("*,parties(name)")).toBeNull();
    expect(plainColumns(null)).toBeNull();
  });
  it("keeps the list's order first", () => {
    const q = new URLSearchParams({ select: "id,day,parties(name)", order: "day.desc.nullslast" });
    expect(fullOrder(q, {})).toBe("day.desc.nullslast,id.asc");
    expect(fullOrder(new URLSearchParams({ select: "*,c:parties!fk(name),locations(name)" }), { id: 1, c: null, locations: { name: "x" }, tags: [], note: null })).toBe("id.asc,note.asc");
  });
});
