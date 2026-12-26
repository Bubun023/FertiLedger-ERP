"use client";

import { Fragment, useEffect, useRef, useState, useTransition } from "react";
import { ArrowLeft, ChevronDown, ChevronRight, Download, History, Search } from "lucide-react";
import { toast } from "sonner";
import { loadAuditLog } from "@/actions/audit";
import { downloadCsv } from "@/lib/csv-export";
import {
  changeText, CSV_HEADER, csvRow, fieldLabel, isOld, istParts, KINDS, kindInfo, leadChanges, lifeSummary, roleLabel, showValue, typeLabel, TYPES,
  type AuditFilter, type AuditPage, type AuditRow,
} from "@/lib/audit";

const PAGE = 50;
const EXPORT_MAX = 10000;
const EMPTY: AuditFilter = { from: "", to: "", kind: "", type: "", user: "", search: "" };

export default function AuditClient({ first, people }: { first: AuditPage; people: { id: string; name: string }[] }) {
  const [filter, setFilter] = useState<AuditFilter>(EMPTY);
  const [record, setRecord] = useState<AuditRow | null>(null);
  const [offset, setOffset] = useState(0);
  const [data, setData] = useState(first);
  const [open, setOpen] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [exporting, setExporting] = useState(false);
  const [pending, start] = useTransition();
  const [search, setSearch] = useState("");
  const latest = useRef(0);

  // one record's history ignores the other filters: it is the whole life of that entry
  const active: AuditFilter = record ? { record: record.record_id ?? "" } : filter;

  function show(f: AuditFilter, at: number, rec: AuditRow | null = null) {
    setFilter(rec ? filter : f); setRecord(rec); setOffset(at); setOpen(null);
    const n = ++latest.current;
    start(async () => {
      const r = await loadAuditLog(rec ? { record: rec.record_id ?? "" } : f, at, rec ? 200 : PAGE);
      if (n !== latest.current) return;                 // an older answer came late
      if ("error" in r) setError(r.error); else { setError(null); setData(r.data); }
    });
  }
  const set = (patch: AuditFilter) => show({ ...filter, search, ...patch }, 0);

  // search when typing stops
  useEffect(() => {
    if (search === (filter.search ?? "")) return;
    const t = setTimeout(() => show({ ...filter, search }, 0), 450);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [search]);

  async function exportCsv() {
    setExporting(true);
    try {
      const rows: AuditRow[] = [];
      let total = 1;
      while (rows.length < Math.min(total, EXPORT_MAX)) {
        const r = await loadAuditLog({ ...active, items: !record }, rows.length, 250);
        if ("error" in r) { toast.error(r.error); return; }
        total = r.data.total;
        if (!r.data.rows.length) break;
        rows.push(...r.data.rows);
      }
      downloadCsv(`audit-log-${istParts(new Date().toISOString()).date}.csv`, CSV_HEADER, rows.map(csvRow));
      if (total > EXPORT_MAX) toast.warning(`The file has the newest ${EXPORT_MAX} of ${total} entries. Choose a shorter period for the rest.`);
    } finally { setExporting(false); }
  }

  const all = Object.values(data.counts).reduce((a, b) => a + b, 0);
  const filtered = !!(filter.from || filter.to || filter.kind || filter.type || filter.user || filter.search);

  return (
    <div className="page-container space-y-4">
      <div className="page-header">
        <div>
          <h1 className="page-title">Audit Log</h1>
          <p className="page-subtitle">Who created, edited, deleted or cancelled what, and when. Nobody can change or remove these entries.</p>
        </div>
        <button type="button" onClick={exportCsv} disabled={exporting || !data.total} className="btn-secondary inline-flex items-center gap-2">
          <Download className="h-4 w-4" /> {exporting ? "Preparing…" : "Download (CSV)"}
        </button>
      </div>

      {record ? (
        <div className="card p-4">
          <button type="button" onClick={() => show(filter, 0)} className="inline-flex items-center gap-1 text-sm text-navy-700 hover:underline">
            <ArrowLeft className="h-4 w-4" /> Back to all entries
          </button>
          <h2 className="mt-2 text-base font-semibold text-ink">History of {typeLabel(record.table_name)} {record.record_label}</h2>
          {!pending && (
            <dl className="mt-3 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              {lifeSummary(data.rows).map((s) => {
                const t = istParts(s.row.at);
                return (
                  <div key={s.kind} className="rounded-lg border border-surface-border p-3">
                    <dt><span className={kindInfo(s.kind).badge}>{s.label}</span>{s.times > 1 && <span className="ml-2 text-xs text-ink-muted">{s.times} times</span>}</dt>
                    <dd className="mt-1.5 text-sm font-medium text-ink">{s.row.user_name}</dd>
                    <dd className="text-xs text-ink-muted">{t.date} {t.time}</dd>
                  </div>
                );
              })}
            </dl>
          )}
        </div>
      ) : (
        <div className="card space-y-3 p-4">
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-5">
            <label className="block min-w-0 text-xs text-ink-muted">From
              <input type="date" className="input mt-1 block w-full" value={filter.from} max={filter.to || undefined} onChange={(e) => set({ from: e.target.value })} /></label>
            <label className="block min-w-0 text-xs text-ink-muted">To
              <input type="date" className="input mt-1 block w-full" value={filter.to} min={filter.from || undefined} onChange={(e) => set({ to: e.target.value })} /></label>
            <label className="block min-w-0 text-xs text-ink-muted">User
              <select className="input mt-1 block w-full" value={filter.user} onChange={(e) => set({ user: e.target.value })}>
                <option value="">Everyone</option>
                {people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select></label>
            <label className="block min-w-0 text-xs text-ink-muted">Type
              <select className="input mt-1 block w-full" value={filter.type} onChange={(e) => set({ type: e.target.value })}>
                <option value="">All types</option>
                {Object.entries(TYPES).map(([g, tables]) => (
                  <optgroup key={g} label={g}>
                    <option value={`group:${g}`}>All: {g}</option>
                    {Object.entries(tables).map(([t, l]) => <option key={t} value={t}>{l}</option>)}
                  </optgroup>
                ))}
              </select></label>
            <label className="block min-w-0 text-xs text-ink-muted">Search
              <span className="relative mt-1 block">
                <Search className="pointer-events-none absolute left-2.5 top-1/2 h-4 w-4 -translate-y-1/2 text-ink-faint" />
                <input className="input block w-full" style={{ paddingLeft: "2.1rem" }} placeholder="Number, name, value…" maxLength={100} value={search} onChange={(e) => setSearch(e.target.value)} />
              </span></label>
          </div>
          <div className="flex flex-wrap gap-2">
            {[["", "All", all] as const, ...Object.entries(KINDS).filter(([k]) => data.counts[k] || filter.kind === k).map(([k, v]) => [k, v.label, data.counts[k] ?? 0] as const)]
              .map(([k, label, n]) => (
                <button key={k} type="button" aria-pressed={filter.kind === k} onClick={() => set({ kind: k })}
                  className={`rounded-full border px-3 py-1 text-xs font-medium ${filter.kind === k ? "border-navy-700 bg-navy-700 text-white" : "border-surface-border bg-white text-ink hover:bg-surface-subtle"}`}>
                  {label} {n.toLocaleString("en-IN")}
                </button>
              ))}
            {filtered && <button type="button" onClick={() => { setSearch(""); show(EMPTY, 0); }} className="px-2 py-1 text-xs text-navy-700 hover:underline">Clear filters</button>}
          </div>
        </div>
      )}

      {error && <div className="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-800">{error}</div>}

      <div className={`card overflow-hidden ${pending ? "opacity-60" : ""}`} aria-busy={pending}>
        {data.rows.length === 0 ? (
          <p className="p-10 text-center text-sm text-ink-muted">{filtered ? "No entries match these filters." : "Nothing has been recorded yet."}</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="data-table stack-phone w-full text-sm">
              <thead><tr><th>When</th><th>User</th><th>What happened</th><th>Entry</th><th>Details</th><th><span className="sr-only">Open</span></th></tr></thead>
              <tbody>
                {data.rows.map((r) => <Entry key={r.id} r={r} open={open === r.id} toggle={() => setOpen(open === r.id ? null : r.id)}
                  history={!record && r.record_id ? () => show(filter, 0, r) : undefined} />)}
              </tbody>
            </table>
          </div>
        )}
        {!record && data.total > PAGE && (
          <div className="flex items-center justify-between border-t border-surface-border px-4 py-3 text-sm text-ink-muted">
            <span>{offset + 1}–{Math.min(offset + PAGE, data.total)} of {data.total.toLocaleString("en-IN")}</span>
            <span className="flex gap-2">
              <button type="button" className="btn-secondary" disabled={pending || offset === 0} onClick={() => show(filter, offset - PAGE)}>Newer</button>
              <button type="button" className="btn-secondary" disabled={pending || offset + PAGE >= data.total} onClick={() => show(filter, offset + PAGE)}>Older</button>
            </span>
          </div>
        )}
      </div>
    </div>
  );
}

