import { getDistributorTrade } from "@/actions/distributors";
import { fyStart, istToday } from "@/lib/ist";
import DistributorTradeClient from "./DistributorTradeClient";

export const metadata = { title: "Distributor Trade | FertiLedger ERP" };
export const dynamic = "force-dynamic";

const date = (s: string | undefined, or: string) => (s && /^\d{4}-\d{2}-\d{2}$/.test(s) ? s : or);

export default async function DistributorTradePage({ searchParams }: { searchParams: { from?: string; to?: string } }) {
  const today = istToday();
  const from = date(searchParams.from, fyStart(today)), to = date(searchParams.to, today);
  return <DistributorTradeClient data={await getDistributorTrade({ from, to })} from={from} to={to} today={today} />;
}
