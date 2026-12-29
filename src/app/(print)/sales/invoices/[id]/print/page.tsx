import { cache } from "react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getInvoiceForPrint } from "@/actions/sales-invoices";
import { rupeesInWords } from "@/lib/amount-words";
import PrintButton from "@/components/PrintButton";
import SendInvoice from "@/components/sales/SendInvoice";
import { invoiceFileName } from "@/lib/invoice-send";

const load = cache(getInvoiceForPrint);   // the title and the page share one read

/** The title is the file name the browser offers for "Save as PDF". */
export async function generateMetadata({ params }: { params: { id: string } }): Promise<Metadata> {
  const d = await load(params.id).catch(() => null);
  return { title: d ? invoiceFileName(String(d.invoice.invoice_number), d.company.tradeName || d.company.name) : "Print invoice" };
}

const inr = (n: number) => n.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const qtyFmt = (n: number) => n.toLocaleString("en-IN", { maximumFractionDigits: 3 });
const dmy = (d: unknown) => {
  if (typeof d !== "string" || !d) return "";
  const [y, m, day] = d.slice(0, 10).split("-");
  return `${day}-${m}-${y}`;
};

export default async function InvoicePrintPage({ params, searchParams }: { params: { id: string }; searchParams?: { auto?: string } }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  const data = await load(params.id);
  if (!data) notFound();
  const { company, invoice: inv, customer, shipTo, lines } = data;
  const n = (k: string) => Number(inv[k] ?? 0);
  const s = (k: string) => (inv[k] == null || inv[k] === "" ? null : String(inv[k]));
  const memo = !!inv.is_counter_memo;
  const interstate = !!inv.is_interstate;
  const draft = inv.status !== "POSTED";

  // HSN-wise tax summary
  const hsn = new Map<string, { taxable: number; rate: number; cgst: number; sgst: number; igst: number }>();
  for (const l of lines) {
    const key = `${l.hsn_code}|${l.gst_rate}`;
    const h = hsn.get(key) ?? { taxable: 0, rate: l.gst_rate, cgst: 0, sgst: 0, igst: 0 };
    h.taxable += l.taxable_amount; h.cgst += l.cgst_amount; h.sgst += l.sgst_amount; h.igst += l.igst_amount;
    hsn.set(key, h);
  }
  const multiLoc = new Set(lines.map((l) => l.location)).size > 1;

  return (
    <div className="min-h-screen bg-surface-subtle print:bg-white">
      <div className="mx-auto flex max-w-4xl items-center justify-between px-4 py-4 print:hidden">
        <Link href={memo ? "/sales/counter" : "/sales/invoices"} className="text-sm text-ink-muted hover:text-ink">← Back</Link>
        <div className="flex gap-2">
          {!draft && <SendInvoice invoiceId={params.id} invoiceNumber={String(inv.invoice_number)} label onPrintPage />}
          <PrintButton auto={searchParams?.auto === "1"} />
        </div>
      </div>

      <article className="mx-auto max-w-4xl overflow-x-auto bg-white p-8 text-[12px] leading-snug text-black shadow print:max-w-none print:overflow-visible print:p-0 print:shadow-none">
        {draft && (
          <p className="mb-3 border border-red-400 py-1 text-center text-sm font-bold uppercase tracking-widest text-red-600">
            {inv.status === "DRAFT" ? "Draft: not posted" : inv.status}
          </p>
        )}
        <header className="flex items-start justify-between border-b-2 border-black pb-3">
          <div>
            <h1 className="text-lg font-bold">{company.tradeName || company.name}</h1>
            {company.tradeName && company.tradeName !== company.name && <p>{company.name}</p>}
            {company.address && <p>{company.address}</p>}
            <p>
              {company.gstin && <>GSTIN: <b>{company.gstin}</b></>}
              {company.stateCode && <> · State code {company.stateCode}</>}
            </p>
            {(company.fertLicence || company.dealerId) && (
              <p>
                {company.fertLicence && <>Fert. licence: {company.fertLicence}</>}
                {company.dealerId && <> · MFMS dealer ID: {company.dealerId}</>}
              </p>
            )}
          </div>
          <div className="text-right">
            <p className="text-base font-bold uppercase">{memo ? "Cash Memo" : "Tax Invoice"}</p>
            <p>No: <b>{inv.invoice_number}</b></p>
            <p>Date: {dmy(inv.invoice_date)}</p>
            {s("mfms_dd_number") && <p>MFMS DD no: <b>{s("mfms_dd_number")}</b></p>}
            {s("eway_bill_number") && <p>E-way bill: {s("eway_bill_number")}</p>}
            {!memo && <p>{s("sale_type")}{s("due_date") ? ` · due ${dmy(inv.due_date)}` : ""}</p>}
          </div>
        </header>

        <section className="grid grid-cols-2 gap-4 border-b border-black py-3">
          <div>
            <p className="text-[10px] font-semibold uppercase text-gray-600">{memo ? "Buyer" : "Bill to"}</p>
            {customer ? (
              <>
                <p className="font-semibold">{customer.name}</p>
                {customer.address && <p>{customer.address}</p>}
                {customer.phone && <p>Phone: {customer.phone}</p>}
                {customer.gstin && <p>GSTIN: <b>{customer.gstin}</b></p>}
                {customer.mfmsId && <p>MFMS ID: {customer.mfmsId}</p>}
              </>
            ) : <p>Cash sale</p>}
          </div>
          <div>
            {!memo && <p>Place of supply: {s("place_of_supply") ?? "—"}{interstate ? " (interstate)" : ""}</p>}
            {inv.is_reverse_charge ? <p>Tax payable on reverse charge: Yes</p> : null}
            {!memo && shipTo && (
              <>
                <p className="mt-1 text-[10px] font-semibold uppercase text-gray-600">Ship to</p>
                <p className="font-semibold">{shipTo.name}</p>
                {shipTo.address && <p>{shipTo.address}</p>}
              </>
            )}
            {data.challans.length > 0 && <p className="mt-1">Goods delivered on challan no. {data.challans.join(", ")}</p>}
            {s("cf_delivery_order_ref") && <p>Delivery order: {s("cf_delivery_order_ref")} · withdrawal {s("cf_withdrawal_req_no")}</p>}
          </div>
        </section>

        <table className="mt-3 w-full border-collapse">
          <thead>
            <tr className="border-y border-black text-left text-[10px] uppercase">
              <th className="py-1 pr-1">#</th>
              <th className="py-1 pr-1">Item</th>
              <th className="py-1 pr-1">HSN</th>
              <th className="py-1 pr-1">Batch / expiry</th>
              {multiLoc && <th className="py-1 pr-1">From</th>}
              <th className="py-1 pr-1 text-right">Qty</th>
              <th className="py-1 pr-1 text-right">Rate</th>
              <th className="py-1 pr-1 text-right">Disc</th>
              <th className="py-1 pr-1 text-right">Taxable</th>
              <th className="py-1 pr-1 text-right">GST %</th>
              <th className="py-1 text-right">Amount</th>
            </tr>
          </thead>
          <tbody>
            {lines.map((l) => (
              <tr key={l.line_no} className="border-b border-gray-300 align-top">
                <td className="py-1 pr-1">{l.line_no}</td>
                <td className="py-1 pr-1">{l.product}{l.mrp ? <span className="block text-[10px] text-gray-600">MRP {inr(l.mrp)}</span> : null}</td>
                <td className="py-1 pr-1">{l.hsn_code}</td>
                <td className="py-1 pr-1">{l.batch_number ?? ""}{l.expiry_date ? <span className="block text-[10px]">exp {dmy(l.expiry_date)}</span> : null}</td>
                {multiLoc && <td className="py-1 pr-1">{l.location}</td>}
                <td className="py-1 pr-1 text-right">{qtyFmt(l.qty)} {l.unit_of_measure}{l.free_qty ? <span className="block text-[10px]">+{qtyFmt(l.free_qty)} free</span> : null}</td>
                <td className="py-1 pr-1 text-right">{inr(l.unit_price)}</td>
                <td className="py-1 pr-1 text-right">{l.discount_amount ? inr(l.discount_amount) : ""}</td>
                <td className="py-1 pr-1 text-right">{inr(l.taxable_amount)}</td>
                <td className="py-1 pr-1 text-right">{l.gst_rate}</td>
                <td className="py-1 text-right">{inr(l.line_total)}</td>
              </tr>
            ))}
          </tbody>
        </table>

        <section className="mt-3 grid grid-cols-2 gap-6">
          <div>
            {!memo && hsn.size > 0 && (
              <table className="w-full border-collapse text-[10px]">
                <thead>
                  <tr className="border-y border-black text-left uppercase">
                    <th className="py-0.5">HSN</th><th className="py-0.5 text-right">Taxable</th>
                    {interstate ? <th className="py-0.5 text-right">IGST</th>
                      : <><th className="py-0.5 text-right">CGST</th><th className="py-0.5 text-right">SGST</th></>}
                  </tr>
                </thead>
                <tbody>
                  {Array.from(hsn.entries()).map(([k, h]) => (
                    <tr key={k} className="border-b border-gray-300">
                      <td className="py-0.5">{k.split("|")[0]} @ {h.rate}%</td>
                      <td className="py-0.5 text-right">{inr(h.taxable)}</td>
                      {interstate ? <td className="py-0.5 text-right">{inr(h.igst)}</td>
                        : <><td className="py-0.5 text-right">{inr(h.cgst)}</td><td className="py-0.5 text-right">{inr(h.sgst)}</td></>}
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
            <p className="mt-2"><span className="text-[10px] uppercase text-gray-600">Amount in words: </span>{rupeesInWords(n("net_receivable"))}</p>
            {s("narration") && <p className="mt-1 text-[10px] text-gray-700">{s("narration")}</p>}
          </div>
          <table className="w-full self-start">
            <tbody>
              <tr><td>Taxable value</td><td className="text-right">{inr(n("taxable_amount"))}</td></tr>
              {interstate
                ? <tr><td>IGST</td><td className="text-right">{inr(n("igst_amount"))}</td></tr>
                : <>
                    <tr><td>CGST</td><td className="text-right">{inr(n("cgst_amount"))}</td></tr>
                    <tr><td>SGST</td><td className="text-right">{inr(n("sgst_amount"))}</td></tr>
                  </>}
              {n("other_charges") ? <tr><td>Other charges</td><td className="text-right">{inr(n("other_charges"))}</td></tr> : null}
              {n("round_off") ? <tr><td>Round off</td><td className="text-right">{inr(n("round_off"))}</td></tr> : null}
              <tr className="border-t-2 border-black text-sm font-bold"><td className="pt-1">Total</td><td className="pt-1 text-right">₹ {inr(n("net_receivable"))}</td></tr>
            </tbody>
          </table>
        </section>

        <footer className="mt-10 flex items-end justify-between">
          <p className="max-w-sm text-[10px] text-gray-600">
            Goods once sold are subject to the terms agreed. Check batch and expiry at delivery.
          </p>
          <div className="text-center">
            <p className="mb-8">For {company.tradeName || company.name}</p>
            <p className="border-t border-black px-6 pt-0.5 text-[10px]">Authorised signatory</p>
          </div>
        </footer>
      </article>
    </div>
  );
}