function Entry({ r, open, toggle, history }: { r: AuditRow; open: boolean; toggle: () => void; history?: () => void }) {
  const t = istParts(r.at);
  const lead = leadChanges(r, r.kind === "EDITED" ? 5 : 4);
  const more = r.changes.length - lead.length;
  return (
    <Fragment>
      <tr className="align-top">
        <td data-label="When" className="whitespace-nowrap"><span><span className="block text-ink">{t.date}</span><span className="text-xs text-ink-muted">{t.time}</span></span></td>
        <td data-label="User"><span><span className="block font-medium text-ink">{r.user_name ?? "Unknown"}</span>
          {r.user_email && r.user_email !== r.user_name && <span className="block break-all text-xs text-ink-muted">{r.user_email}</span>}
          {r.user_role && <span className="block text-xs text-ink-muted">{roleLabel(r.user_role)}</span>}</span></td>
        <td data-label="What happened"><span className={`${kindInfo(r.kind).badge} whitespace-nowrap`}>{r.kind === "OTHER" ? fieldLabel(r.action) : kindInfo(r.kind).label}</span></td>
        <td data-label="Entry"><span><span className="block text-xs text-ink-muted">{typeLabel(r.table_name)}</span><span className="block font-medium text-ink">{r.record_label ?? "-"}</span></span></td>
        <td className="min-w-[16rem] max-w-md">
          <ul className="space-y-0.5 text-xs text-ink">
            {lead.map((c) => <li key={c.field} className="break-words">{changeText(c, r.kind)}</li>)}
            {more > 0 && <li className="text-ink-muted">and {more} more field{more > 1 ? "s" : ""}</li>}
            {r.items > 0 && <li className="text-ink-muted">{r.items} item{r.items > 1 ? "s" : ""}</li>}
            {r.reason && <li className="break-words"><span className="text-ink-muted">Reason:</span> {r.reason}</li>}
          </ul>
          {!lead.length && !r.items && !r.reason && isOld(r) && <span className="text-xs text-ink-muted">Details were not recorded at that time</span>}
        </td>
        <td className="whitespace-nowrap">
          <button type="button" onClick={toggle} aria-expanded={open} className="inline-flex items-center gap-1 text-xs font-medium text-navy-700 hover:underline">
            {open ? <ChevronDown className="h-4 w-4" /> : <ChevronRight className="h-4 w-4" />} {open ? "Close" : "All details"}
          </button>
          {history && <button type="button" onClick={history} className="ml-4 inline-flex items-center gap-1 text-xs font-medium text-navy-700 hover:underline lg:ml-0 lg:mt-1.5 lg:flex">
            <History className="h-3.5 w-3.5" /> History</button>}
        </td>
      </tr>
      {open && <tr><td colSpan={6} className="bg-surface-subtle"><Details r={r} /></td></tr>}
    </Fragment>
  );
}

