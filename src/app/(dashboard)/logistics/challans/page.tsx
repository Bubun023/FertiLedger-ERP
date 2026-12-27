import { Metadata } from 'next';
import { redirect } from 'next/navigation';
import { getUserContext } from '@/actions/context';
import { getDeliveryChallans } from '@/actions/logistics';
import { getFormLookups } from '@/actions/lookups';
import ChallansClient from './ChallansClient';
import { getMyEntryRights } from '@/actions/entries';

export const metadata: Metadata = { title: 'Delivery Challans — FertiLedger ERP' };

export default async function ChallansPage() {
  try {
    await getUserContext();
  } catch {
    redirect('/login');
  }

  const [challans, lookups, rights] = await Promise.all([
    getDeliveryChallans(), getFormLookups(['parties', 'locations', 'products', 'batches', 'transporters']), getMyEntryRights(),
  ]);

  return (
    <ChallansClient
      initialData={challans as unknown as Parameters<typeof ChallansClient>[0]['initialData']}
      lookups={lookups}
      right={rights.delivery_challans}
    />
  );
}
