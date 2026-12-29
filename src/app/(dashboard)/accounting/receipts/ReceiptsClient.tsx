'use client';

import { useEffect, useState, useTransition } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { toast } from 'sonner';
import { cn } from '@/lib/utils';
import { formatDate, formatCurrency } from '@/lib/utils';
import { CreditCard, Plus, X, AlertCircle, ArrowDownCircle, ArrowUpCircle } from 'lucide-react';
import { createPaymentReceipt, identifyReceipt, linkReceiptOrder, loadPartyOrders, postPaymentReceipt } from '@/actions/accounting';
import AllocateDialog from './AllocateDialog';
import type { FormLookups } from '@/actions/lookups';
import LookupSelect, { partyOptions, accountOptions } from '@/components/forms/LookupSelect';
import EntryActions from '@/components/entries/EntryActions';
import { useEntryEdit, correctedToast, EditBanner, EntryNote, type EntryEdit } from '@/components/entries/useEntryEdit';
import type { EntryRight } from '@/lib/entries';
import { CHEQUE_LABEL, PURPOSES, isChequeMode, purposeLabel, unusedAmount, type ChequeStatus, type ReceiptPurpose } from '@/lib/receipts';
import { useDraftsOnly } from '@/components/layout/StaffRole';

type Allocation = { id: string; invoice_type: string; invoice_id: string; allocated_amount: number };

type Receipt = {
  id: string;
  receipt_no: string;
  receipt_date: string;
  receipt_type: 'RECEIPT' | 'PAYMENT';
  payment_mode: string;
  amount: number;
  status: 'DRAFT' | 'POSTED' | 'CANCELLED';
  cheque_no: string | null;
  utr_no: string | null;
  narration: string | null;
  created_at: string;
  receipt_purpose: ReceiptPurpose;
  mr_no: string | null;
  bank_name: string | null;
  identified_note: string | null;
  party: { id: string; name: string; display_name: string | null; gstin: string | null; party_type: string } | null;
  sales_order: { id: string; order_number: string } | null;
  cheque: { status: ChequeStatus } | { status: ChequeStatus }[] | null;
  bank_account: { id: string; account_code: string; account_name: string } | null;
  allocations: Allocation[];
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
};

const PAYMENT_MODES = ['CASH', 'CHEQUE', 'NEFT', 'RTGS', 'IMPS', 'UPI', 'DD', 'OTHER'];
const STATUS_FILTERS = ['ALL', 'DRAFT', 'POSTED', 'CANCELLED'] as const;

const chequeOf = (r: Receipt): ChequeStatus | null => (Array.isArray(r.cheque) ? r.cheque[0] : r.cheque)?.status ?? null;
const noMoney = (r: Receipt) => ['BOUNCED', 'GIVEN_BACK'].includes(chequeOf(r) ?? '');
const unusedOf = (r: Receipt) => unusedAmount({ amount: Number(r.amount), status: r.status, party_id: r.party?.id ?? null, allocated: r.allocations.reduce((s, a) => s + Number(a.allocated_amount), 0), cheque_status: chequeOf(r) });
const toIdentify = (r: Receipt) => r.receipt_purpose === 'UNIDENTIFIED' && r.status === 'POSTED' && !r.party;

type Show = 'ALL' | 'UNIDENTIFIED' | 'UNUSED';

