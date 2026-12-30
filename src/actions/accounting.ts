'use server';

import { z } from 'zod';
import { revalidatePath } from 'next/cache';
import { createClient } from '@/lib/supabase/server';
import { getUserContext, writeAuditLog } from '@/actions/context';
import { dbErrorMessage } from '@/lib/db-error';
import { isChequeMode } from '@/lib/receipts';
import { receiptFilters, type ReceiptList } from '@/lib/receipt-list';
import { containsAny, voucherFilters, VOUCHER_PAGE_SIZE, VOUCHER_STATUSES, type VoucherStatus } from '@/lib/voucher-list';
import { amendEntry, type EditOf } from '@/lib/entries-server';

// ============================================================================
// SCHEMAS
// ============================================================================

const accountSchema = z.object({
  account_code:         z.string().min(1, 'Account code is required').max(20),
  account_name:         z.string().min(2, 'Account name is required').max(200),
  account_type:         z.enum(['ASSET', 'LIABILITY', 'INCOME', 'EXPENSE', 'EQUITY']),
  account_group:        z.string().max(100).optional().default(''),
  parent_account_id:    z.string().uuid().optional().nullable().or(z.literal('')),
  is_control_account:   z.boolean().optional().default(false),
  control_type:         z.enum(['DEBTOR', 'CREDITOR', 'BANK', 'CASH', 'STOCK', 'TAX']).optional().nullable(),
  opening_balance:      z.coerce.number().min(0).optional().default(0),
  opening_balance_type: z.enum(['DR', 'CR']).optional().default('DR'),
});

const jvLineSchema = z.object({
  id:            z.string().uuid().optional().nullable(),   // the line it corrects (migration 084)
  account_id:    z.string().uuid('Select a valid account'),
  party_id:      z.string().uuid().optional().nullable().or(z.literal('')),
  debit_amount:  z.coerce.number().min(0),
  credit_amount: z.coerce.number().min(0),
  narration:     z.string().optional().nullable(),
  cost_center:   z.string().optional().nullable(),
}).refine(
  (d) => (d.debit_amount > 0 && d.credit_amount === 0) || (d.credit_amount > 0 && d.debit_amount === 0),
  { message: 'Each line must have either a debit OR credit amount, not both' }
);

const createJVSchema = z.object({
  voucher_no:   z.string().min(2, 'Voucher number is required'),
  voucher_date: z.string().min(1, 'Voucher date is required'),
  voucher_type: z.enum(['JOURNAL', 'PAYMENT', 'RECEIPT', 'CONTRA', 'PURCHASE', 'SALES', 'CREDIT_NOTE', 'DEBIT_NOTE']),
  narration:    z.string().optional().default(''),
  lines:        z.array(jvLineSchema).min(2, 'At least 2 lines required'),
}).refine((d) => {
  const totalDr = d.lines.reduce((s, l) => s + l.debit_amount, 0);
  const totalCr = d.lines.reduce((s, l) => s + l.credit_amount, 0);
  return Math.abs(totalDr - totalCr) < 0.001;
}, { message: 'Voucher does not balance — total debit must equal total credit' });

const receiptSchema = z.object({
  receipt_no:      z.string().max(30).optional().nullable(),   // left empty: the database gives the next number of the series
  receipt_date:    z.string().min(1, 'Receipt date is required'),
  receipt_type:    z.enum(['RECEIPT', 'PAYMENT']),
  receipt_purpose: z.enum(['INVOICE', 'ADVANCE', 'UNIDENTIFIED']).optional().default('INVOICE'),
  mr_no:           z.string().max(30).optional().nullable(),
  bank_branch:     z.string().max(100).optional().nullable(),
  sales_order_id:  z.string().uuid().optional().nullable().or(z.literal('')),
  party_id:        z.string().uuid('Select a party').optional().nullable().or(z.literal('')),
  bank_account_id: z.string().uuid().optional().nullable().or(z.literal('')),
  payment_mode:    z.enum(['CASH', 'CHEQUE', 'NEFT', 'RTGS', 'IMPS', 'UPI', 'DD', 'OTHER']),
  amount:          z.coerce.number().positive('Amount must be greater than 0'),
  cheque_no:       z.string().optional().nullable(),
  cheque_date:     z.string().optional().nullable(),
  bank_name:       z.string().optional().nullable(),
  utr_no:          z.string().optional().nullable(),
  narration:       z.string().optional().nullable(),
}).superRefine((d, c) => {
  const bad = (message: string) => c.addIssue({ code: z.ZodIssueCode.custom, message });
  if (d.receipt_purpose === 'UNIDENTIFIED') { if (d.party_id) bad('Unidentified money has no party'); }
  else if (!d.party_id) bad('Select a party');
  if (d.receipt_type === 'RECEIPT' && isChequeMode(d.payment_mode)) {
    if (!/^\d{6}$/.test((d.cheque_no ?? '').replace(/\s/g, ''))) bad('Enter the 6-digit cheque / DD number');
    else if (!d.cheque_date) bad('Enter the date written on the cheque / DD');
    else if (!d.bank_name?.trim()) bad('Enter the bank the cheque / DD is drawn on');
  }
});

