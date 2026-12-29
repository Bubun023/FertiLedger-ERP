'use client';

import { Fragment, useEffect, useRef, useState, useTransition } from 'react';
import { useRouter } from 'next/navigation';
import { toast } from 'sonner';
import { cn } from '@/lib/utils';
import { formatDate, formatCurrency } from '@/lib/utils';
import { ScrollText, Plus, X, AlertCircle, ChevronDown, ChevronLeft, ChevronRight, CheckCircle } from 'lucide-react';
import { createJournalVoucher, postJournalVoucher } from '@/actions/accounting';
import type { FormLookups } from '@/actions/lookups';
import LookupSelect, { accountOptions, partyOptions } from '@/components/forms/LookupSelect';
import EntryActions from '@/components/entries/EntryActions';
import { useEntryEdit, correctedToast, EditBanner, EntryNote, type EntryEdit } from '@/components/entries/useEntryEdit';
import type { EntryRight } from '@/lib/entries';
import { voucherQuery, VOUCHER_PAGE_SIZE, VOUCHER_STATUSES, type VoucherFilters, type VoucherStatus } from '@/lib/voucher-list';
import { istToday } from '@/lib/daily-work';
import { useDraftsOnly } from '@/components/layout/StaffRole';

type JVLine = {
  id: string;
  line_no: number;
  debit_amount: number;
  credit_amount: number;
  narration: string | null;
  account: { id: string; account_code: string; account_name: string; account_type: string } | null;
};

type JV = {
  id: string;
  voucher_no: string;
  voucher_date: string;
  voucher_type: string;
  narration: string;
  status: 'DRAFT' | 'POSTED' | 'CANCELLED';
  total_debit: number;
  total_credit: number;
  posted_at: string | null;
  created_at: string;
  /** set on vouchers booked by a document: those are changed through the document */
  reference_type: string | null;
  lines: JVLine[];
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
};

type FormLine = { /** the stored line this row corrects */ row_id?: string; account_id: string; party_id: string; debit_amount: number; credit_amount: number; narration: string };

const VOUCHER_TYPES = ['JOURNAL', 'PAYMENT', 'RECEIPT', 'CONTRA', 'PURCHASE', 'SALES', 'CREDIT_NOTE', 'DEBIT_NOTE'];
const STATUS_FILTERS = ['ALL', ...VOUCHER_STATUSES] as const;

