/**
 * The hosted API returns at most "Max rows" (1000 by default) rows per request and says NOTHING when it leaves some
 * out, so a register or a total could silently be too low. This fetch, used by the server's Supabase clients,
 * notices an answer that was cut and reads the rest, so that every query is complete without paging by hand.
 *
 * - Table / view reads (GET) and the read-only functions named in READ_RPC. Writes are never repeated.
 * - `.limit(n)` and `.range(a, b)` are honoured, also above 1000 rows.
 * - Pages of a list whose order has ties may overlap: then one row comes twice and another is missing. A repeated row
 *   is noticed, and the list is read again ordered by every selected column as well.
 * - A page that fails fails the whole query: never a part of the rows.
 */
const READ_RPC = /\/rpc\/(rpt_|list_|get_expiring_batches|audit_people|fms_import_missing_in_portal|pending_)/;
const MAX_PAGES = 500;

/** Rows per request of the API; a full answer has a multiple of this. */
const apiMaxRows = () => Number(process.env.API_MAX_ROWS) || 1000;

type Fetch = typeof fetch;
type Row = Record<string, unknown>;

/** Selected columns of the table itself: no embedded tables, renamed or converted columns. Null = all ("*"). */
export function plainColumns(select: string | null): string[] | null {
  const items: string[] = [];
  let depth = 0, item = "", quoted = false;
  for (const c of (select ?? "*") + ",") {
    if (c === '"') quoted = !quoted;
    if (!quoted && c === "(") depth++;
    if (!quoted && c === ")") depth--;
    if (c === "," && depth === 0 && !quoted) { items.push(item.trim()); item = ""; } else item += c;
  }
  if (items.includes("*")) return null;
  return items.filter((i) => /^[a-z_][a-z0-9_]*$/i.test(i));
}

/** Names under which embedded tables appear in a row. */
function embedNames(select: string): string[] {
  return (select.match(/[a-z0-9_]+(?::[a-z0-9_]+)?(?:![a-z0-9_]+)*\(/gi) ?? []).map((m) => m.replace(/[:!(].*$/, ""));
}

/** The query's own order, then every plain column: rows that still tie are the same. */
export function fullOrder(params: URLSearchParams, row: Row): string {
  const select = params.get("select");
  const own = params.get("order");
  const embeds = new Set(embedNames(select ?? ""));
  const columns = plainColumns(select)
    ?? Object.keys(row).filter((k) => !embeds.has(k) && (row[k] === null || typeof row[k] !== "object"));
  const used = new Set((own ?? "").split(",").map((o) => o.split(".")[0]));
  return [...(own ? [own] : []), ...columns.filter((c) => !used.has(c)).map((c) => `${c}.asc`)].join(",");
}

const rowsIn = (r: Response) => {
  const m = /^(\d+)-(\d+)\//.exec(r.headers.get("content-range") ?? "");
  return m ? Number(m[2]) - Number(m[1]) + 1 : 0;
};

export function readAllFetch(base: Fetch = fetch): Fetch {
  return async (input, init) => {
    const first = await base(input, init);
    const cap = apiMaxRows();
    const got = first.ok ? rowsIn(first) : 0;
    if (got < cap || got % cap !== 0 || typeof input === "object" && "method" in input) return first;

    const url = new URL(String(input));
    const method = (init?.method ?? "GET").toUpperCase();
    if (!(method === "GET" || (method === "POST" && READ_RPC.test(url.pathname)))) return first;
    if (!url.pathname.includes("/rest/v1/")) return first;
    const start = Number(url.searchParams.get("offset") ?? 0);
    const wanted = url.searchParams.has("limit") ? Number(url.searchParams.get("limit")) : Infinity;
    if (got >= wanted) return first;

    /** Reads on from `rows`; returns the failed response, if any. */
    const readOn = async (rows: Row[], order?: string): Promise<Response | null> => {
      for (let page = 0; rows.length < wanted; page++) {
        if (page >= MAX_PAGES) throw new Error("This list is too long to read in one go. Please choose a shorter period or a filter.");
        const u = new URL(url);
        if (order) u.searchParams.set("order", order);
        u.searchParams.set("offset", String(start + rows.length));
        if (wanted !== Infinity) u.searchParams.set("limit", String(wanted - rows.length));
        const r = await base(u.toString(), init);
        // 416: the offset is the end of a counted list
        if (r.status === 416) return null;
        if (!r.ok) return r;
        const more = (await r.json()) as Row[];
        rows.push(...more);
        if (more.length === 0 || more.length % cap !== 0) return null;
      }
      return null;
    };

    let rows = (await first.json()) as Row[];
    const sample = rows[0];
    let failed = await readOn(rows);
    if (failed) return failed;
    if (rows.length > got && new Set(rows.map((r) => JSON.stringify(r))).size < rows.length) {
      const order = fullOrder(url.searchParams, sample);
      if (order) {
        rows = [];
        failed = await readOn(rows, order);
        if (failed) return failed;
      }
    }
    const headers = new Headers(first.headers);
    headers.delete("content-length");
    headers.delete("content-encoding");
    headers.set("content-range", `${start}-${start + rows.length - 1}/${(first.headers.get("content-range") ?? "/*").split("/")[1]}`);
    return new Response(JSON.stringify(rows), { status: 200, headers });
  };
}