export type CreateAccountInput  = z.infer<typeof accountSchema>;
export type CreateJVInput       = z.infer<typeof createJVSchema>;
export type CreateReceiptInput  = z.input<typeof receiptSchema>;

// ============================================================================
// CHART OF ACCOUNTS
// ============================================================================

export async function getChartOfAccounts() {
  const supabase = createClient();
  const ctx = await getUserContext();

  const { data, error } = await supabase
    .from('chart_of_accounts')
    .select('*, parent:chart_of_accounts!parent_account_id(id, account_name, account_code)')
    .eq('tenant_id', ctx.tenantId)
    .order('account_code', { ascending: true });

  if (error) throw new Error(error.message);
  return data ?? [];
}

export async function createAccount(input: z.input<typeof accountSchema>) {
  const parsed = accountSchema.safeParse(input);
  if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? 'Invalid input' };

  const supabase = createClient();
  const ctx = await getUserContext();
  const d = parsed.data;

  const { data, error } = await supabase
    .from('chart_of_accounts')
    .insert({
      tenant_id:            ctx.tenantId,
      organisation_id:      ctx.organisationId,
      branch_id:            ctx.branchId,
      account_code:         d.account_code.trim().toUpperCase(),
      account_name:         d.account_name.trim(),
      account_type:         d.account_type,
      account_group:        d.account_group ?? '',
      parent_account_id:    d.parent_account_id || null,
      is_control_account:   d.is_control_account ?? false,
      control_type:         d.control_type || null,
      // An opening balance typed on the account would be one-sided (no contra entry) and put the trial balance out.
      // Opening balances go through Admin > Data Import (post_opening_balances: one balanced voucher).
      opening_balance:      0,
      opening_balance_type: 'DR',
      created_by:           ctx.userId,
      updated_by:           ctx.userId,
    })
    .select()
    .single();

  if (error) return { success: false, error: error.message };

  await writeAuditLog({ ctx, action: 'INSERT', tableName: 'chart_of_accounts', recordId: data.id, newValues: data });
  revalidatePath('/accounting/accounts');
  revalidatePath('/accounting/vouchers');
  revalidatePath('/accounting/trial-balance');
  return { success: true, data };
}

// Only descriptive fields can change: the type / control type / opening balance of an account decide where its
// postings land in the reports, so they are fixed once the account exists.
const accountUpdateSchema = z.object({
  account_name:      z.string().trim().min(2).max(200).optional(),
  account_group:     z.string().max(100).optional(),
  parent_account_id: z.string().uuid().nullable().optional().or(z.literal('')),
  is_active:         z.boolean().optional(),
}).strict();

export async function updateAccount(id: string, input: z.input<typeof accountUpdateSchema>) {
  const parsed = accountUpdateSchema.safeParse(input);
  if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? 'Invalid input' };
  if (parsed.data.parent_account_id === id) return { success: false, error: 'An account cannot be its own parent.' };
  const supabase = createClient();
  const ctx = await getUserContext();

  const patch = { ...parsed.data, parent_account_id: parsed.data.parent_account_id === '' ? null : parsed.data.parent_account_id };
  const { error } = await supabase
    .from('chart_of_accounts')
    .update({ ...patch, updated_by: ctx.userId })
    .eq('id', id)
    .eq('tenant_id', ctx.tenantId)
    .eq('is_system', false);   // never update system accounts

  if (error) return { success: false, error: error.message };
  revalidatePath('/accounting/accounts');
  revalidatePath('/accounting/trial-balance');
  return { success: true };
}