export default function JournalVouchersClient({ list, lookups, right }: { list: { rows: JV[]; counts: Record<VoucherStatus, number>; total: number; filters: VoucherFilters }; lookups: FormLookups; right: EntryRight }) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const edit = useEntryEdit('journal_vouchers');
  const { rows: vouchers, filters } = list;
  const [search, setSearch] = useState(filters.q);
  const [loading, startLoading] = useTransition();
  const [showSlide, setShowSlide] = useState(false);
  const [expandedId, setExpandedId] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  // the filters are in the address, so refresh, Back and a shared link keep them; the database does the searching
  const want = useRef(filters);      // what was asked for last, also while it is still loading
  const go = (change: Partial<VoucherFilters>) => {
    want.current = { ...want.current, q: search.trim(), page: 1, ...change };
    startLoading(() => router.replace(`/accounting/vouchers${voucherQuery(want.current)}`, { scroll: change.page !== undefined }));
    setExpandedId(null);
  };
  useEffect(() => {
    if (search.trim() === want.current.q) return;
    const t = setTimeout(() => { if (search.trim() !== want.current.q) go({}); }, 400);      // when the typing stops
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [search]);
  // the address changed from outside (menu, a link): follow it
  const { status, q, from, to, page } = filters;
  useEffect(() => {
    if (loading) return;
    if (q !== want.current.q) setSearch(q);
    want.current = { status, q, from, to, page };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [status, q, from, to, page]);
  const pages = Math.max(1, Math.ceil(list.total / VOUCHER_PAGE_SIZE));
  const first = (filters.page - 1) * VOUCHER_PAGE_SIZE;
  const filtering = filters.status !== 'ALL' || !!filters.q || !!filters.from || !!filters.to;

  function handlePost(id: string, voucherNo: string) {
    if (!confirm(`Post voucher ${voucherNo}? Afterwards only a user with the right can correct or cancel it.`)) return;
    startTransition(async () => {
      const res = await postJournalVoucher(id);
      if (res.success) {
        toast.success(`Voucher ${voucherNo} posted.`);
        router.refresh();
      } else {
        toast.error(res.error ?? 'Failed to post');
      }
    });
  }

  return (
    <div className="space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Journal Vouchers</h1>
          <p className="page-subtitle">Double-entry bookkeeping — every debit must have an equal credit.</p>
        </div>
        <button onClick={() => setShowSlide(true)} className="btn-primary flex items-center gap-2">
          <Plus className="w-4 h-4" />New Voucher
        </button>
      </div>

      <div className="card p-4 flex flex-col sm:flex-row gap-3 items-start sm:items-center justify-between">
        <div className="flex gap-2 flex-wrap">
          {STATUS_FILTERS.map((s) => (
            <button key={s} onClick={() => go({ status: s })} aria-pressed={filters.status === s} className={cn('px-3 py-1.5 rounded-full text-xs font-medium border transition-colors', filters.status === s ? 'bg-leaf-600 text-white border-leaf-600' : 'bg-surface-subtle text-ink-muted border-surface-border hover:border-leaf-600')}>
              {s.charAt(0) + s.slice(1).toLowerCase()}
              {s !== 'ALL' && <span className="ml-1.5 bg-navy-800 text-navy-300 px-1 rounded-full">{list.counts[s].toLocaleString('en-IN')}</span>}
            </button>
          ))}
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <input type="date" value={filters.from} max={filters.to || undefined} onChange={(e) => go({ from: e.target.value })} className="form-input w-36 text-sm" aria-label="From date" title="From date" />
          <span className="text-xs text-ink-muted">to</span>
          <input type="date" value={filters.to} min={filters.from || undefined} onChange={(e) => go({ to: e.target.value })} className="form-input w-36 text-sm" aria-label="To date" title="To date" />
          <input type="search" placeholder="Search voucher no, narration…" value={search} onChange={(e) => setSearch(e.target.value)} className="form-input w-full sm:w-64 text-sm" aria-label="Search vouchers" />
        </div>
      </div>

      <div className={cn('card overflow-hidden transition-opacity', loading && 'opacity-50')} aria-busy={loading}>
        {vouchers.length === 0 ? (
          <div className="flex flex-col items-center justify-center py-20 text-center">
            <ScrollText className="w-12 h-12 text-ink-faint mb-4" />
            <p className="text-ink-muted font-medium">{filtering ? 'No vouchers match your search' : 'No journal vouchers yet'}</p>
            {filtering
              ? <button onClick={() => { setSearch(''); go({ status: 'ALL', q: '', from: '', to: '' }); }} className="btn-secondary mt-4">Show all vouchers</button>
              : <button onClick={() => setShowSlide(true)} className="btn-primary mt-4 flex items-center gap-2"><Plus className="w-4 h-4" />New Voucher</button>}
          </div>
        ) : (
          <table className="data-table">
            <thead>
              <tr>
                <th>Voucher No</th><th>Date</th><th>Type</th><th>Narration</th>
                <th className="text-right">Total Debit</th><th className="text-right">Total Credit</th>
                <th>Status</th><th>Actions</th>
              </tr>
            </thead>
            <tbody>
              {vouchers.map((v) => (
                <Fragment key={v.id}>
                  <tr className="cursor-pointer hover:bg-surface-subtle" onClick={() => setExpandedId(expandedId === v.id ? null : v.id)}>
                    <td><span className="font-mono text-sm text-leaf-700">{v.voucher_no}</span></td>
                    <td className="text-sm">{formatDate(v.voucher_date)}</td>
                    <td><span className="badge badge-info text-2xs">{v.voucher_type}</span></td>
                    <td className="text-sm text-ink-muted max-w-[200px] truncate">{v.narration || '—'}</td>
                    <td className="text-right font-mono text-sm">{formatCurrency(v.total_debit)}</td>
                    <td className="text-right font-mono text-sm">{formatCurrency(v.total_credit)}</td>
                    <td>
                      <span className={cn('badge', v.status === 'POSTED' ? 'badge-success' : v.status === 'DRAFT' ? 'badge-warning' : 'badge-danger')}>
                        {v.status.charAt(0) + v.status.slice(1).toLowerCase()}
                      </span>
                      <EntryNote row={v} />
                    </td>
                    <td onClick={(e) => e.stopPropagation()}>
                      <div className="flex gap-2">
                        {v.status === 'DRAFT' && !draftsOnly && (
                          <button onClick={() => handlePost(v.id, v.voucher_no)} disabled={isPending} className="btn-sm bg-leaf-600 hover:bg-leaf-700 text-white font-semibold flex items-center gap-1">
                            <CheckCircle className="w-3.5 h-3.5" />Post
                          </button>
                        )}
                        <button onClick={() => setExpandedId(expandedId === v.id ? null : v.id)} className="btn-sm btn-ghost flex items-center gap-1">
                          <ChevronDown className={cn('w-3.5 h-3.5 transition-transform', expandedId === v.id && 'rotate-180')} />Lines
                        </button>
                        {!v.reference_type && <EntryActions type="journal_vouchers" id={v.id} number={v.voucher_no} status={v.status} right={right} busy={edit.opening} onEdit={() => edit.open(v.id, () => setShowSlide(true))} />}
                      </div>
                    </td>
                  </tr>
                  {expandedId === v.id && (
                    <tr className="bg-surface-subtle">
                      <td colSpan={8} className="px-4 py-3">
                        <table className="w-full text-sm">
                          <thead>
                            <tr className="text-left text-ink-faint text-xs uppercase">
                              <th className="pb-1 pr-4">#</th><th className="pb-1 pr-4">Account</th><th className="pb-1 pr-4">Narration</th>
                              <th className="pb-1 pr-4 text-right">Debit</th><th className="pb-1 text-right">Credit</th>
                            </tr>
                          </thead>
                          <tbody>
                            {[...v.lines].sort((a, b) => a.line_no - b.line_no).map((l) => (
                              <tr key={l.id} className="border-t border-surface-border">
                                <td className="py-1 pr-4 text-ink-faint">{l.line_no}</td>
                                <td className="py-1 pr-4 font-medium">
                                  <span className="font-mono text-xs text-ink-faint mr-2">{l.account?.account_code}</span>
                                  {l.account?.account_name}
                                </td>
                                <td className="py-1 pr-4 text-ink-muted text-xs">{l.narration || '—'}</td>
                                <td className="py-1 pr-4 text-right font-mono">{l.debit_amount > 0 ? formatCurrency(l.debit_amount) : '—'}</td>
                                <td className="py-1 text-right font-mono">{l.credit_amount > 0 ? formatCurrency(l.credit_amount) : '—'}</td>
                              </tr>
                            ))}
                            <tr className="border-t-2 border-navy-200 font-semibold text-sm">
                              <td colSpan={3} className="py-1 text-right pr-4 text-ink-muted">TOTAL</td>
                              <td className="py-1 pr-4 text-right font-mono">{formatCurrency(v.total_debit)}</td>
                              <td className="py-1 text-right font-mono">{formatCurrency(v.total_credit)}</td>
                            </tr>
                          </tbody>
                        </table>
                      </td>
                    </tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </table>
        )}
        {list.total > 0 && (
          <div className="flex flex-wrap items-center justify-between gap-2 border-t border-surface-border px-4 py-3 text-xs text-ink-muted">
            <span>{(first + 1).toLocaleString('en-IN')} to {(first + vouchers.length).toLocaleString('en-IN')} of {list.total.toLocaleString('en-IN')} vouchers, newest first</span>
            {pages > 1 && (
              <span className="flex items-center gap-2">
                <button onClick={() => go({ page: filters.page - 1 })} disabled={loading || filters.page <= 1} className="btn-sm btn-ghost flex items-center gap-1 disabled:opacity-40"><ChevronLeft className="h-3.5 w-3.5" />Newer</button>
                Page {filters.page} of {pages.toLocaleString('en-IN')}
                <button onClick={() => go({ page: filters.page + 1 })} disabled={loading || filters.page >= pages} className="btn-sm btn-ghost flex items-center gap-1 disabled:opacity-40">Older<ChevronRight className="h-3.5 w-3.5" /></button>
              </span>
            )}
          </div>
        )}
      </div>

      {showSlide && (
        <NewJVSlideOver
          lookups={lookups}
          edit={edit}
          onClose={() => { setShowSlide(false); edit.close(); }}
          onCorrected={(number) => { setShowSlide(false); edit.close(); router.refresh(); correctedToast(number); }}
          onCreated={(jv) => { setShowSlide(false); router.refresh(); toast.success(`Voucher ${jv.voucher_no} created.`); }}
        />
      )}
    </div>
  );
}

function NewJVSlideOver({ lookups, edit, onClose, onCreated, onCorrected }: { lookups: FormLookups; edit: EntryEdit; onClose: () => void; onCorrected: (number: string) => void; onCreated: (jv: { voucher_no: string; [k: string]: unknown }) => void }) {
  const accountOpts = accountOptions(lookups.accounts);
  const partyOpts = partyOptions(lookups.parties);
  // customer / supplier control accounts must name the party (the database refuses to post them otherwise)
  const needsParty = (accountId: string) => {
    const a = lookups.accounts.find((x) => x.id === accountId);
    return !!a && (a.controlType === 'DEBTOR' || a.controlType === 'CREDITOR' || a.code === '1010' || a.code === '2001');
  };
  const [isPending, startTransition] = useTransition();
  const [error, setError] = useState('');
  const [lines, setLines] = useState<FormLine[]>(edit.entry ? edit.entry.lines.map((l) => ({
    row_id: l.id, account_id: l.account_id, party_id: l.party_id ?? '', debit_amount: Number(l.debit_amount), credit_amount: Number(l.credit_amount), narration: l.narration ?? '',
  })) : [
    { account_id: '', party_id: '', debit_amount: 0, credit_amount: 0, narration: '' },
    { account_id: '', party_id: '', debit_amount: 0, credit_amount: 0, narration: '' },
  ]);

  const h = edit.entry?.header;

  const totalDr = lines.reduce((s, l) => s + l.debit_amount, 0);
  const totalCr = lines.reduce((s, l) => s + l.credit_amount, 0);
  const isBalanced = Math.abs(totalDr - totalCr) < 0.001 && totalDr > 0;

  function updateLine(i: number, field: keyof FormLine, value: string | number) {
    setLines((l) => l.map((row, idx) => {
      if (idx !== i) return row;
      const next = { ...row, [field]: value };
      if (field === 'account_id' && !needsParty(String(value))) next.party_id = '';
      return next;
    }));
  }

  function handleSubmit(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault(); setError('');
    const missing = lines.findIndex((l) => needsParty(l.account_id) && !l.party_id);
    if (missing >= 0) { setError(`Line ${missing + 1}: choose the customer / supplier for this account.`); return; }
    const correction = edit.details();
    if (correction === null) return;
    const fd = new FormData(e.currentTarget);
    const input = {
      voucher_no:   edit.entry?.number ?? String(fd.get('voucher_no') ?? ''),
      voucher_date: String(fd.get('voucher_date') ?? ''),
      voucher_type: String(fd.get('voucher_type') ?? '') as typeof VOUCHER_TYPES[number],
      narration:    String(fd.get('narration') ?? ''),
      lines: lines.map((l) => ({
        id:            l.row_id,
        account_id:    l.account_id,
        party_id:      needsParty(l.account_id) ? l.party_id || null : null,
        debit_amount:  Number(l.debit_amount),
        credit_amount: Number(l.credit_amount),
        narration:     l.narration || null,
      })),
    };
    startTransition(async () => {
      const res = await createJournalVoucher(input as Parameters<typeof createJournalVoucher>[0], correction);
      if (res.success && res.corrected) { onCorrected(res.corrected.number); return; }
      if (res.success && res.data) onCreated(res.data as { voucher_no: string });
      else setError(res.error ?? 'Failed to create voucher');
    });
  }

  return (
    <>
      <div className="fixed inset-0 bg-black/50 z-40 animate-fade-in" onClick={onClose} aria-hidden />
      <div className="fixed inset-y-0 right-0 z-50 w-[700px] max-w-full bg-white shadow-2xl flex flex-col animate-slide-in-right overflow-hidden">
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border bg-surface-subtle shrink-0">
          <div>
            <h2 className="text-base font-semibold text-navy-950">{edit.entry ? 'Edit Journal Voucher' : 'New Journal Voucher'}</h2>
            <p className="text-xs text-ink-muted mt-0.5">Debit total must equal Credit total before posting.</p>
          </div>
          <button onClick={onClose} className="p-1.5 hover:bg-surface-border rounded-lg"><X className="w-5 h-5 text-ink-muted" /></button>
        </div>
        <form onSubmit={handleSubmit} className="flex-1 overflow-y-auto">
          <div className="px-6 py-5 space-y-5">
            <EditBanner edit={edit} />
            {error && <div className="flex items-center gap-2 p-3 bg-red-50 border border-red-200 rounded-lg text-sm text-red-700"><AlertCircle className="w-4 h-4 shrink-0" />{error}</div>}
            <div className="grid grid-cols-3 gap-4">
              <div>
                <label className="form-label">Voucher No *</label>
                <input name="voucher_no" className="form-input" placeholder="JV-2025-001" required defaultValue={edit.entry?.number} readOnly={!!h} />
              </div>
              <div>
                <label className="form-label">Date *</label>
                <input name="voucher_date" type="date" className="form-input" defaultValue={h?.voucher_date ?? istToday()} required />
              </div>
              <div>
                <label className="form-label">Type *</label>
                <select name="voucher_type" className="form-input" required defaultValue={h?.voucher_type}>
                  {VOUCHER_TYPES.map((t) => <option key={t} value={t}>{t.charAt(0) + t.slice(1).toLowerCase().replace('_', ' ')}</option>)}
                </select>
              </div>
              <div className="col-span-3">
                <label className="form-label">Narration</label>
                <input name="narration" className="form-input" placeholder="Purpose of this journal entry" defaultValue={h?.narration ?? ''} />
              </div>
            </div>

            {/* Lines */}
            <div>
              <div className="flex items-center justify-between mb-2">
                <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-faint">Ledger Lines *</h3>
                <button type="button" onClick={() => setLines((l) => [...l, { account_id: '', party_id: '', debit_amount: 0, credit_amount: 0, narration: '' }])} className="btn-ghost text-xs flex items-center gap-1">
                  <Plus className="w-3.5 h-3.5" />Add Line
                </button>
              </div>
              <div className="border border-surface-border rounded-lg overflow-hidden">
                <table className="w-full text-sm">
                  <thead className="bg-surface-subtle">
                    <tr>
                      <th className="text-left px-3 py-2 text-xs text-ink-faint font-medium w-8">#</th>
                      <th className="text-left px-3 py-2 text-xs text-ink-faint font-medium">Account</th>
                      <th className="text-left px-3 py-2 text-xs text-ink-faint font-medium w-32">Debit (₹)</th>
                      <th className="text-left px-3 py-2 text-xs text-ink-faint font-medium w-32">Credit (₹)</th>
                      <th className="text-left px-3 py-2 text-xs text-ink-faint font-medium">Narration</th>
                      <th className="w-8"></th>
                    </tr>
                  </thead>
                  <tbody>
                    {lines.map((line, i) => (
                      <tr key={i} className="border-t border-surface-border">
                        <td className="px-3 py-2 text-ink-faint">{i + 1}</td>
                        <td className="px-3 py-2">
                          <LookupSelect required value={line.account_id} onChange={(v) => updateLine(i, 'account_id', v)} options={accountOpts}
                            placeholder="Choose account…" className="form-input text-xs w-full" searchFrom={40} />
                          {needsParty(line.account_id) && (
                            <div className="mt-1">
                              <LookupSelect required value={line.party_id} onChange={(v) => updateLine(i, 'party_id', v)} options={partyOpts}
                                placeholder="Choose customer / supplier…" className="form-input text-xs w-full" />
                            </div>
                          )}
                        </td>
                        <td className="px-3 py-2">
                          <input type="number" min={0} step={0.01} value={line.debit_amount || ''} onChange={(e) => updateLine(i, 'debit_amount', Number(e.target.value))} className="form-input text-right w-full" placeholder="0.00" />
                        </td>
                        <td className="px-3 py-2">
                          <input type="number" min={0} step={0.01} value={line.credit_amount || ''} onChange={(e) => updateLine(i, 'credit_amount', Number(e.target.value))} className="form-input text-right w-full" placeholder="0.00" />
                        </td>
                        <td className="px-3 py-2">
                          <input value={line.narration} onChange={(e) => updateLine(i, 'narration', e.target.value)} className="form-input text-sm w-full" placeholder="Optional" />
                        </td>
                        <td className="px-2">
                          {lines.length > 2 && (
                            <button type="button" onClick={() => setLines((l) => l.filter((_, idx) => idx !== i))} className="text-red-400 hover:text-red-600 p-0.5"><X className="w-3.5 h-3.5" /></button>
                          )}
                        </td>
                      </tr>
                    ))}
                    <tr className="border-t-2 border-navy-200 bg-surface-subtle font-semibold">
                      <td colSpan={2} className="px-3 py-2 text-xs text-ink-muted text-right">TOTAL</td>
                      <td className="px-3 py-2 text-right font-mono text-sm">{formatCurrency(totalDr)}</td>
                      <td className="px-3 py-2 text-right font-mono text-sm">{formatCurrency(totalCr)}</td>
                      <td colSpan={2} className="px-3 py-2">
                        {isBalanced ? (
                          <span className="text-leaf-600 text-xs font-medium flex items-center gap-1"><CheckCircle className="w-3.5 h-3.5" />Balanced</span>
                        ) : (
                          <span className="text-red-500 text-xs font-medium">
                            Diff: {formatCurrency(Math.abs(totalDr - totalCr))}
                          </span>
                        )}
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </div>
          </div>
          <div className="px-6 py-4 border-t border-surface-border bg-surface-subtle flex justify-end gap-3 shrink-0">
            <button type="button" onClick={onClose} className="btn-ghost">Cancel</button>
            <button type="submit" disabled={isPending || !isBalanced} className="btn-primary flex items-center gap-2 disabled:opacity-50">
              <ScrollText className={cn('w-4 h-4', isPending && 'animate-spin')} />
              {isPending ? 'Saving…' : h ? 'Save correction' : 'Save Voucher'}
            </button>
          </div>
        </form>
      </div>
    </>
  );
}
