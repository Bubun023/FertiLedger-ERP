'use client';

import { Search } from 'lucide-react';
import { cn } from '@/lib/utils';

type Filters = { status: string; show: string; from: string; to: string };
/** Status buttons with their counts, extra "show only" buttons, search box and dates of a paged list (see useListFilters). */
export default function ListFilterBar<F extends Filters>({ filters, counts, statuses, shows, placeholder, search, setSearch, go, first }: {
  filters: F; counts: Record<string, number>; statuses: [F['status'], string][]; shows: [F['show'], string][];
  placeholder: string; search: string; setSearch: (v: string) => void; go: (change: Partial<F>) => void;
  /** buttons in place of "All" */
  first?: { label: string; on: boolean; change: Partial<F> }[];
}) {
  const n = (k: string) => (counts[k] ?? 0).toLocaleString('en-IN');
  const pill = (key: string, label: string, on: boolean, change: Partial<Filters>) => (
    <button key={key} onClick={() => go(change as Partial<F>)} aria-pressed={on}
      className={cn('rounded-full border px-3 py-1 text-xs font-medium transition-colors', on ? 'bg-navy-950 text-white border-navy-950' : 'border-surface-border text-ink-muted hover:bg-surface-subtle')}>
      {label}
    </button>
  );
  return (
    <div className="space-y-3">
      <div className="flex flex-wrap gap-2">
        {first ? first.map((b) => pill(b.label, b.label, b.on, b.change)) : pill('ALL', 'All', filters.status === 'ALL', { status: 'ALL' })}
        {statuses.map(([v, label]) => pill(v, `${label} (${n(v)})`, filters.status === v, { status: v }))}
        {shows.length > 0 && <span className="mx-1 hidden w-px bg-surface-border sm:block" />}
        {shows.map(([v, label]) => pill(v, `${label} (${n(v)})`, filters.show === v, { show: filters.show === v ? 'ALL' : v }))}
      </div>
      <div className="flex flex-wrap items-center gap-3">
        <div className="relative w-full sm:w-80">
          <Search className="absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-ink-faint" />
          <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder={placeholder} aria-label="Search" className="form-input w-full pl-9 text-sm" />
        </div>
        <span className="flex items-center gap-2 text-xs text-ink-muted">
          <input type="date" value={filters.from} max={filters.to || undefined} onChange={(e) => go({ from: e.target.value } as Partial<F>)} className="form-input w-36 text-sm" aria-label="From date" title="From date" />
          to
          <input type="date" value={filters.to} min={filters.from || undefined} onChange={(e) => go({ to: e.target.value } as Partial<F>)} className="form-input w-36 text-sm" aria-label="To date" title="To date" />
        </span>
      </div>
    </div>
  );
}
