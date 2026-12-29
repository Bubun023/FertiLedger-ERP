import { Metadata } from 'next';
import { redirect } from 'next/navigation';
import { getUserContext } from '@/actions/context';
import { getJournalVouchers } from '@/actions/accounting';
import { getMyEntryRights } from '@/actions/entries';
import { getFormLookups } from '@/actions/lookups';
import JournalVouchersClient from './JournalVouchersClient';

export const metadata: Metadata = { title: 'Journal Vouchers — FertiLedger ERP' };

export default async function JournalVouchersPage({ searchParams }: { searchParams: Record<string, string | string[] | undefined> }) {
  try { await getUserContext(); } catch { redirect('/login'); }
  const [vouchers, lookups, rights] = await Promise.all([getJournalVouchers(searchParams), getFormLookups(['accounts', 'parties']), getMyEntryRights()]);
  return <JournalVouchersClient list={vouchers as unknown as Parameters<typeof JournalVouchersClient>[0]['list']} lookups={lookups} right={rights.journal_vouchers} />;
}