function Details({ r }: { r: AuditRow }) {
  const [items, setItems] = useState<AuditRow[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    if (!r.items) return;
    let on = true;
    loadAuditLog({ group: r.id }, 0, 500).then((x) => { if (on) { if ("error" in x) setError(x.error); else setItems(x.data.rows); } });
    return () => { on = false; };
  }, [r.id, r.items]);
  return (
    <div className="space-y-4 py-2">
      {r.changes.length > 0 ? <ChangeTable r={r} /> : <p className="text-xs text-ink-muted">{r.items ? "Only the items below were changed." : "No field values were recorded for this entry."}</p>}
      {r.items > 0 && (
        <div className="space-y-3">
          <h3 className="text-sm font-semibold text-ink">Items ({r.items})</h3>
          {error && <p className="text-xs text-red-700">{error}</p>}
          {!items && !error && <p className="text-xs text-ink-muted">Loading…</p>}
          {items?.map((i) => (
            <div key={i.id}>
              <p className="mb-1 text-xs"><span className={kindInfo(i.kind).badge}>{kindInfo(i.kind).label}</span> <span className="font-medium text-ink">{i.record_label ?? typeLabel(i.table_name)}</span></p>
              <ChangeTable r={i} />
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

function ChangeTable({ r }: { r: AuditRow }) {
  // a new or deleted entry has one value per field; a change has two
  const one = r.kind === "CREATED" || r.changes.every((c) => c.new === null) || r.changes.every((c) => c.old === null);
  if (one) {
    return (
      <dl className="grid gap-x-6 gap-y-1.5 rounded-lg border border-surface-border bg-white p-3 text-xs sm:grid-cols-2 lg:grid-cols-3">
        {r.changes.map((c) => {
          const v = c.new ?? c.old;
          return (
            <div key={c.field} className="flex justify-between gap-3 border-b border-surface-border/60 pb-1">
              <dt className="text-ink-muted">{fieldLabel(c.field)}</dt>
              <dd className="min-w-0 break-words text-right text-ink">{v === "[not shown]" ? "saved (never shown)" : showValue(v, c.field)}</dd>
            </div>
          );
        })}
      </dl>
    );
  }
  return (
    <div className="overflow-hidden rounded-lg border border-surface-border bg-white">
      <div className="grid grid-cols-[1fr_1fr_1fr] gap-3 border-b border-surface-border px-3 py-2 text-xs font-semibold text-ink-muted"><span>Field</span><span>Before</span><span>After</span></div>
      {r.changes.map((c) => {
        const hidden = c.old === "[not shown]" || c.new === "[not shown]";
        return (
          <div key={c.field} className="grid grid-cols-[1fr_1fr_1fr] gap-3 border-b border-surface-border/60 px-3 py-1.5 text-xs last:border-0">
            <span className="text-ink-muted">{fieldLabel(c.field)}</span>
            <span className="min-w-0 break-words text-red-700">{hidden ? "(never shown)" : showValue(c.old, c.field)}</span>
            <span className="min-w-0 break-words font-medium text-emerald-700">{hidden ? "changed" : showValue(c.new, c.field)}</span>
          </div>
        );
      })}
    </div>
  );
}
