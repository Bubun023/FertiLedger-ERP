import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getSalesInvoices, getCustomerReceivables, getCompanyStateCode, getOrdersToInvoice, getMfmsDdPending } from "@/actions/sales-invoices";
import { getOpenChallans } from "@/actions/sale-challans";
import { getMyEntryRights } from "@/actions/entries";
import { getPartiesById } from "@/actions/party-search";
import { getLocations } from "@/actions/locations";
import { getProducts } from "@/actions/products";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import SalesInvoicesClient, { type InvoiceFormOptions } from "./SalesInvoicesClient";

export const metadata: Metadata = { title: "Tax Invoices — Sales" };

const CF_TYPES = ["CF_DEPOT", "THIRD_PARTY", "COMPANY_DEPOT"];
const UNSALEABLE = ["DAMAGED", "EXPIRED", "QUARANTINE", "IN_TRANSIT"];

type Params = Record<string, string | string[] | undefined>;
const load = async (params: Params) => {
  const data = await Promise.all([
  getSalesInvoices(params), getCustomerReceivables(), getLocations(), getProducts(), getCompanyStateCode(),
  getOrdersToInvoice(), getMfmsDdPending(), getMyEntryRights(), getOpenChallans(),
  ]);
  // only the customers of open orders and challans come along: choosing one of those fills the form at once; all others are searched
  const customers = await getPartiesById([...data[5].map((o) => o.customer_id), ...data[8].map((c) => c.party_id)].filter((id): id is string => !!id));
  return [...data, customers] as const;
};

export default async function SalesInvoicesPage({ searchParams = {} }: { searchParams?: Params }) {
  let role: string | null;
  try { role = (await getUserContext()).roleName; } catch { redirect("/login"); }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(searchParams); }
  catch (e) { return <LoadError title="Tax Invoices" message={dbErrorMessage(e, "Please try again.")} />; }
  const [list, receivables, locations, products, companyState, orders, mfmsPending, rights, challans, customers] = data;
  const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);

  type L = { id: string; name: string; code: string | null; location_type: string; ownership: string | null; is_retail_counter: boolean | null };
  type Pr = { id: string; name: string; product_code: string | null; hsn_code: string | null; unit_of_measure: string;
              gst_rate: number | null; selling_price: number | null; mrp: number | null; category: string; units_per_case: number | null };

  const options: InvoiceFormOptions = {
    customers,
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
    list={list}
    customerReceivables={receivables}
    options={options}
    orders={orders}
    mfmsPending={mfmsPending}
    initialOrderId={one(searchParams.order)}
    challans={challans}
    initialChallanIds={one(searchParams.challans)?.split(",").filter(Boolean)}
    isAdmin={role === "SUPER_ADMIN" || role === "BRANCH_ADMIN"}
    right={rights.sales_invoices}
  />;
}
