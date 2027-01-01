"use server";

// Everything on the daily printed pack. Read-only: it reuses the reports behind the GST, ledger and Daily Work screens.
import { createClient } from "@/lib/supabase/server";
import { dayBefore, goodsSold, packDate, saleDocs, type PackDoc, type PackGoods } from "@/lib/daily-pack";
import { istToday } from "@/lib/daily-work";
import { paperNo } from "@/lib/sale-challans";
import { getUserContext } from "./context";
import { getChequeDiary, type ChequeRow } from "./cheques";
import { getCreditExcess, getCreditExcessSales, getCreditHolds, type CreditHold } from "./credit";
import type { CreditExcess, CreditExcessSale } from "@/lib/credit";
import { getDailyChecklist, getMfmsPending, getOrdersDue, getSalesExport, type ChecklistRow, type MfmsPending, type OrderDue } from "./daily-work";
import { getOrderTasks, type OrderTask } from "./order-tasks";

export type PackMoney = { id: string; number: string; mr_no: string | null; type: "RECEIPT" | "PAYMENT"; party: string; mode: string; detail: string; note: string | null; amount: number };
export type PackCash = { code: string; name: string; opening: number; in: number; out: number; closing: number };
export type DailyPack = {
  date: string; today: string; company: string;
  orders: { id: string; number: string; party: string; status: string; amount: number }[];
  /** goods that left on a challan this day; their invoice comes later */ challans: { id: string; paper: string; number: string; party: string; goods: string; value: number; invoices: string | null }[];
  sales: PackDoc[]; goods: PackGoods[]; purchases: PackDoc[]; money: PackMoney[]; cash: PackCash[];
  others: { number: string; description: string; amount: number }[];
  drafts: { label: string; numbers: string[] }[];
  /** customers over their limit at the end of the day, and the day's invoices that went over */
  excess: CreditExcess[]; excessSales: CreditExcessSale[];
  pending: { checklist: ChecklistRow[]; orders: OrderDue[]; tasks: OrderTask[]; cheques: ChequeRow[]; credit: CreditHold[]; mfms: MfmsPending[] };
};

const PAGE = 1000;   // the API returns at most 1000 rows a call
type Reply = { data: unknown; error: { message: string } | null };
/** Every row of a query, page by page. */
async function all<T>(what: string, page: (from: number, to: number) => PromiseLike<Reply>): Promise<T[]> {
  const rows: T[] = [];
  for (let at = 0; ; at += PAGE) {
    const { data, error } = await page(at, at + PAGE - 1);
    if (error) throw new Error(`${what}: ${error.message}`);
    const got = (data ?? []) as T[];
    rows.push(...got);
    if (got.length < PAGE) return rows;
  }
}
type Named = { name: string; display_name: string | null } | null;
const nameOf = (p: Named, other?: string | null) => p?.display_name ?? p?.name ?? other ?? "No name";
const PURCHASE_LABEL: Record<string, string> = { DEBIT_NOTE: "Debit note", SUPPLIER_CREDIT_NOTE: "Supplier credit note" };

