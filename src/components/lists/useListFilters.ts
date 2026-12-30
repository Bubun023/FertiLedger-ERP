'use client';

import { useEffect, useRef, useState, useTransition } from 'react';
import { useRouter } from 'next/navigation';

/**
 * Filters of a list that the database searches and pages. They are in the address, so refresh, Back and a shared link
 * keep them. `go` applies a change and returns to page 1 unless a page is given; the search box follows when the typing stops.
 */
export function useListFilters<F extends { q: string; page: number }>(filters: F, address: (f: F) => string) {
  const router = useRouter();
  const [search, setSearch] = useState(filters.q);
  const [loading, startLoading] = useTransition();
  const want = useRef(filters);      // what was asked for last, also while it is still loading
  const go = (change: Partial<F>) => {
    want.current = { ...want.current, q: search.trim(), page: 1, ...change };
    if (change.q !== undefined) setSearch(change.q);
    startLoading(() => router.replace(address(want.current), { scroll: change.page !== undefined }));
  };
  useEffect(() => {
    if (search.trim() === want.current.q) return;
    const t = setTimeout(() => { if (search.trim() !== want.current.q) go({}); }, 400);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [search]);
  // the address changed from outside (menu, a link): follow it
  const now = JSON.stringify(filters);
  useEffect(() => {
    if (loading) return;
    if (filters.q !== want.current.q) setSearch(filters.q);
    want.current = filters;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [now]);
  return { search, setSearch, loading, go };
}