export async function seedSystemAccounts() {
  // Seeds a standard Indian agri-business chart of accounts for the tenant.
  const supabase = createClient();
  const ctx = await getUserContext();

  const SYSTEM_ACCOUNTS = [
    // Assets
    { code: '1001', name: 'Cash in Hand',           type: 'ASSET',     group: 'Current Assets',  ctrl: 'CASH'     },
    { code: '1002', name: 'Bank Account',            type: 'ASSET',     group: 'Current Assets',  ctrl: 'BANK'     },
    { code: '1025', name: 'Goods Delivered - Not Invoiced', type: 'ASSET', group: 'Current Assets', ctrl: null },
    { code: '1003', name: 'Cheques in Hand',         type: 'ASSET',     group: 'Current Assets',  ctrl: null       },
    { code: '1010', name: 'Sundry Debtors',          type: 'ASSET',     group: 'Current Assets',  ctrl: 'DEBTOR'   },
    { code: '1020', name: 'Stock in Hand',           type: 'ASSET',     group: 'Current Assets',  ctrl: 'STOCK'    },
    { code: '1030', name: 'Advance to Suppliers',    type: 'ASSET',     group: 'Current Assets',  ctrl: null       },
    { code: '1040', name: 'Subsidy Receivable (Govt)', type: 'ASSET',  group: 'Current Assets',  ctrl: null       },
    { code: '1045', name: 'Scheme & Incentive Receivable', type: 'ASSET', group: 'Current Assets', ctrl: null   },
    { code: '1100', name: 'Fixed Assets',           type: 'ASSET',     group: 'Fixed Assets',    ctrl: null       },
    // Liabilities
    { code: '2001', name: 'Sundry Creditors',        type: 'LIABILITY', group: 'Current Liabilities', ctrl: 'CREDITOR' },
    { code: '2005', name: 'Goods Received - Invoice Pending', type: 'LIABILITY', group: 'Current Liabilities', ctrl: null },
    { code: '2010', name: 'GST Payable (CGST)',      type: 'LIABILITY', group: 'Tax Liabilities',  ctrl: 'TAX'     },
    { code: '2011', name: 'GST Payable (SGST)',      type: 'LIABILITY', group: 'Tax Liabilities',  ctrl: 'TAX'     },
    { code: '2012', name: 'GST Payable (IGST)',      type: 'LIABILITY', group: 'Tax Liabilities',  ctrl: 'TAX'     },
    { code: '2020', name: 'Advance from Customers',  type: 'LIABILITY', group: 'Current Liabilities', ctrl: null  },
    { code: '2025', name: 'Unidentified Receipts',   type: 'LIABILITY', group: 'Current Liabilities', ctrl: null  },
    { code: '2100', name: 'Capital Account',         type: 'EQUITY',    group: 'Equity',           ctrl: null      },
    { code: '2110', name: 'Retained Earnings',       type: 'EQUITY',    group: 'Equity',           ctrl: null      },
    // Income
    { code: '3001', name: 'Sales — Fertilisers',     type: 'INCOME',    group: 'Direct Income',    ctrl: null      },
    { code: '3002', name: 'Sales — Seeds',           type: 'INCOME',    group: 'Direct Income',    ctrl: null      },
    { code: '3003', name: 'Sales — Pesticides',      type: 'INCOME',    group: 'Direct Income',    ctrl: null      },
    { code: '3010', name: 'FMS Subsidy Income',      type: 'INCOME',    group: 'Direct Income',    ctrl: null      },
    { code: '3025', name: 'Scheme & Incentive Income', type: 'INCOME', group: 'Indirect Income', ctrl: null      },
    { code: '3020', name: 'Other Income',           type: 'INCOME',    group: 'Indirect Income',  ctrl: null      },
    // Expenses
    { code: '4001', name: 'Purchase — Fertilisers',  type: 'EXPENSE',   group: 'Direct Expenses',  ctrl: null      },
    { code: '4002', name: 'Purchase — Seeds',        type: 'EXPENSE',   group: 'Direct Expenses',  ctrl: null      },
    { code: '4003', name: 'Purchase — Pesticides',   type: 'EXPENSE',   group: 'Direct Expenses',  ctrl: null      },
    { code: '4010', name: 'Freight & Transport',     type: 'EXPENSE',   group: 'Direct Expenses',  ctrl: null      },
    { code: '4020', name: 'Salaries & Wages',        type: 'EXPENSE',   group: 'Indirect Expenses',ctrl: null      },
    { code: '4030', name: 'Rent & Rates',            type: 'EXPENSE',   group: 'Indirect Expenses',ctrl: null      },
    { code: '4050', name: 'Transit Loss / Stock Shortage', type: 'EXPENSE', group: 'Indirect Expenses', ctrl: null },
    { code: '4060', name: 'Bank Charges',            type: 'EXPENSE',   group: 'Indirect Expenses',ctrl: null      },
    { code: '4040', name: 'GST Input Credit (CGST)', type: 'ASSET',     group: 'Tax Assets',       ctrl: 'TAX'     },
    { code: '4041', name: 'GST Input Credit (SGST)', type: 'ASSET',     group: 'Tax Assets',       ctrl: 'TAX'     },
    { code: '4042', name: 'GST Input Credit (IGST)', type: 'ASSET',     group: 'Tax Assets',       ctrl: 'TAX'     },
  ];

  const rows = SYSTEM_ACCOUNTS.map((a) => ({
    tenant_id:            ctx.tenantId,
    organisation_id:      ctx.organisationId,
    account_code:         a.code,
    account_name:         a.name,
    account_type:         a.type as 'ASSET' | 'LIABILITY' | 'INCOME' | 'EXPENSE' | 'EQUITY',
    account_group:        a.group,
    is_control_account:   !!a.ctrl,
    control_type:         (a.ctrl as 'DEBTOR' | 'CREDITOR' | 'BANK' | 'CASH' | 'STOCK' | 'TAX' | null) || null,
    opening_balance:      0,
    opening_balance_type: 'DR' as const,
    is_system:            true,
    created_by:           ctx.userId,
    updated_by:           ctx.userId,
  }));

  const { error } = await supabase
    .from('chart_of_accounts')
    .upsert(rows, { onConflict: 'tenant_id,account_code', ignoreDuplicates: true });

  if (error) return { success: false, error: error.message };
  revalidatePath('/accounting/accounts');
  return { success: true, count: rows.length };
}

