import type { Metadata } from "next";
import Link from "next/link";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getDailyPack } from "@/actions/daily-pack";
import LoadError from "@/components/LoadError";
import PrintButton from "@/components/PrintButton";
import { sumOf, totalsBy } from "@/lib/daily-pack";
import { extraPercent } from "@/lib/credit";
import { CHECKLIST, dueLabel } from "@/lib/daily-work";
import { dbErrorMessage } from "@/lib/db-error";

export const metadata: Metadata = { title: "Daily pack" };
export const dynamic = "force-dynamic";

const inr = (n: number) => n.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const qty = (n: number) => n.toLocaleString("en-IN", { maximumFractionDigits: 3 });
const dmy = (d: string) => d.slice(0, 10).split("-").reverse().join("-");
const word = (s: string) => s.charAt(0) + s.slice(1).toLowerCase().replace(/_/g, " ");
const MODE: Record<string, string> = { CASH: "Cash", CHEQUE: "Cheque", OTHER: "Other" };
const mode = (m: string) => MODE[m] ?? m;
const MAX = 25;   // longest pending list printed in full

const TH = "border-b border-black py-1 pr-2 text-left font-semibold", TD = "border-b border-gray-200 py-1 pr-2 align-top";
type Col<T> = { head: string; cell: (r: T) => React.ReactNode; num?: boolean; fixed?: boolean; total?: React.ReactNode };

function Section<T>({ title, note, rows, cols, rowKey, empty, max, children }: {
  title: string; note?: string; rows: T[]; cols: Col<T>[]; rowKey: (r: T, i: number) => string; empty?: string; max?: number; children?: React.ReactNode;
}) {
  if (rows.length === 0 && !empty) return null;
  const shown = max ? rows.slice(0, max) : rows;
  const cls = (base: string, c: Col<T>) => `${base} ${c.num ? "text-right tabular-nums whitespace-nowrap" : c.fixed ? "whitespace-nowrap" : ""}`;
  return (
    <section className="mt-5">
      <h2 className="break-after-avoid text-[13px] font-bold">{title}{rows.length > 0 && <span className="font-normal"> ({rows.length})</span>}</h2>
      {note && <p className="text-[11px] text-gray-600">{note}</p>}
      {rows.length === 0 ? <p className="py-1 text-gray-600">{empty}</p> : (
        <table className="mt-1 w-full border-collapse">
          <thead><tr>{cols.map((c) => <th key={c.head} className={cls(TH, c)}>{c.head}</th>)}</tr></thead>
          <tbody>
            {shown.map((r, i) => <tr key={rowKey(r, i)} className="break-inside-avoid">{cols.map((c) => <td key={c.head} className={cls(TD, c)}>{c.cell(r)}</td>)}</tr>)}
            {cols.some((c) => c.total !== undefined) && (
              <tr className="break-inside-avoid font-bold">{cols.map((c) => <td key={c.head} className={cls("border-t border-black py-1 pr-2", c)}>{c.total}</td>)}</tr>
            )}
          </tbody>
        </table>
      )}
      {shown.length < rows.length && <p className="py-1 text-gray-600">and {rows.length - shown.length} more, see the app</p>}
      {children}
    </section>
  );
}
const Split = ({ rows }: { rows: { label: string; count: number; total: number }[] }) =>
  rows.length < 2 ? null : <p className="pt-1 text-[11px]">{rows.map((r) => `${r.label}: ${inr(r.total)} (${r.count})`).join("  ·  ")}</p>;