export default function ReceiptsClient({ initialData: receipts, lookups, today, canWrite, right, initialShow }: { initialData: Receipt[]; lookups: FormLookups; today: string; canWrite: boolean; right: EntryRight; initialShow: Show }) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const [show, setShow] = useState<Show>(initialShow);
  const [identifying, setIdentifying] = useState<Receipt | null>(null);
  const [linking, setLinking] = useState<Receipt | null>(null);
  const [statusFilter, setStatusFilter] = useState<typeof STATUS_FILTERS[number]>('ALL');
  const [typeFilter, setTypeFilter] = useState<'ALL' | 'RECEIPT' | 'PAYMENT'>('ALL');
  const [search, setSearch] = useState('');
  const [showSlide, setShowSlide] = useState(false);
  const edit = useEntryEdit('payment_receipts');
  const [postingId, setPostingId] = useState<string | null>(null);
  const [allocatingId, setAllocatingId] = useState<string | null>(null);

  async function handlePost(r: Receipt) {
    const what = r.receipt_purpose === 'UNIDENTIFIED' ? 'The money is kept aside until you find out who paid.'
      : r.receipt_purpose === 'ADVANCE' ? 'The money stays on the party\'s account until you set it against an invoice.'
      : 'It settles the invoices you allocated (or the oldest ones if you did not allocate).';
    const cheque = r.receipt_type === 'RECEIPT' && isChequeMode(r.payment_mode) ? ' The cheque then waits in the Cheque Diary until the bank clears it.' : '';
    if (!confirm(`Post ${r.receipt_no}? ${what}${cheque} Afterwards only a user with the right can correct or cancel it.`)) return;
    setPostingId(r.id);
    const res = await postPaymentReceipt(r.id);
    setPostingId(null);
    if (!res.success) { toast.error(res.error ?? 'Failed to post.'); return; }
    toast.success(`${r.receipt_no} posted.`);
    router.refresh();
  }

  const filtered = receipts.filter((r) => {
    const matchStatus = statusFilter === 'ALL' || r.status === statusFilter;
    const matchType = typeFilter === 'ALL' || r.receipt_type === typeFilter;
    const q = search.toLowerCase();
    const matchSearch = !q || [r.receipt_no, r.mr_no, r.party?.name, r.party?.display_name, r.utr_no, r.cheque_no, r.sales_order?.order_number, r.narration].some((x) => x?.toLowerCase().includes(q));
    const matchShow = show === 'ALL' || (show === 'UNIDENTIFIED' ? toIdentify(r) : unusedOf(r) > 0);
    return matchStatus && matchType && matchSearch && matchShow;
  });

  const totalIn  = filtered.filter((r) => r.receipt_type === 'RECEIPT' && r.status === 'POSTED' && !noMoney(r)).reduce((s, r) => s + Number(r.amount), 0);
  const uncleared = filtered.filter((r) => ['RECEIVED', 'DEPOSITED'].includes(chequeOf(r) ?? '')).reduce((s, r) => s + Number(r.amount), 0);
  const totalOut = filtered.filter((r) => r.receipt_type === 'PAYMENT' && r.status === 'POSTED').reduce((s, r) => s + Number(r.amount), 0);

  return (
    <div className="space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">Receipts and Payments</h1>
          <p className="page-subtitle">Record money received from customers and payments made to suppliers.</p>
        </div>
        <div className="flex gap-2">
          <Link href="/accounting/cheques" className="btn-secondary">Cheque Diary</Link>
          {canWrite && <button onClick={() => setShowSlide(true)} className="btn-primary flex items-center gap-2"><Plus className="w-4 h-4" />New Entry</button>}
        </div>
      </div>

      {/* Summary */}
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div className="card p-4 flex items-center gap-4">
          <div className="p-3 rounded-xl bg-leaf-50"><ArrowDownCircle className="w-6 h-6 text-leaf-600" /></div>
          <div>
            <div className="text-xs text-ink-muted">Total Received (Posted)</div>
            <div className="text-xl font-bold text-leaf-700">{formatCurrency(totalIn)}</div>
            {uncleared > 0 && <div className="text-xs text-amber-700">includes {formatCurrency(uncleared)} in cheques not cleared</div>}
          </div>
        </div>
        <div className="card p-4 flex items-center gap-4">
          <div className="p-3 rounded-xl bg-red-50"><ArrowUpCircle className="w-6 h-6 text-red-500" /></div>
          <div>
            <div className="text-xs text-ink-muted">Total Paid (Posted)</div>
            <div className="text-xl font-bold text-red-600">{formatCurrency(totalOut)}</div>
          </div>
        </div>
        <div className="card p-4 flex items-center gap-4">
          <div className="p-3 rounded-xl bg-gold-50"><CreditCard className="w-6 h-6 text-gold-600" /></div>
          <div>
            <div className="text-xs text-ink-muted">Net Cash Position</div>
            <div className={cn('text-xl font-bold', totalIn - totalOut >= 0 ? 'text-leaf-700' : 'text-red-600')}>{formatCurrency(totalIn - totalOut)}</div>
          </div>
        </div>
      </div>

      <div className="card p-4 flex flex-col sm:flex-row gap-3 items-start sm:items-center justify-between">
        <div className="flex gap-2 flex-wrap">
          {(['ALL', 'RECEIPT', 'PAYMENT'] as const).map((t) => (
            <button key={t} onClick={() => setTypeFilter(t)} className={cn('px-3 py-1.5 rounded-full text-xs font-medium border transition-colors', typeFilter === t ? 'bg-navy-950 text-white border-navy-950' : 'bg-surface-subtle text-ink-muted border-surface-border hover:border-navy-700')}>
              {t === 'ALL' ? 'All' : t === 'RECEIPT' ? '📥 Receipts' : '📤 Payments'}
            </button>
          ))}
          <span className="w-px bg-surface-border" />
          {STATUS_FILTERS.map((s) => (
            <button key={s} onClick={() => setStatusFilter(s)} className={cn('px-3 py-1.5 rounded-full text-xs font-medium border transition-colors', statusFilter === s ? 'bg-leaf-600 text-white border-leaf-600' : 'bg-surface-subtle text-ink-muted border-surface-border hover:border-leaf-600')}>
              {s.charAt(0) + s.slice(1).toLowerCase()}
            </button>
          ))}
          <span className="w-px bg-surface-border" />
          {([['UNIDENTIFIED', `Payer not known (${receipts.filter(toIdentify).length})`], ['UNUSED', `Not set against invoices (${receipts.filter((r) => unusedOf(r) > 0).length})`]] as [Show, string][]).map(([v, label]) => (
            <button key={v} aria-pressed={show === v} onClick={() => setShow(show === v ? 'ALL' : v)} className={cn('px-3 py-1.5 rounded-full text-xs font-medium border transition-colors', show === v ? 'bg-amber-600 text-white border-amber-600' : 'bg-surface-subtle text-ink-muted border-surface-border hover:border-amber-600')}>
              {label}
            </button>
          ))}
        </div>
        <input type="search" placeholder="Receipt, MR, party, UTR, cheque…" value={search} onChange={(e) => setSearch(e.target.value)} className="form-input w-full sm:w-64 text-sm" />
      </div>

      <div className="card overflow-x-auto">
        {filtered.length === 0 ? (
          <div className="flex flex-col items-center justify-center py-20 text-center">
            <CreditCard className="w-12 h-12 text-ink-faint mb-4" />
            <p className="text-ink-muted font-medium">No receipts / payments found</p>
            {canWrite && <button onClick={() => setShowSlide(true)} className="btn-primary mt-4 flex items-center gap-2"><Plus className="w-4 h-4" />New Entry</button>}
          </div>
        ) : (
          <table className="data-table">
            <thead>
              <tr>
                <th>Receipt No</th><th>Date</th><th>Type</th><th>Party</th><th>Mode</th>
                <th>Ref No</th><th className="text-right">Amount</th><th>Status</th><th></th>
              </tr>
            </thead>
            <tbody>
              {filtered.map((r) => (
                <tr key={r.id}>
                  <td><span className="font-mono text-sm text-leaf-700">{r.receipt_no}</span>{r.mr_no && <div className="text-xs text-ink-muted">Paper MR: {r.mr_no}</div>}</td>
                  <td className="text-sm">{formatDate(r.receipt_date)}</td>
                  <td>
                    <span className={cn('badge text-2xs', r.receipt_type === 'RECEIPT' ? 'badge-success' : 'badge-danger')}>
                      {r.receipt_type === 'RECEIPT' ? '📥 Receipt' : '📤 Payment'}
                    </span>
                    {r.receipt_purpose !== 'INVOICE' && <div className="mt-0.5 text-xs text-ink-muted">{r.receipt_purpose === 'UNIDENTIFIED' && r.party ? 'Payer found later' : purposeLabel(r.receipt_purpose)}</div>}
                  </td>
                  <td>
                    <div className="text-sm font-medium">{r.party ? r.party.display_name ?? r.party.name : <span className="text-amber-700">Payer not known yet</span>}</div>
                    {r.party?.gstin && <div className="font-mono text-xs text-ink-faint">{r.party.gstin}</div>}
                    {r.sales_order && <div className="text-xs text-ink-muted">Order {r.sales_order.order_number}</div>}
                  </td>
                  <td><span className="badge badge-info text-2xs">{r.payment_mode}</span></td>
                  <td className="font-mono text-xs text-ink-muted">{r.cheque_no || r.utr_no || '—'}</td>
                  <td className={cn('text-right font-mono font-semibold', r.receipt_type === 'RECEIPT' ? 'text-leaf-700' : 'text-red-600')}>
                    {r.receipt_type === 'PAYMENT' ? '−' : '+'}{formatCurrency(r.amount)}
                    {unusedOf(r) > 0 && <div className="text-xs font-normal text-amber-700">{formatCurrency(unusedOf(r))} not set against invoices</div>}
                  </td>
                  <td><span className={cn('badge', r.status === 'POSTED' ? 'badge-success' : r.status === 'DRAFT' ? 'badge-warning' : 'badge-danger')}>{r.status.charAt(0) + r.status.slice(1).toLowerCase()}</span>
                    {chequeOf(r) && <div className={cn('mt-0.5 text-xs', noMoney(r) ? 'font-medium text-red-700' : 'text-ink-muted')}>Cheque: {CHEQUE_LABEL[chequeOf(r)!].toLowerCase()}</div>}
                    <EntryNote row={r} /></td>
                  <td className="text-right whitespace-nowrap">{canWrite && (!draftsOnly || r.status === 'DRAFT') && <>
                    {toIdentify(r) && <button onClick={() => setIdentifying(r)} className="btn-primary text-xs px-3 py-1">Identify</button>}
                    {r.receipt_type === 'RECEIPT' && r.receipt_purpose === 'ADVANCE' && r.status !== 'CANCELLED' && !noMoney(r) && (
                      <button onClick={() => setLinking(r)} className="mr-2 rounded border border-slate-300 px-3 py-1 text-xs hover:bg-slate-50">{r.sales_order ? 'Change order' : 'Link order'}</button>
                    )}
                    {((r.status === 'DRAFT' && r.receipt_purpose === 'INVOICE') || unusedOf(r) > 0) && (
                      <button onClick={() => setAllocatingId(r.id)} className="mr-2 rounded border border-slate-300 px-3 py-1 text-xs hover:bg-slate-50">Allocate</button>
                    )}
                    {r.status === 'DRAFT' && !draftsOnly && (
                      <button onClick={() => handlePost(r)} disabled={postingId === r.id} className="btn-primary text-xs px-3 py-1 disabled:opacity-50">
                        {postingId === r.id ? 'Posting…' : 'Post'}
                      </button>
                    )}
                  </>}
                    <EntryActions type="payment_receipts" id={r.id} number={r.receipt_no} status={r.status} right={right} busy={edit.opening} onEdit={() => edit.open(r.id, () => setShowSlide(true))} />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {allocatingId && (
        <AllocateDialog receiptId={allocatingId} onClose={() => setAllocatingId(null)} onSaved={() => { setAllocatingId(null); router.refresh(); }} />
      )}
      {identifying && <IdentifyDialog receipt={identifying} lookups={lookups} today={today} onClose={() => setIdentifying(null)} onDone={() => { setIdentifying(null); router.refresh(); }} />}
      {linking && <LinkOrderDialog receipt={linking} onClose={() => setLinking(null)} onDone={() => { setLinking(null); router.refresh(); }} />}

      {showSlide && (
        <NewReceiptSlideOver
          lookups={lookups} today={today}
          edit={edit}
          onClose={() => { setShowSlide(false); edit.close(); }}
          onCorrected={(number, freed) => { setShowSlide(false); edit.close(); router.refresh(); correctedToast(number, freed); }}
          onCreated={(r) => { setShowSlide(false); router.refresh(); toast.success(`${r.receipt_type === 'RECEIPT' ? 'Receipt' : 'Payment'} ${r.receipt_no} saved as a draft. Post it to book it.`); }}
        />
      )}
    </div>
  );
}

function NewReceiptSlideOver({ lookups, today, edit, onClose, onCreated, onCorrected }: { lookups: FormLookups; today: string; edit: EntryEdit; onClose: () => void; onCorrected: (number: string, freed: number) => void; onCreated: (r: { receipt_no: string; receipt_type: string; [k: string]: unknown }) => void }) {
  const h = edit.entry?.header;         // the entry being corrected: its number, type and purpose stay
  const bankAccounts = lookups.accounts.filter((a) => a.id === h?.bank_account_id || (a.type === 'ASSET' && (a.controlType === 'BANK' || a.controlType === 'CASH')));
  const [isPending, startTransition] = useTransition();
  const [error, setError] = useState('');
  const [mode, setMode] = useState<string>(h?.payment_mode ?? 'CASH');
  const [type, setType] = useState<'RECEIPT' | 'PAYMENT'>(h?.receipt_type ?? 'RECEIPT');
  const [purpose, setPurpose] = useState<ReceiptPurpose>(h?.receipt_purpose ?? 'INVOICE');
  const [party, setParty] = useState<string>(h?.party_id ?? '');
  const unknown = purpose === 'UNIDENTIFIED';
  const chequeIn = type === 'RECEIPT' && isChequeMode(mode);
  const purposes = PURPOSES.filter((p) => type === 'RECEIPT' || p.value !== 'UNIDENTIFIED');

  function handleSubmit(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault(); setError('');
    const correction = edit.details();
    if (correction === null) return;
    const fd = new FormData(e.currentTarget);
    const input = {
      receipt_purpose: purpose,
      mr_no:           String(fd.get('mr_no') ?? '') || null,
      bank_branch:     String(fd.get('bank_branch') ?? '') || null,
      receipt_date:    String(fd.get('receipt_date') ?? ''),
      receipt_type:    type,
      party_id:        unknown ? h?.party_id ?? null : party,
      bank_account_id: chequeIn ? h?.bank_account_id ?? null : String(fd.get('bank_account_id') ?? '') || null,
      payment_mode:    String(fd.get('payment_mode') ?? '') as typeof PAYMENT_MODES[number],
      amount:          Number(fd.get('amount') ?? 0),
      cheque_no:       String(fd.get('cheque_no') ?? '') || null,
      cheque_date:     String(fd.get('cheque_date') ?? '') || null,
      bank_name:       String(fd.get('bank_name') ?? '') || null,
      utr_no:          String(fd.get('utr_no') ?? '') || null,
      narration:       String(fd.get('narration') ?? '') || null,
    };
    startTransition(async () => {
      const res = await createPaymentReceipt(input as Parameters<typeof createPaymentReceipt>[0], correction);
      if (res.success && res.corrected) { onCorrected(res.corrected.number, res.corrected.freed); return; }
      if (res.success && res.data) onCreated(res.data as { receipt_no: string; receipt_type: string });
      else setError(res.error ?? 'Failed to create');
    });
  }

  return (
    <>
      <div className="fixed inset-0 bg-black/50 z-40 animate-fade-in" onClick={onClose} aria-hidden />
      <div className="fixed inset-y-0 right-0 z-50 w-[560px] max-w-full bg-white shadow-2xl flex flex-col animate-slide-in-right overflow-hidden">
        <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border bg-surface-subtle shrink-0">
          <h2 className="text-base font-semibold text-navy-950">{edit.entry ? 'Edit Receipt / Payment' : 'New Receipt / Payment'}</h2>
          <button onClick={onClose} className="p-1.5 hover:bg-surface-border rounded-lg"><X className="w-5 h-5 text-ink-muted" /></button>
        </div>
        <form onSubmit={handleSubmit} className="flex-1 overflow-y-auto">
          <div className="px-6 py-5 space-y-4">
            <EditBanner edit={edit} />
            {error && <div className="flex items-center gap-2 p-3 bg-red-50 border border-red-200 rounded-lg text-sm text-red-700"><AlertCircle className="w-4 h-4 shrink-0" />{error}</div>}
            <div className="grid grid-cols-2 gap-4">
              <div>
                <label className="form-label" htmlFor="rc-mr">{type === 'RECEIPT' ? 'Paper MR No.' : 'Paper voucher No.'}</label>
                <input id="rc-mr" name="mr_no" className="form-input w-full" maxLength={30} placeholder="From the receipt book" defaultValue={h?.mr_no ?? ''} />
                <p className="mt-1 text-xs text-ink-muted">{h ? <>Our number stays {edit.entry!.number}.</> : <>Our number ({type === 'PAYMENT' ? 'PAY' : PURPOSES.find((p) => p.value === purpose)!.series}) is given on saving.</>}</p>
              </div>
              <div>
                <label className="form-label">Date *</label>
                <input name="receipt_date" type="date" className="form-input w-full" defaultValue={h?.receipt_date ?? today} required />
              </div>
              <div className="col-span-2">
                <label className="form-label">Transaction Type *</label>
                <select name="receipt_type" className="form-input w-full" required disabled={!!h} value={type} onChange={(e) => { const t = e.target.value as 'RECEIPT' | 'PAYMENT'; setType(t); if (t === 'PAYMENT' && unknown) setPurpose('INVOICE'); }}>
                  <option value="RECEIPT">📥 Receipt — Money IN from Customer</option>
                  <option value="PAYMENT">📤 Payment — Money OUT to Supplier</option>
                </select>
              </div>
              <div className="col-span-2">
                <label className="form-label" htmlFor="rc-purpose">What is it for? *</label>
                <select id="rc-purpose" className="form-input w-full" disabled={!!h} value={purpose} onChange={(e) => { const p = e.target.value as ReceiptPurpose; setPurpose(p); if (p === 'UNIDENTIFIED' && (isChequeMode(mode) || mode === 'CASH')) setMode('NEFT'); }}>
                  {purposes.map((p) => <option key={p.value} value={p.value}>{p.label}</option>)}
                </select>
                <p className="mt-1 text-xs text-ink-muted">{PURPOSES.find((p) => p.value === purpose)!.help}</p>
              </div>
              {!unknown && <div className="col-span-2">
                <label className="form-label">Party (Customer / Supplier) *</label>
                <LookupSelect value={party} onChange={setParty} required options={partyOptions(lookups.parties)} placeholder="Choose party…" aria-label="Party" />
              </div>}
              {!chequeIn && <div className="col-span-2">
                <label className="form-label">Bank / Cash Account</label>
                <LookupSelect name="bank_account_id" defaultValue={h?.bank_account_id ?? ''} options={accountOptions(bankAccounts)}
                  placeholder={bankAccounts.length ? 'Default bank account' : 'Default bank account (no bank/cash accounts set up)'} />
              </div>}
              <div>
                <label className="form-label">Payment Mode *</label>
                <select name="payment_mode" className="form-input w-full" value={mode} onChange={(e) => setMode(e.target.value)} required>
                  {PAYMENT_MODES.filter((m) => !unknown || !isChequeMode(m)).map((m) => <option key={m} value={m}>{m}</option>)}
                </select>
              </div>
              <div>
                <label className="form-label">Amount (₹) *</label>
                <input name="amount" type="number" defaultValue={h?.amount ?? ''} min={0.01} step={0.01} className="form-input w-full" placeholder="0.00" required />
              </div>
              {isChequeMode(mode) && (
                <>
                  <div>
                    <label className="form-label">{mode === 'DD' ? 'DD No' : 'Cheque No'}{chequeIn && ' *'}</label>
                    <input name="cheque_no" defaultValue={h?.cheque_no ?? ''} className="form-input font-mono" placeholder="6 digits" inputMode="numeric" required={chequeIn} />
                  </div>
                  <div>
                    <label className="form-label">{mode === 'DD' ? 'DD Date' : 'Cheque Date'}{chequeIn && ' *'}</label>
                    <input name="cheque_date" type="date" defaultValue={h?.cheque_date ?? ''} className="form-input w-full" required={chequeIn} />
                  </div>
                  <div>
                    <label className="form-label">Drawn on bank{chequeIn && ' *'}</label>
                    <input name="bank_name" defaultValue={h?.bank_name ?? ''} className="form-input w-full" placeholder="HDFC / SBI…" required={chequeIn} />
                  </div>
                  <div>
                    <label className="form-label">Branch or IFSC</label>
                    <input name="bank_branch" defaultValue={h?.bank_branch ?? ''} className="form-input w-full" maxLength={100} />
                  </div>
                  {chequeIn && <p className="col-span-2 text-xs text-ink-muted">After posting, the cheque waits in the Cheque Diary. You choose the bank account when you deposit it.</p>}
                </>
              )}
              {['NEFT', 'RTGS', 'IMPS', 'UPI'].includes(mode) && (
                <div className="col-span-2">
                  <label className="form-label">UTR / Reference No</label>
                  <input name="utr_no" defaultValue={h?.utr_no ?? ''} className="form-input font-mono" placeholder="UTR number" />
                </div>
              )}
              <div className="col-span-2">
                <label className="form-label">Narration</label>
                <textarea name="narration" defaultValue={h?.narration ?? ''} className="form-input w-full" rows={2} placeholder="Brief description of the transaction" />
              </div>
            </div>
          </div>
          <div className="px-6 py-4 border-t border-surface-border bg-surface-subtle flex justify-end gap-3 shrink-0">
            <button type="button" onClick={onClose} className="btn-ghost">Cancel</button>
            <button type="submit" disabled={isPending} className="btn-primary flex items-center gap-2">
              <CreditCard className={cn('w-4 h-4', isPending && 'animate-spin')} />
              {isPending ? 'Saving…' : h ? 'Save correction' : 'Save Entry'}
            </button>
          </div>
        </form>
      </div>
    </>
  );
}

function Dialog({ title, sub, onClose, children }: { title: string; sub: string; onClose: () => void; children: React.ReactNode }) {
  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-label={title}>
      <div className="max-h-[90vh] w-full max-w-lg overflow-auto rounded-lg bg-white shadow-xl">
        <div className="flex items-center justify-between border-b border-surface-border px-5 py-3">
          <div><div className="font-semibold">{title}</div><div className="text-xs text-ink-muted">{sub}</div></div>
          <button type="button" onClick={onClose} aria-label="Close"><X size={18} /></button>
        </div>
        {children}
      </div>
    </div>
  );
}

function IdentifyDialog({ receipt, lookups, today, onClose, onDone }: { receipt: Receipt; lookups: FormLookups; today: string; onClose: () => void; onDone: () => void }) {
  const [party, setParty] = useState('');
  const [date, setDate] = useState(today);
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const [busy, start] = useTransition();
  return (
    <Dialog title="Who paid this?" sub={`${receipt.receipt_no} · ${formatDate(receipt.receipt_date)} · ${formatCurrency(receipt.amount)}${receipt.utr_no ? ` · ${receipt.utr_no}` : ''}`} onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); setError(''); start(async () => {
        const r = await identifyReceipt(receipt.id, { party_id: party, date, note });
        if (!r.success) { setError(r.error ?? 'Could not save'); return; }
        toast.success(`${receipt.receipt_no} is now on the party's account.`); onDone();
      }); }}>
        <div className="space-y-4 p-5">
          {error && <div role="alert" className="rounded border border-red-200 bg-red-50 p-3 text-sm text-red-800">{error}</div>}
          <div><label className="form-label">Party *</label><LookupSelect value={party} onChange={setParty} required options={partyOptions(lookups.parties)} placeholder="Choose party…" aria-label="Party" /></div>
          <div><label className="form-label" htmlFor="id-date">Date to book it *</label><input id="id-date" type="date" className="form-input w-full" value={date} min={receipt.receipt_date} max={today} onChange={(e) => setDate(e.target.value)} required /></div>
          <div><label className="form-label" htmlFor="id-note">Proof seen *</label><textarea id="id-note" className="form-input w-full" rows={2} value={note} minLength={10} onChange={(e) => setNote(e.target.value)} required placeholder="e.g. UTR shown by the party, deposit slip, name in the bank statement" /></div>
          <p className="text-xs text-ink-muted">The amount is credited to this party. You can then set it against their invoices. This cannot be undone here.</p>
        </div>
        <div className="flex justify-end gap-2 border-t border-surface-border px-5 py-3">
          <button type="button" className="btn-ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="btn-primary" disabled={busy || !party}>{busy ? 'Saving…' : 'Book to this party'}</button>
        </div>
      </form>
    </Dialog>
  );
}