// ============================================================================
// JOURNAL VOUCHERS
// ============================================================================

/** One page of vouchers, newest first, with the number of vouchers per status that match the search and dates. */
export async function getJournalVouchers(raw: Record<string, string | string[] | undefined> = {}) {
  const f = voucherFilters(raw);
  const supabase = createClient();
  const ctx = await getUserContext();

  // the database searches and counts; loading everything ran into its time limit at about 2,500 vouchers
  const counted = await Promise.all(VOUCHER_STATUSES.map((status) => {
    let q = supabase.from('journal_vouchers').select('id', { count: 'exact', head: true }).eq('tenant_id', ctx.tenantId).eq('status', status);
    if (f.q) q = q.or(containsAny(['voucher_no', 'narration'], f.q));
    if (f.from) q = q.gte('voucher_date', f.from);
    if (f.to) q = q.lte('voucher_date', f.to);
    return q;
  }));
  const failed = counted.find((c) => c.error);
  if (failed?.error) throw new Error(dbErrorMessage(failed.error, 'Could not count the vouchers.'));
  const counts = Object.fromEntries(VOUCHER_STATUSES.map((s, i) => [s, counted[i].count ?? 0])) as Record<VoucherStatus, number>;
  const total = f.status === 'ALL' ? counts.DRAFT + counts.POSTED + counts.CANCELLED : counts[f.status];
  const page = Math.min(f.page, Math.max(1, Math.ceil(total / VOUCHER_PAGE_SIZE)));
  const start = (page - 1) * VOUCHER_PAGE_SIZE;

  let query = supabase
    .from('journal_vouchers')
    .select(`
      *,
      lines:journal_voucher_lines(
        id, line_no, debit_amount, credit_amount, narration, cost_center,
        account:chart_of_accounts(id, account_code, account_name, account_type)
      )
    `)
    .eq('tenant_id', ctx.tenantId);
  if (f.status !== 'ALL') query = query.eq('status', f.status);
  if (f.q) query = query.or(containsAny(['voucher_no', 'narration'], f.q));
  if (f.from) query = query.gte('voucher_date', f.from);
  if (f.to) query = query.lte('voucher_date', f.to);
  const { data, error } = await query
    .order('voucher_date', { ascending: false }).order('created_at', { ascending: false }).order('id')
    .range(start, start + VOUCHER_PAGE_SIZE - 1);
  if (error) throw new Error(dbErrorMessage(error, 'Could not load the vouchers.'));
  return { rows: data ?? [], counts, total, filters: { ...f, page } };
}

