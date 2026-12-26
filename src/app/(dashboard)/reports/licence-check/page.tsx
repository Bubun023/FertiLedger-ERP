import { getLicenceCheckReport } from "@/actions/licences";
import { formatDate } from "@/lib/utils";

export const metadata = { title: "Licence Check | FertiLedger ERP" };
export const dynamic = "force-dynamic";

type Row = {
  invoice_id: string;
  invoice_number: string;
  invoice_date: string;
  party_name: string;
  party_gstin: string | null;
  gst_status: string;
  fert_authorization: string | null;
  licence_numbers: string | null;
  product_name: string;
  batch_number: string | null;
  qty: number;
  admin_override: boolean;
};

export default async function LicenceCheckPage({
  searchParams,
}: {
  searchParams: { from?: string; to?: string };
}) {
  const from = searchParams.from ?? "";
  const to = searchParams.to ?? "";

  let rows: Row[] = [];
  let error: string | null = null;
  try {
    rows = (await getLicenceCheckReport(from || undefined, to || undefined)) as Row[];
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load the report.";
  }

  return (
    <div className="p-6 space-y-6">
      <div>
        <h1 className="text-2xl font-bold text-slate-900">Licence Check: Fertilizer Sales</h1>
        <p className="text-sm text-slate-500 mt-1">
          Every posted fertilizer sale, with the party&apos;s authorization, its licence numbers and any compliance override.
          Sales to parties without a valid licence are blocked at posting, so this report should show only valid or overridden sales.
        </p>
      </div>

      <form className="flex flex-wrap gap-3 items-end" method="get">
        <div>
          <label className="form-label" htmlFor="from">From</label>
          <input id="from" name="from" type="date" defaultValue={from} className="input" />
        </div>
        <div>
          <label className="form-label" htmlFor="to">To</label>
          <input id="to" name="to" type="date" defaultValue={to} className="input" />
        </div>
        <button type="submit" className="btn btn-primary">Apply</button>
      </form>

      {error && (
        <div className="card p-4 text-sm text-red-700 bg-red-50">Could not load the report: {error}</div>
      )}

      {!error && (
        <div className="card overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="bg-slate-50 text-left text-slate-600">
              <tr>
                <th className="p-3">Invoice</th>
                <th className="p-3">Date</th>
                <th className="p-3">Party</th>
                <th className="p-3">GSTIN</th>
                <th className="p-3">Authorization</th>
                <th className="p-3">Licence no.</th>
                <th className="p-3">Product</th>
                <th className="p-3">Batch</th>
                <th className="p-3 text-right">Qty</th>
                <th className="p-3">Override</th>
              </tr>
            </thead>
            <tbody>
              {rows.length === 0 && (
                <tr><td colSpan={10} className="p-6 text-center text-slate-500">No fertilizer sales in this period.</td></tr>
              )}
              {rows.map((r, i) => (
                <tr key={`${r.invoice_id}-${i}`} className="border-t">
                  <td className="p-3 font-mono">{r.invoice_number}</td>
                  <td className="p-3">{formatDate(r.invoice_date)}</td>
                  <td className="p-3">{r.party_name}</td>
                  <td className="p-3 font-mono">{r.party_gstin ?? "-"}</td>
                  <td className="p-3">{r.fert_authorization ?? <span className="text-amber-700">Not classified</span>}</td>
                  <td className="p-3">{r.licence_numbers ?? <span className="text-red-700">None on file</span>}</td>
                  <td className="p-3">{r.product_name}</td>
                  <td className="p-3">{r.batch_number ?? "-"}</td>
                  <td className="p-3 text-right">{r.qty}</td>
                  <td className="p-3">{r.admin_override ? <span className="text-amber-700 font-medium">Yes</span> : "No"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
