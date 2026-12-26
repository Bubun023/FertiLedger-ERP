import { Metadata } from 'next';
import { redirect } from 'next/navigation';
import { getUserContext } from '@/actions/context';
import { getPaymentReceipts } from '@/actions/accounting';
import { getMyEntryRights } from '@/actions/entries';
import { getFormLookups } from '@/actions/lookups';
import { dbErrorMessage } from '@/lib/db-error';
import { istToday } from '@/lib/daily-work';
import LoadError from '@/components/LoadError';
import ReceiptsClient from './ReceiptsClient';

export const metadata: Metadata = { title: 'Payment Receipts — FertiLedger ERP' };

const load = () => Promise.all([getPaymentReceipts(), getFormLookups(['parties', 'accounts']), getMyEntryRights()]);

export default async function ReceiptsPage({ searchParams }: { searchParams?: { show?: string } }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect('/login'); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(); }
  catch (e) { return <LoadError title="Receipts and Payments" message={dbErrorMessage(e, 'Please try again.')} />; }
  const [receipts, lookups, rights] = data;
  return <ReceiptsClient initialData={receipts as unknown as Parameters<typeof ReceiptsClient>[0]['initialData']} lookups={lookups}
    today={istToday()} canWrite={role !== 'VIEWER'} right={rights.payment_receipts} initialShow={searchParams?.show === 'unidentified' ? 'UNIDENTIFIED' : 'ALL'} />;
}
