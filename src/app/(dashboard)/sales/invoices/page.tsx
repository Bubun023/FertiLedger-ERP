import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getSalesInvoices, getCustomerReceivables, getCompanyStateCode, getOrdersToInvoice, getMfmsDdPending } from "@/actions/sales-invoices";
import { getOpenChallans } from "@/actions/sale-challans";
import { getMyEntryRights } from "@/actions/entries";
import { getParties } from "@/actions/parties";
import { getLocations } from "@/actions/locations";
import { getProducts } from "@/actions/products";
import SalesInvoicesClient, { type InvoiceFormOptions } from "./SalesInvoicesClient";

export const metadata: Metadata = { title: "Tax Invoices — Sales" };

const CF_TYPES = ["CF_DEPOT", "THIRD_PARTY", "COMPANY_DEPOT"];
const UNSALEABLE = ["DAMAGED", "EXPIRED", "QUARANTINE", "IN_TRANSIT"];

export default async function SalesInvoicesPage({ searchParams }: { searchParams?: { order?: string; challans?: string } }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  const [invoices, receivables, parties, locations, products, companyState, orders, mfmsPending, rights, challans] = await Promise.all([
    getSalesInvoices(), getCustomerReceivables(), getParties(), getLocations(), getProducts(), getCompanyStateCode(),
    getOrdersToInvoice(), getMfmsDdPending(), getMyEntryRights(), getOpenChallans(),
  ]);

  type P = { id: string; name: string; display_name: string | null; party_type: string; is_customer: boolean | null; gstin: string | null; phone: string | null;
             address: string | null; fert_authorization: string | null; state_code: string | null; credit_days: number | null };
  type L = { id: string; name: string; code: string | null; location_type: string; ownership: string | null; is_retail_counter: boolean | null };
  type Pr = { id: string; name: string; product_code: string | null; hsn_code: string | null; unit_of_measure: string;
              gst_rate: number | null; selling_price: number | null; mrp: number | null; category: string; units_per_case: number | null };

  const options: InvoiceFormOptions = {
    customers: (parties as P[])
      .filter((p) => p.is_customer || ["CUSTOMER", "BOTH"].includes(p.party_type))
      .map((p) => ({ id: p.id, name: p.display_name ?? p.name, gstin: p.gstin, phone: p.phone, address: p.address, fertAuthorization: p.fert_authorization,
                     stateCode: p.state_code, creditDays: p.credit_days ?? 0 })),
    companyState,
    locations: (locations as L[])
      .filter((l) => !UNSALEABLE.includes(l.location_type))
      .map((l) => ({ id: l.id, name: l.name, code: l.code,
                     isCf: CF_TYPES.includes(l.location_type) || l.ownership === "CF_AGENT", isRetailCounter: !!l.is_retail_counter })),
    products: (products as Pr[]).map((p) => ({
      id: p.id, name: p.name, code: p.product_code, hsn: p.hsn_code ?? "", uom: p.unit_of_measure,
      gstRate: Number(p.gst_rate ?? 0), price: Number(p.selling_price ?? p.mrp ?? 0), category: p.category,
      unitsPerCase: p.units_per_case ?? null,
    })),
  };

  return <SalesInvoicesClient
    initialInvoices={invoices as unknown as Parameters<typeof SalesInvoicesClient>[0]["initialInvoices"]}
    customerReceivables={receivables}
    options={options}
    orders={orders}
    mfmsPending={mfmsPending}
    initialOrderId={searchParams?.order}
    challans={challans}
    initialChallanIds={searchParams?.challans?.split(",").filter(Boolean)}
    isAdmin={role === "SUPER_ADMIN" || role === "BRANCH_ADMIN"}
    right={rights.sales_invoices}
  />;
}