/** With `edit` the voucher of that id is corrected instead (a posted one too: migration 084). */
export async function createJournalVoucher(input: CreateJVInput, edit?: EditOf) {
  const parsed = createJVSchema.safeParse(input);
  if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? 'Validation failed' };

  const supabase = createClient();
  const ctx = await getUserContext();
  const d = parsed.data;

  const totalDr = d.lines.reduce((s, l) => s + l.debit_amount, 0);
  const totalCr = d.lines.reduce((s, l) => s + l.credit_amount, 0);

  if (edit) {
    try {
      const res = await amendEntry('journal_vouchers', edit, {
        voucher_date: d.voucher_date, voucher_type: d.voucher_type, narration: d.narration ?? '',
        total_debit: Math.round(totalDr * 100) / 100, total_credit: Math.round(totalCr * 100) / 100,
      }, d.lines.map((l) => ({ ...l, party_id: l.party_id || null, narration: l.narration || null, cost_center: l.cost_center || null })));
      revalidatePath('/accounting/vouchers');
      revalidatePath('/accounting/trial-balance');
      return { success: true, corrected: res };
    } catch (e) { return { success: false, error: e instanceof Error ? e.message : 'Could not save the correction' }; }
  }

  const { data: jv, error: jvErr } = await supabase
    .from('journal_vouchers')
    .insert({
      tenant_id:      ctx.tenantId,
      organisation_id: ctx.organisationId,
      branch_id:      ctx.branchId,
      voucher_no:     d.voucher_no.trim().toUpperCase(),
      voucher_date:   d.voucher_date,
      voucher_type:   d.voucher_type,
      narration:      d.narration ?? '',
      status:         'DRAFT',
      total_debit:    totalDr,
      total_credit:   totalCr,
      created_by:     ctx.userId,
      updated_by:     ctx.userId,
    })
    .select()
    .single();

  if (jvErr || !jv) return { success: false, error: jvErr?.message ?? 'Failed to create voucher' };

  const lineRows = d.lines.map((l, i) => ({
    tenant_id:    ctx.tenantId,
    voucher_id:   jv.id,
    line_no:      i + 1,
    account_id:   l.account_id,
    party_id:     l.party_id || null,
    debit_amount: l.debit_amount,
    credit_amount: l.credit_amount,
    narration:    l.narration || null,
    cost_center:  l.cost_center || null,
  }));

  const { error: linesErr } = await supabase.from('journal_voucher_lines').insert(lineRows);
  if (linesErr) return { success: false, error: linesErr.message };

  await writeAuditLog({ ctx, action: 'INSERT', tableName: 'journal_vouchers', recordId: jv.id, newValues: { voucher_no: jv.voucher_no } });
  revalidatePath('/accounting/vouchers');
  return { success: true, data: jv };
}

export async function postJournalVoucher(id: string) {
  const supabase = createClient();
  const ctx = await getUserContext();

  const { error } = await supabase.rpc('rpc_post_journal_voucher', {
    p_tenant_id:  ctx.tenantId,
    p_voucher_id: id,
    p_user_id:    ctx.userId,
  });

  if (error) return { success: false, error: error.message };

  await writeAuditLog({ ctx, action: 'POST', tableName: 'journal_vouchers', recordId: id, newValues: { status: 'POSTED' } });
  revalidatePath('/accounting/vouchers');
  revalidatePath('/accounting/trial-balance');
  return { success: true };
}

// ============================================================================
// PAYMENT RECEIPTS
// ============================================================================

/** One page of receipts and payments, newest first; the counts and totals are over everything that matches. */
export async function getPaymentReceipts(raw: Record<string, string | string[] | undefined> = {}): Promise<ReceiptList> {
  const f = receiptFilters(raw);
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc('rpt_receipts', {
    p_type: f.type === 'ALL' ? null : f.type, p_status: f.status === 'ALL' ? null : f.status, p_show: f.show === 'ALL' ? null : f.show,
    p_q: f.q || null, p_from: f.from || null, p_to: f.to || null, p_page: f.page, p_size: VOUCHER_PAGE_SIZE,
  });
  if (error) throw new Error(error.message);
  const list = data as Omit<ReceiptList, 'filters'> & { page: number };
  return { rows: list.rows, total: list.total, counts: list.counts, totals: list.totals, filters: { ...f, page: list.page } };
}