export default async function DailyPackPage({ searchParams }: { searchParams?: { date?: string } }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  let p: Awaited<ReturnType<typeof getDailyPack>>;
  try { p = await getDailyPack(searchParams?.date); }
  catch (e) { return <div className="p-6"><LoadError title="Daily pack" message={dbErrorMessage(e, "Please try again.")} /></div>; }

  const receipts = p.money.filter((m) => m.type === "RECEIPT"), payments = p.money.filter((m) => m.type === "PAYMENT");
  const good = (rows: typeof p.money) => rows.filter((m) => !m.note);
  const liveOrders = p.orders.filter((o) => o.status !== "CANCELLED");
  const printed = new Date().toLocaleString("en-IN", { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" });
  const headline: [string, string][] = [
    ["Orders taken", inr(sumOf(liveOrders, (o) => o.amount))], ["Net sales with GST", inr(sumOf(p.sales, (d) => d.total))],
    ["Net purchases", inr(sumOf(p.purchases, (d) => d.total))], ["Received", inr(sumOf(good(receipts), (m) => m.amount))],
    ["Paid", inr(sumOf(good(payments), (m) => m.amount))],
  ];
  const waiting = CHECKLIST.map((c) => ({ ...c, n: p.pending.checklist.find((r) => r.item === c.item)?.pending ?? 0 })).filter((c) => c.n > 0);
  const docCols = (rows: typeof p.sales, refHead: string): Col<(typeof p.sales)[number]>[] => [
    { head: "Number", fixed: true, cell: (d) => d.number, total: "Total" }, { head: "Type", cell: (d) => d.type }, { head: "Party", cell: (d) => d.party ?? "Walk-in" },
    { head: refHead, fixed: true, cell: (d) => d.ref ?? "" },
    { head: "Taxable", num: true, cell: (d) => inr(d.taxable), total: inr(sumOf(rows, (d) => d.taxable)) },
    { head: "GST", num: true, cell: (d) => inr(d.gst), total: inr(sumOf(rows, (d) => d.gst)) },
    { head: "Total", num: true, cell: (d) => inr(d.total), total: inr(sumOf(rows, (d) => d.total)) },
  ];
  const moneyCols = (rows: typeof p.money, receipt: boolean): Col<(typeof p.money)[number]>[] => [
    { head: "Number", fixed: true, cell: (m) => m.number, total: "Total" }, ...(receipt ? [{ head: "MR no.", cell: (m: (typeof p.money)[number]) => m.mr_no ?? "" }] : []),
    { head: "Party", cell: (m) => m.party }, { head: "Mode", cell: (m) => mode(m.mode) }, { head: "Cheque / reference", cell: (m) => m.detail },
    { head: "Amount", num: true, cell: (m) => (m.note ? <>{m.note}: <s>{inr(m.amount)}</s></> : inr(m.amount)), total: inr(sumOf(good(rows), (m) => m.amount)) },
  ];

  return (
    <div className="min-h-screen bg-surface-subtle print:bg-white">
      <div className="mx-auto flex max-w-4xl flex-wrap items-center justify-between gap-3 px-4 py-4 print:hidden">
        <Link href="/daily" className="text-sm text-ink-muted hover:text-ink">← Daily Work</Link>
        <form className="flex items-center gap-2" action="/daily/pack">
          <label htmlFor="pack-date" className="text-sm">Day</label>
          <input id="pack-date" name="date" type="date" key={p.date} defaultValue={p.date} max={p.today} required className="form-input text-sm" />
          <button type="submit" className="btn-secondary">Show</button>
        </form>
        <PrintButton />
      </div>

      <article className="mx-auto max-w-4xl overflow-x-auto bg-white p-8 text-[12px] leading-snug text-black shadow print:max-w-none print:overflow-visible print:p-0 print:shadow-none">
        <header className="flex items-end justify-between border-b-2 border-black pb-2">
          <div><h1 className="text-lg font-bold">{p.company}</h1><p>Daily pack for <b>{dmy(p.date)}</b></p></div>
          <p className="text-right text-[11px] text-gray-600">Printed {printed}<br />Amounts in rupees, posted entries only</p>
        </header>
        <dl className="mt-3 grid grid-cols-5 border border-black">
          {headline.map(([k, v]) => <div key={k} className="border-r border-black px-2 py-1.5 last:border-r-0"><dt className="text-[11px]">{k}</dt><dd className="text-[13px] font-bold tabular-nums">{v}</dd></div>)}
        </dl>
        {p.drafts.length > 0 && (
          <div className="mt-3 border border-black p-2">
            <b>Not posted yet, so not counted in this pack</b>
            {p.drafts.map((d) => <p key={d.label}>{d.label} ({d.numbers.length}): {d.numbers.slice(0, 20).join(", ")}{d.numbers.length > 20 && ", …"}</p>)}
          </div>
        )}

        <Section title="Cash, bank and cheques in hand" rows={p.cash} rowKey={(c) => c.code} empty="No cash or bank balance."
          cols={[{ head: "Account", cell: (c) => `${c.code} ${c.name}` }, { head: "Opening", num: true, cell: (c) => inr(c.opening) }, { head: "In", num: true, cell: (c) => inr(c.in) },
            { head: "Out", num: true, cell: (c) => inr(c.out) }, { head: "Closing", num: true, cell: (c) => <b>{inr(c.closing)}</b> }]} />
        <Section title="Sales orders taken" rows={p.orders} rowKey={(o) => o.id} empty="No orders."
          cols={[{ head: "Number", cell: (o) => o.number, total: "Total" }, { head: "Party", cell: (o) => o.party }, { head: "Status", cell: (o) => word(o.status) },
            { head: "Amount", num: true, cell: (o) => (o.status === "CANCELLED" ? <s>{inr(o.amount)}</s> : inr(o.amount)), total: inr(sumOf(liveOrders, (o) => o.amount)) }]} />
        <Section title="Sales" rows={p.sales} rowKey={(d) => d.key} empty="No sales." cols={docCols(p.sales, "Against")}>
          <Split rows={totalsBy(p.sales, (d) => d.type, (d) => d.total)} />
        </Section>
        <Section title="Goods sold" note="Net of goods returned." rows={p.goods} rowKey={(g) => `${g.product}|${g.unit}`}
          cols={[{ head: "Product", cell: (g) => g.product, total: "Total" }, { head: "Quantity", num: true, cell: (g) => `${qty(g.qty)} ${g.unit}` },
            { head: "Taxable value", num: true, cell: (g) => inr(g.taxable), total: inr(sumOf(p.goods, (g) => g.taxable)) }]} />
        <Section title="Goods delivered on challan" note="Out of stock this day, invoiced later. Value at the rate on the challan, without GST." rows={p.challans} rowKey={(c) => c.id} empty="None."
          cols={[{ head: "Paper no.", fixed: true, cell: (c) => c.paper, total: "Total" }, { head: "Entry", fixed: true, cell: (c) => c.number }, { head: "Party", cell: (c) => c.party }, { head: "Goods", cell: (c) => c.goods },
            { head: "Invoice", cell: (c) => c.invoices ?? "not yet" }, { head: "Value", num: true, cell: (c) => inr(c.value), total: inr(sumOf(p.challans, (c) => c.value)) }]} />
        <Section title="Purchases" rows={p.purchases} rowKey={(d) => d.key} empty="No purchases." cols={docCols(p.purchases, "Supplier no.")} />
        <Section title="Money received" rows={receipts} rowKey={(m) => m.id} empty="No receipts." cols={moneyCols(receipts, true)}>
          <Split rows={totalsBy(good(receipts), (m) => mode(m.mode), (m) => m.amount)} />
        </Section>
        <Section title="Money paid" rows={payments} rowKey={(m) => m.id} empty="No payments." cols={moneyCols(payments, false)}>
          <Split rows={totalsBy(good(payments), (m) => mode(m.mode), (m) => m.amount)} />
        </Section>
        <Section title="Sales over the credit limit" note="Invoices of this day that took the customer over the limit." rows={p.excessSales} rowKey={(e) => e.invoice_id}
          cols={[{ head: "Invoice", fixed: true, cell: (e) => e.invoice_number, total: "Total" }, { head: "Party", cell: (e) => e.party_name }, { head: "Posted by", cell: (e) => e.posted_by_name ?? "" },
            { head: "Limit", num: true, cell: (e) => (e.cash_only ? "Cash only" : inr(e.credit_limit)) }, { head: "Owes after it", num: true, cell: (e) => inr(e.dues_after) },
            { head: "Extra credit", num: true, cell: (e) => inr(e.extra_credit), total: inr(sumOf(p.excessSales, (e) => e.extra_credit)) }]} />
        <Section title="Extra credit in use" note="Customers over their credit limit at the end of this day, cheques not cleared included." rows={p.excess} rowKey={(e) => e.party_id}
          cols={[{ head: "Party", cell: (e) => e.party_name, total: "Total" }, { head: "Limit", num: true, cell: (e) => (e.cash_only ? "Cash only" : inr(e.credit_limit)) },
            { head: "Owes", num: true, cell: (e) => inr(e.used), total: inr(sumOf(p.excess, (e) => e.used)) },
            { head: "Extra credit", num: true, cell: (e) => inr(e.over_by), total: inr(sumOf(p.excess, (e) => e.over_by)) },
            { head: "% of limit", num: true, cell: (e) => { const x = extraPercent(e); return x === null ? "" : `${x}%`; } },
            { head: "Since", fixed: true, cell: (e) => `${dmy(e.over_since)} (${e.days_over === 0 ? "this day" : e.days_over === 1 ? "1 day" : `${e.days_over} days`})` }]} />
        <Section title="Other ledger entries" note="Journals, cheque clearing, memo purchases, stock adjustments and similar." rows={p.others} rowKey={(o, i) => `${o.number}-${i}`}
          cols={[{ head: "Voucher", fixed: true, cell: (o) => o.number }, { head: "Particulars", cell: (o) => o.description }, { head: "Amount", num: true, cell: (o) => inr(o.amount) }]} />

        <div className="mt-8 break-before-page border-b-2 border-black pb-1 print:mt-0">
          <h2 className="text-[15px] font-bold">Still to do</h2>
          <p className="text-[11px] text-gray-600">As it stood when this was printed, {printed}.</p>
        </div>
        {waiting.length === 0 ? <p className="mt-3">Nothing is waiting.</p> : (
          <Section title="Summary" rows={waiting} rowKey={(w) => w.item} cols={[{ head: "What", cell: (w) => w.label }, { head: "Waiting", num: true, cell: (w) => w.n }]} />
        )}
        <Section title="Orders past their date" rows={p.pending.orders} max={MAX} rowKey={(o) => o.id}
          cols={[{ head: "Number", cell: (o) => o.order_number }, { head: "Party", cell: (o) => o.customer_name ?? "" }, { head: "Due", cell: (o) => dmy(o.due_date) },
            { head: "Late", cell: (o) => `${o.days_overdue} ${o.days_overdue === 1 ? "day" : "days"}` }, { head: "Remark", cell: (o) => o.last_remark ?? "" }, { head: "Amount", num: true, cell: (o) => inr(Number(o.total_amount)) }]} />
        <Section title="Order tasks" rows={p.pending.tasks} max={MAX} rowKey={(t) => t.id}
          cols={[{ head: "Task", cell: (t) => t.title }, { head: "Order", cell: (t) => t.order_number }, { head: "Party", cell: (t) => t.customer_name ?? "" },
            { head: "Who", cell: (t) => t.assigned_name ?? "Anyone" }, { head: "When", cell: (t) => dueLabel(t.due_date, p.today) }]} />
        <Section title="Cheques to deposit" rows={p.pending.cheques} max={MAX} rowKey={(c) => c.id}
          cols={[{ head: "Cheque", cell: (c) => c.cheque_no }, { head: "Dated", cell: (c) => dmy(c.cheque_date) }, { head: "Party", cell: (c) => c.party_name }, { head: "Bank", cell: (c) => c.bank_name },
            { head: "Amount", num: true, cell: (c) => inr(Number(c.amount)) }]} />
        <Section title="Cash-only customers: invoices to approve" rows={p.pending.credit} max={MAX} rowKey={(c) => c.invoice_id}
          cols={[{ head: "Invoice", cell: (c) => c.invoice_number }, { head: "Party", cell: (c) => c.party_name }, { head: "Amount", num: true, cell: (c) => inr(c.amount) },
            { head: "Over by", num: true, cell: (c) => inr(c.over_by) }]} />
        <Section title="MFMS numbers to record" rows={p.pending.mfms} max={MAX} rowKey={(m) => `${m.id}-${m.stage}`}
          cols={[{ head: "Invoice", cell: (m) => m.invoice_number }, { head: "Date", cell: (m) => dmy(m.invoice_date) }, { head: "Party", cell: (m) => m.customer_name ?? "" },
            { head: "Needed", cell: (m) => (m.stage === "DD" ? "DD number" : "Receipt") }]} />

        <footer className="mt-12 grid break-inside-avoid grid-cols-2 gap-16 text-center"><p className="border-t border-black pt-1">Prepared by</p><p className="border-t border-black pt-1">Checked by</p></footer>
      </article>
    </div>
  );
}