function LinkOrderDialog({ receipt, onClose, onDone }: { receipt: Receipt; onClose: () => void; onDone: () => void }) {
  const [orders, setOrders] = useState<{ id: string; order_number: string; order_date: string }[] | null>(null);
  const [order, setOrder] = useState(receipt.sales_order?.id ?? '');
  const [error, setError] = useState('');
  const [busy, start] = useTransition();
  const partyId = receipt.party?.id;
  useEffect(() => {
    if (!partyId) return;
    loadPartyOrders(partyId).then(setOrders).catch(() => { setOrders([]); setError('The orders could not be loaded.'); });
  }, [partyId]);
  return (
    <Dialog title="Link the advance to a sales order" sub={`${receipt.receipt_no} · ${receipt.party?.display_name ?? receipt.party?.name ?? ''} · ${formatCurrency(receipt.amount)}`} onClose={onClose}>
      <div className="space-y-3 p-5">
        {error && <div role="alert" className="rounded border border-red-200 bg-red-50 p-3 text-sm text-red-800">{error}</div>}
        {orders === null ? <p className="text-sm text-ink-muted">Loading…</p> : orders.length === 0
          ? <p className="text-sm">This party has no sales orders. <Link href="/sales/orders" className="text-leaf-700 underline">Create one</Link>, then link it here.</p>
          : <LookupSelect value={order} onChange={setOrder} options={orders.map((o) => ({ value: o.id, label: o.order_number, hint: formatDate(o.order_date) }))} placeholder="No order" aria-label="Sales order" />}
      </div>
      <div className="flex justify-end gap-2 border-t border-surface-border px-5 py-3">
        <button type="button" className="btn-ghost" onClick={onClose}>Cancel</button>
        <button type="button" className="btn-primary" disabled={busy || !orders?.length} onClick={() => start(async () => {
          const r = await linkReceiptOrder(receipt.id, order || null);
          if (!r.success) { setError(r.error ?? 'Could not save'); return; }
          toast.success(order ? 'Order linked.' : 'Order link removed.'); onDone();
        })}>{busy ? 'Saving…' : 'Save'}</button>
      </div>
    </Dialog>
  );
}
