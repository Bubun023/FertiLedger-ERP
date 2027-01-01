import { istToday } from "@/lib/daily-work";
import PurchaseAnalyticsClient from "./PurchaseAnalyticsClient";

export const metadata = { title: "Purchase Analytics | FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default function PurchaseAnalyticsPage() {
  return <PurchaseAnalyticsClient today={istToday()} />;
}
