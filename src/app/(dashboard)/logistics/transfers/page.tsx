import { Metadata } from 'next';
import { redirect } from 'next/navigation';
import { getUserContext } from '@/actions/context';
import { getStockTransfers } from '@/actions/logistics';
import { getFormLookups } from '@/actions/lookups';
import StockTransfersClient from './StockTransfersClient';
import { getMyEntryRights } from '@/actions/entries';

export const metadata: Metadata = { title: 'Stock Transfers — FertiLedger ERP' };

export default async function StockTransfersPage() {
  try {
    await getUserContext();
  } catch {
    redirect('/login');
  }

  const [transfers, lookups, rights] = await Promise.all([
    getStockTransfers(), getFormLookups(['parties', 'locations', 'products', 'batches', 'transporters']), getMyEntryRights(),
  ]);

  return <StockTransfersClient initialData={transfers as unknown as Parameters<typeof StockTransfersClient>[0]['initialData']} lookups={lookups} right={rights.stock_transfers} />;
}