/** With `edit` the entry of that id is corrected instead (a posted one too: migration 084); number, type and purpose stay. */
export async function createPaymentReceipt(input: CreateReceiptInput, edit?: EditOf) {
  const parsed = receiptSchema.safeParse(input);
  if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? 'Validation failed' };

  const supabase = createClient();
  const ctx = await getUserContext();
  const d = parsed.data;

  if (edit) {
    try {
      const res = await amendEntry('payment_receipts', edit, {
        receipt_date: d.receipt_date, party_id: d.party_id || null, bank_account_id: d.bank_account_id || null, payment_mode: d.payment_mode, amount: d.amount,
        mr_no: d.mr_no || null, bank_branch: d.bank_branch || null, cheque_no: d.cheque_no || null, cheque_date: d.cheque_date || null,
        bank_name: d.bank_name || null, utr_no: d.utr_no || null, narration: d.narration || null,
      }, null);
      for (const p of ['receipts', 'ar', 'ap', 'cheques', 'trial-balance']) revalidatePath(`/accounting/${p}`);
      return { success: true, corrected: res };
    } catch (e) { return { success: false, error: e instanceof Error ? e.message : 'Could not save the correction' }; }
  }

  const { data, error } = await supabase
    .from('payment_receipts')
    .insert({
      tenant_id:       ctx.tenantId,
      organisation_id: ctx.organisationId,
      branch_id:       ctx.branchId,
      receipt_no:      d.receipt_no?.trim().toUpperCase() || null,
      receipt_purpose: d.receipt_purpose,
      mr_no:           d.mr_no || null,
      bank_branch:     d.bank_branch || null,
      sales_order_id:  d.sales_order_id || null,
      receipt_date:    d.receipt_date,
      receipt_type:    d.receipt_type,
      party_id:        d.party_id || null,
      bank_account_id: d.bank_account_id || null,
      payment_mode:    d.payment_mode,
      amount:          d.amount,
      cheque_no:       d.cheque_no || null,
      cheque_date:     d.cheque_date || null,
      bank_name:       d.bank_name || null,
      utr_no:          d.utr_no || null,
      narration:       d.narration || null,
      status:          'DRAFT',
      created_by:      ctx.userId,
      updated_by:      ctx.userId,
    })
    .select()
    .single();

  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), 'Could not save') };

  await writeAuditLog({ ctx, action: 'INSERT', tableName: 'payment_receipts', recordId: data.id, newValues: { receipt_no: data.receipt_no } });
  revalidatePath('/accounting/receipts');
  return { success: true, data };
}

/**
 * Posts a DRAFT receipt/payment. If no allocations were recorded, the amount is
 * automatically allocated oldest-due-first to the party's outstanding invoices
 * (not for an advance or for unidentified money: those are allocated later).
 * A cheque / DD received is debited to Cheques in Hand by the database, not to the bank.
 * Everything else (journal, invoice outstanding update) happens atomically in
 * rpc_post_payment_receipt (migrations 030/037).
 */
