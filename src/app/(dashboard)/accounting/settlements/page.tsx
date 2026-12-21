import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getCompanySchemes, getSchemeClaims, getSchemeFormOptions, getSchemeRights } from "@/actions/company-schemes";
import SchemeSettlementsClient from "./SchemeSettlementsClient";

export const metadata: Metadata = { title: "Scheme Settlements — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function SettlementsPage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const [schemes, claims, options, rights] = await Promise.all([
    getCompanySchemes(), getSchemeClaims(), getSchemeFormOptions(), getSchemeRights(),
  ]);

  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Scheme Settlements</h1>
          <p className="page-subtitle">
            Rebates, scheme discounts, turnover incentives and freight claims from supplier companies, tracked from claim to credit note or payment
          </p>
        </div>
      </div>
      <SchemeSettlementsClient schemes={schemes} claims={claims} options={options} rights={rights} />
    </div>
  );
}