export async function getDailyPack(wanted?: string): Promise<DailyPack> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const today = istToday(), date = packDate(wanted, today);
  const T = ctx.tenantId, O = ctx.organisationId;
  const drafts = (table: string, no: string, day: string) => all<Record<string, string>>(`Drafts (${table})`, (a, b) =>
    supabase.from(table).select(`id, ${no}`).eq("tenant_id", T).eq("organisation_id", O).in("status", table === "farmer_sales" ? ["DRAFT", "POS_PENDING", "POS_RECORDED"] : ["DRAFT"]).eq(day, date).order(no).order("id").range(a, b));

  const [org, orders, lines, types, purchases, money, accounts, closing, opening, moves, book, dSales, dFarmer, dPurchases, dMoney,
         checklist, due, tasks, cheques, credit, mfms, excess, excessSales, challans, challanLines, dChallans] = await Promise.all([
    supabase.from("organisations").select("legal_name, trade_name").eq("id", O).maybeSingle(),
    all<{ id: string; order_number: string; status: string; total_amount: number; customer_name: string | null; parties: Named }>("Orders", (a, b) =>
      supabase.from("sales_orders").select("id, order_number, status, total_amount, customer_name, parties!sales_orders_customer_id_fkey(name, display_name)")
        .eq("tenant_id", T).eq("organisation_id", O).eq("is_active", true).eq("order_date", date).order("order_number").order("id").range(a, b)),
    getSalesExport(date, date),
    all<{ invoice_number: string; sale_type: string }>("Sale types", (a, b) =>
      supabase.from("sales_invoices").select("invoice_number, sale_type").eq("tenant_id", T).eq("organisation_id", O).eq("status", "POSTED")
        .eq("invoice_date", date).order("id").range(a, b)),
    all<{ id: string; invoice_number: string; supplier_invoice_no: string | null; supplier_name: string | null; doc_type: string;
          taxable_amount: number; total_gst_amount: number; total_payable: number }>("Purchases", (a, b) =>
      supabase.from("vw_gst_purchase_register").select("id, invoice_number, supplier_invoice_no, supplier_name, doc_type, taxable_amount, total_gst_amount, total_payable")
        .eq("organisation_id", O).eq("status", "POSTED").eq("invoice_date", date).order("invoice_number").order("id").range(a, b)),
    all<{ id: string; receipt_no: string; mr_no: string | null; receipt_type: "RECEIPT" | "PAYMENT"; payment_mode: string; amount: number; cheque_no: string | null;
          bank_name: string | null; utr_no: string | null; party: Named; cheque: { status: string } | { status: string }[] | null }>("Receipts", (a, b) =>
      supabase.from("payment_receipts").select("id, receipt_no, mr_no, receipt_type, payment_mode, amount, cheque_no, bank_name, utr_no, " +
          "party:parties(name, display_name), cheque:cheque_diary(status)")
        .eq("tenant_id", T).eq("organisation_id", O).eq("status", "POSTED").eq("receipt_date", date).order("receipt_no").order("id").range(a, b)),
    all<{ id: string; account_code: string; account_name: string }>("Cash and bank accounts", (a, b) =>
      supabase.from("chart_of_accounts").select("id, account_code, account_name").eq("tenant_id", T).eq("is_active", true)
        .or("control_type.in.(CASH,BANK),account_code.in.(1001,1002,1003)").order("account_code").order("id").range(a, b)),
    all<{ account_id: string; balance: number }>("Balances", (a, b) => supabase.rpc("rpt_account_balances", { p_as_of: date }).range(a, b)),
    all<{ account_id: string; balance: number }>("Balances", (a, b) => supabase.rpc("rpt_account_balances", { p_as_of: dayBefore(date) }).range(a, b)),
    all<{ account_id: string; debit_amount: number; credit_amount: number }>("Cash and bank entries", (a, b) =>
      supabase.from("journal_voucher_lines")
        .select("id, account_id, debit_amount, credit_amount, chart_of_accounts!inner(control_type, account_code), journal_vouchers!inner(voucher_date, status)")
        .eq("tenant_id", T).eq("journal_vouchers.voucher_date", date).eq("journal_vouchers.status", "POSTED")
        .or("control_type.in.(CASH,BANK),account_code.in.(1001,1002,1003)", { referencedTable: "chart_of_accounts" }).order("id").range(a, b)),
    all<{ ref_no: string; description: string | null; debit_amount: number }>("Day book", (a, b) =>
      supabase.from("vw_day_book").select("ref_no, description, debit_amount, voucher_id").eq("organisation_id", O).eq("txn_date", date)
        .in("doc_type", ["JOURNAL", "SYSTEM"]).order("ref_no").order("voucher_id").range(a, b)),
    drafts("sales_invoices", "invoice_number", "invoice_date"), drafts("farmer_sales", "sale_number", "sale_date"),
    drafts("purchase_invoices", "invoice_number", "invoice_date"), drafts("payment_receipts", "receipt_no", "receipt_date"),
    getDailyChecklist(), getOrdersDue(), getOrderTasks(), getChequeDiary(), getCreditHolds(), getMfmsPending(), getCreditExcess(date), getCreditExcessSales(date, date),
    all<{ id: string; challan_no: string; book_no: string | null; manual_no: string; party_name: string; invoices: string | null }>("Challans", (a, b) =>
      supabase.from("vw_sale_challans").select("id, challan_no, book_no, manual_no, party_name, invoices").eq("organisation_id", O).eq("status", "POSTED").eq("challan_date", date).order("challan_no").order("id").range(a, b)),
    all<{ challan_id: string; qty: number; unit_of_measure: string; unit_rate: number }>("Challan items", (a, b) =>
      supabase.from("sale_challan_lines").select("id, challan_id, qty, unit_of_measure, unit_rate, products(name), sale_challans!inner(challan_date, status, organisation_id)")
        .eq("sale_challans.organisation_id", O).eq("sale_challans.status", "POSTED").eq("sale_challans.challan_date", date).order("challan_id").order("line_no").range(a, b)),
    drafts("sale_challans", "challan_no", "challan_date"),
  ]);
  if (org.error) throw new Error(org.error.message);

  const bal = (rows: { account_id: string; balance: number }[]) => new Map(rows.map((r) => [r.account_id, Number(r.balance)]));
  const open = bal(opening), close = bal(closing);
  const cash = accounts.map((a) => {
    const mine = moves.filter((m) => m.account_id === a.id);
    const sum = (k: "debit_amount" | "credit_amount") => Math.round(mine.reduce((t, m) => t + Number(m[k]), 0) * 100) / 100;
    return { code: a.account_code, name: a.account_name, opening: open.get(a.id) ?? 0, in: sum("debit_amount"), out: sum("credit_amount"), closing: close.get(a.id) ?? 0 };
  }).filter((c) => c.opening || c.in || c.out || c.closing);

  return {
    date, today, company: org.data?.trade_name || org.data?.legal_name || "",
    orders: orders.map((o) => ({ id: o.id, number: o.order_number, party: nameOf(o.parties, o.customer_name), status: o.status, amount: Number(o.total_amount) })),
    sales: saleDocs(lines, new Map(types.map((t) => [t.invoice_number, t.sale_type]))),
    challans: challans.map((c) => { const mine = challanLines.filter((l) => l.challan_id === c.id);
      return { id: c.id, paper: paperNo(c), number: c.challan_no, party: c.party_name, invoices: c.invoices, value: Math.round(mine.reduce((t, l) => t + Number(l.qty) * Number(l.unit_rate), 0) * 100) / 100,
        goods: mine.map((l) => `${Number(l.qty)} ${l.unit_of_measure} ${(l as unknown as { products: { name: string } | null }).products?.name ?? ""}`).join(", ") }; }),
    goods: goodsSold(lines),
    purchases: purchases.map((p) => ({ key: `${p.doc_type}|${p.id}`, type: PURCHASE_LABEL[p.doc_type] ?? "Purchase invoice", number: p.invoice_number, ref: p.supplier_invoice_no,
      party: p.supplier_name, taxable: Number(p.taxable_amount), gst: Number(p.total_gst_amount), total: Number(p.total_payable) })),
    money: money.map((m) => {
      const c = (Array.isArray(m.cheque) ? m.cheque[0] : m.cheque)?.status;
      return { id: m.id, number: m.receipt_no, mr_no: m.mr_no, type: m.receipt_type, party: nameOf(m.party, "Payer not known yet"), mode: m.payment_mode,
        detail: [m.cheque_no, m.bank_name, m.utr_no].filter(Boolean).join(", "), amount: Number(m.amount),
        note: c === "BOUNCED" ? "Bounced" : c === "GIVEN_BACK" ? "Given back" : null };
    }),
    cash, excess, excessSales,
    others: book.map((b) => ({ number: b.ref_no, description: b.description ?? "", amount: Number(b.debit_amount) })),
    drafts: [
      { label: "Challans", numbers: dChallans.map((d) => d.challan_no) },
      { label: "Sales invoices", numbers: dSales.map((d) => d.invoice_number) }, { label: "Farmer sales", numbers: dFarmer.map((d) => d.sale_number) },
      { label: "Purchase invoices", numbers: dPurchases.map((d) => d.invoice_number) }, { label: "Receipts and payments", numbers: dMoney.map((d) => d.receipt_no) },
    ].filter((d) => d.numbers.length),
    pending: {
      checklist, orders: due.filter((o) => o.days_overdue > 0), tasks: tasks.filter((t) => t.status === "OPEN"),
      cheques: cheques.filter((c) => c.status === "RECEIVED" && c.cheque_date <= today), credit, mfms,
    },
  };
}