export async function postPaymentReceipt(receiptId: string) {
  const supabase = createClient();
  const ctx = await getUserContext();

  const { data: rc, error: rcErr } = await supabase
    .from('payment_receipts')
    .select('id, receipt_type, receipt_purpose, party_id, amount, payment_mode, bank_account_id, status')
    .eq('id', receiptId)
    .eq('tenant_id', ctx.tenantId)
    .single();
  if (rcErr || !rc) return { success: false, error: 'Receipt not found.' };
  if (rc.status !== 'DRAFT') return { success: false, error: 'Only DRAFT receipts can be posted.' };

  const { data: accts } = await supabase
    .from('chart_of_accounts')
    .select('id, account_code')
    .eq('tenant_id', ctx.tenantId)
    .in('account_code', ['1001', '1002', '1010', '2001']);
  const byCode: Record<string, string> = Object.fromEntries((accts ?? []).map((a) => [a.account_code, a.id]));
  const cashOrBank = rc.bank_account_id ?? (rc.payment_mode === 'CASH' ? byCode['1001'] : byCode['1002']);
  const partyAcct = rc.receipt_type === 'RECEIPT' ? byCode['1010'] : byCode['2001'];
  if (!cashOrBank || !partyAcct) {
    return { success: false, error: 'Chart of accounts is incomplete. Seed the chart of accounts first.' };
  }

  // Auto-allocate (FIFO by due date) when the user did not allocate manually
  const { count } = await supabase
    .from('receipt_allocations')
    .select('id', { count: 'exact', head: true })
    .eq('receipt_id', receiptId);
  if (!count && rc.receipt_purpose === 'INVOICE') {
    const isReceipt = rc.receipt_type === 'RECEIPT';
    const { data: invs } = await supabase
      .from(isReceipt ? 'sales_invoices' : 'purchase_invoices')
      .select('id, outstanding_amount')
      .eq('tenant_id', ctx.tenantId)
      .eq(isReceipt ? 'customer_id' : 'supplier_id', rc.party_id)
      .eq('status', 'POSTED')
      .gt('outstanding_amount', 0)
      .order('due_date', { ascending: true, nullsFirst: false })
      .order('invoice_date', { ascending: true });

    let remaining = Number(rc.amount);
    const rows: { tenant_id: string; receipt_id: string; invoice_type: string; invoice_id: string; allocated_amount: number }[] = [];
    for (const inv of invs ?? []) {
      if (remaining <= 0.001) break;
      const take = Math.min(remaining, Number(inv.outstanding_amount));
      rows.push({
        tenant_id: ctx.tenantId, receipt_id: receiptId,
        invoice_type: isReceipt ? 'SALES_INVOICE' : 'PURCHASE_INVOICE',
        invoice_id: inv.id, allocated_amount: Math.round(take * 100) / 100,
      });
      remaining -= take;
    }
    if (rows.length) {
      const { error: allocErr } = await supabase.from('receipt_allocations').insert(rows);
      if (allocErr) return { success: false, error: allocErr.message };
    }
  }

  const { error } = await supabase.rpc('rpc_post_payment_receipt', {
    p_tenant_id:      ctx.tenantId,
    p_receipt_id:     receiptId,
    p_user_id:        ctx.userId,
    p_debit_account:  rc.receipt_type === 'RECEIPT' ? cashOrBank : partyAcct,
    p_credit_account: rc.receipt_type === 'RECEIPT' ? partyAcct : cashOrBank,
  });
  if (error) return { success: false, error: error.message };

  await writeAuditLog({ ctx, action: 'POST', tableName: 'payment_receipts', recordId: receiptId, newValues: { status: 'POSTED' } });
  revalidatePath('/accounting/receipts');
  revalidatePath('/accounting/ar');
  revalidatePath('/accounting/ap');
  revalidatePath('/accounting/trial-balance');
  return { success: true };
}

/** Books unidentified money to the party who paid it (DR 2025 / CR debtors). */
export async function identifyReceipt(receiptId: string, input: { party_id: string; date: string; note: string }): Promise<{ success: boolean; error?: string }> {
  const p = z.object({ party_id: z.string().uuid('Choose the party who paid'), date: z.string().min(1, 'Enter the date'),
    note: z.string().trim().min(10, 'Write the proof seen (at least 10 characters)').max(500) }).safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message };
  const ctx = await getUserContext();
  const { error } = await createClient().rpc('identify_receipt', { p_receipt: receiptId, p_party: p.data.party_id, p_date: p.data.date, p_note: p.data.note });
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), 'Could not save') };
  await writeAuditLog({ ctx, action: 'POST', tableName: 'payment_receipts', recordId: receiptId, newValues: { identified_party: p.data.party_id }, reason: p.data.note });
  for (const path of ['/accounting/receipts', '/accounting/ar', '/daily']) revalidatePath(path);
  return { success: true };
}

/** Sales orders of a party that an advance can be linked to. */
export async function loadPartyOrders(partyId: string): Promise<{ id: string; order_number: string; order_date: string }[]> {
  const ctx = await getUserContext();
  const { data, error } = await createClient().from('sales_orders').select('id, order_number, order_date')
    .eq('tenant_id', ctx.tenantId).eq('organisation_id', ctx.organisationId).eq('customer_id', partyId).neq('status', 'CANCELLED')
    .order('order_date', { ascending: false }).limit(50);
  if (error) throw new Error(error.message);
  return data ?? [];
}

