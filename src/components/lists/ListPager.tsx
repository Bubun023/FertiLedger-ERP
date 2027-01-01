import { ChevronLeft, ChevronRight } from 'lucide-react';

/** "51 to 100 of 2,400 vouchers, newest first" with Newer / Older. */
export default function ListPager({ page, size, shown, total, noun, loading, onPage, byName }: { page: number; size: number; shown: number; total: number; noun: string; loading: boolean; onPage: (page: number) => void; /** sorted by name instead of newest first */ byName?: boolean }) {
  if (total === 0) return null;
  const pages = Math.max(1, Math.ceil(total / size));
  const first = (page - 1) * size;
  const n = (v: number) => v.toLocaleString('en-IN');
  return (
    <div className="flex flex-wrap items-center justify-between gap-2 border-t border-surface-border px-4 py-3 text-xs text-ink-muted">
      <span>{n(first + 1)} to {n(first + shown)} of {n(total)} {noun}, {byName ? 'by name' : 'newest first'}</span>
      {pages > 1 && (
        <span className="flex items-center gap-2">
          <button onClick={() => onPage(page - 1)} disabled={loading || page <= 1} className="btn-sm btn-ghost flex items-center gap-1 disabled:opacity-40"><ChevronLeft className="h-3.5 w-3.5" />{byName ? 'Previous' : 'Newer'}</button>
          Page {n(page)} of {n(pages)}
          <button onClick={() => onPage(page + 1)} disabled={loading || page >= pages} className="btn-sm btn-ghost flex items-center gap-1 disabled:opacity-40">{byName ? 'Next' : 'Older'}<ChevronRight className="h-3.5 w-3.5" /></button>
        </span>
      )}
    </div>
  );
}
