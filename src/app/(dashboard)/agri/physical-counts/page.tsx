import type { Metadata } from "next";
import { getPhysicalCounts, type PhysicalCount } from "@/actions/agri";
import { getLocations } from "@/actions/locations";
import { getProducts } from "@/actions/products";
import PhysicalCountsClient from "./PhysicalCountsClient";

export const metadata: Metadata = { title: "Physical Stock Counts — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function PhysicalCountsPage() {
  let counts: PhysicalCount[] = [];
  let error: string | null = null;
  let locations: { id: string; name: string }[] = [];
  let products: { id: string; name: string; uom: string }[] = [];
  try {
    const [c, l, p] = await Promise.all([getPhysicalCounts(), getLocations(), getProducts()]);
    counts = c;
    locations = (l as { id: string; name: string; is_active?: boolean }[]).filter((x) => x.is_active !== false).map((x) => ({ id: x.id, name: x.name }));
    products = (p as { id: string; name: string; unit_of_measure: string; is_active?: boolean; category: string }[])
      .filter((x) => x.is_active !== false)
      .sort((a, b) => Number(b.category === "FERTILIZER") - Number(a.category === "FERTILIZER") || a.name.localeCompare(b.name))
      .map((x) => ({ id: x.id, name: x.name, uom: x.unit_of_measure }));
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load counts.";
  }

  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Physical Stock Counts</h1>
          <p className="page-subtitle">
            Record what was physically counted at a godown. The book quantity on that date is saved with the count and any
            difference shows on the 4-Way Reconciliation. Counting never changes stock: post a stock adjustment to correct it.
            C&amp;F agents&apos; counts are recorded under C&amp;F Management → C&amp;F Stock.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load counts: {error}</div>
             : <PhysicalCountsClient initialCounts={counts} locations={locations} products={products} />}
    </div>
  );
}