export async function linkReceiptOrder(receiptId: string, orderId: string | null): Promise<{ success: boolean; error?: string }> {
  const ctx = await getUserContext();
  const { error } = await createClient().rpc('link_receipt_order', { p_receipt: receiptId, p_order: orderId || null });
  if (error) return { success: false, error: dbErrorMessage(new Error(error.message), 'Could not save') };
  await writeAuditLog({ ctx, action: 'UPDATE', tableName: 'payment_receipts', recordId: receiptId, newValues: { sales_order_id: orderId } });
  revalidatePath('/accounting/receipts');
  return { success: true };
}

// ============================================================================
// TRIAL BALANCE
// ============================================================================

export async function getTrialBalance() {
  const supabase = createClient();
  const ctx = await getUserContext();

  const { data, error } = await supabase
    .from('vw_trial_balance')
    .select('*')
    .eq('tenant_id', ctx.tenantId)
    .order('account_code', { ascending: true });

  if (error) throw new Error(error.message);
  return data ?? [];
}

// ============================================================================
// AR / AP AGEING
// ============================================================================

type AgeingInvoiceRow = {
  id: string; invoice_no: string; invoice_date: string; due_date: string | null;
  grand_total: number; amount_paid: number; outstanding: number; daysOverdue: number;
  party: { id: string; name: string; gstin: string | null } | null;
};

function toAgeingRow(
  inv: {
    id: string; invoice_number: string; invoice_date: string; due_date: string | null;
    total: number; paid: number; party: unknown;
  },
  today: string
): AgeingInvoiceRow | null {
  const outstanding = Math.round((Number(inv.total) - Number(inv.paid)) * 100) / 100;
  if (outstanding <= 0.001) return null;
  const dueDate = inv.due_date ?? inv.invoice_date;
  const daysOverdue = Math.floor((new Date(today).getTime() - new Date(dueDate).getTime()) / 86400000);
  const party = Array.isArray(inv.party) ? inv.party[0] : inv.party;
  return {
    id: inv.id, invoice_no: inv.invoice_number, invoice_date: inv.invoice_date, due_date: inv.due_date,
    grand_total: Number(inv.total), amount_paid: Number(inv.paid), outstanding, daysOverdue,
    party: (party as AgeingInvoiceRow['party']) ?? null,
  };
}

export async function getReceivablesAgeing(): Promise<AgeingInvoiceRow[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const today = new Date().toISOString().split('T')[0];

  const { data, error } = await supabase
    .from('sales_invoices')
    .select('id, invoice_number, invoice_date, due_date, net_receivable, amount_received, party:parties!customer_id(id, name, gstin)')
    .eq('tenant_id', ctx.tenantId)
    .eq('organisation_id', ctx.organisationId)
    .eq('status', 'POSTED')
    .order('due_date', { ascending: true });

  if (error) throw new Error(error.message);

  return (data ?? [])
    .map((i) => toAgeingRow({ ...i, total: i.net_receivable, paid: i.amount_received }, today))
    .filter((r): r is AgeingInvoiceRow => r !== null);
}

export async function getPayablesAgeing(): Promise<AgeingInvoiceRow[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const today = new Date().toISOString().split('T')[0];

  const { data, error } = await supabase
    .from('purchase_invoices')
    .select('id, invoice_number, invoice_date, due_date, net_payable, amount_paid, party:parties!supplier_id(id, name, gstin)')
    .eq('tenant_id', ctx.tenantId)
    .eq('organisation_id', ctx.organisationId)
    .eq('status', 'POSTED')
    .order('due_date', { ascending: true });

  if (error) throw new Error(error.message);

  return (data ?? [])
    .map((i) => toAgeingRow({ ...i, total: i.net_payable, paid: i.amount_paid }, today))
    .filter((r): r is AgeingInvoiceRow => r !== null);
}

// ============================================================================
// LOOKUPS
// ============================================================================

export async function getAccountingLookups() {
  const supabase = createClient();
  const ctx = await getUserContext();

  const [accountsRes, partiesRes] = await Promise.all([
    supabase
      .from('chart_of_accounts')
      .select('id, account_code, account_name, account_type, is_control_account, control_type')
      .eq('tenant_id', ctx.tenantId)
      .eq('is_active', true)
      .order('account_code'),
    supabase
      .from('parties')
      .select('id, name, gstin, party_type')
      .eq('tenant_id', ctx.tenantId)
      .eq('is_active', true)
      .order('name'),
  ]);

  return {
    accounts:  accountsRes.data  ?? [],
    parties:   partiesRes.data   ?? [],
  };
}
