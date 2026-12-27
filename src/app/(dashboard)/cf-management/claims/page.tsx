import type { Metadata } from "next";
import { getCfClaims, getCfLocations, type CfClaim, type CfLocation } from "@/actions/cf-dispatch";
import { getParties } from "@/actions/parties";
import { getProducts } from "@/actions/products";
import { getMyEntryRights } from "@/actions/entries";
import { NO_RIGHT, type EntryRight } from "@/lib/entries";
import CfClaimsClient from "./CfClaimsClient";

export const metadata: Metadata = { title: "C&F Claims — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function CfClaimsPage() {
  let claims: CfClaim[] = [];
  let locations: CfLocation[] = [];
  let parties: { id: string; name: string; party_type: string }[] = [];
  let products: { id: string; name: string }[] = [];
  let right: EntryRight = NO_RIGHT;
  let error: string | null = null;
  try {
    const [c, l, pa, pr, rights] = await Promise.all([getCfClaims(), getCfLocations(), getParties(), getProducts(), getMyEntryRights()]);
    right = rights.cf_claims;
    claims = c;
    locations = l;
    parties = (pa as { id: string; name: string; party_type: string }[]).map((x) => ({ id: x.id, name: x.name, party_type: x.party_type }));
    products = (pr as { id: string; name: string }[]).map((x) => ({ id: x.id, name: x.name }));
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load claims.";
  }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Shortage &amp; Damage Claims</h1>
          <p className="page-subtitle">
            Claims against the supplier, transporter or C&amp;F agent: opened automatically from short receipts, or raised by hand
            (for example excess handling charges). Recording a settlement does not post money: book the credit note or receipt in
            Accounting, and write the lost stock off with a stock adjustment.
          </p>
        </div>
      </div>
      {error ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div>
             : <CfClaimsClient claims={claims} locations={locations} parties={parties} products={products} right={right} />}
    </div>
  );
}
