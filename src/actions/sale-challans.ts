"use server";

// Goods delivered on a handwritten challan, invoiced later (migration 088). Every change goes through a database function.
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { amendEntry, type EditOf } from "@/lib/entries-server";
import type { BookGap, ChallanLine, ChallanReturn, OpenChallan, SaleChallan } from "@/lib/sale-challans";
import { getUserContext } from "./context";

type Result<T = unknown> = ({ success: true } & T) | { success: false; error: string };
const fail = (err: unknown, fallback: string) => ({ success: false as const, error: dbErrorMessage(err, fallback) });
const refresh = () => ["/sales/challans", "/sales/invoices", "/sales/orders", "/inventory/batches", "/inventory/ledger", "/daily"].forEach((p) => revalidatePath(p));
const isId = (v: unknown) => z.string().uuid().safeParse(v).success;

const PAGE = 1000;   // the API returns at most 1000 rows a call
type Reply = { data: unknown; error: { message: string } | null };
/** Every row, page by page: a pending challan must never drop off the list because there are many. */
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
const LINE = "id, challan_id, line_no, so_line_id, product_id, product_name, category, batch_id, batch_number, expiry_date, qty, unit_of_measure, unit_rate, remarks, billed_qty, returned_qty, pending_qty, pending_value, invoices";
const toLine = (l: ChallanLine): ChallanLine => ({ ...l, qty: Number(l.qty), unit_rate: Number(l.unit_rate), billed_qty: Number(l.billed_qty), returned_qty: Number(l.returned_qty),
  pending_qty: Number(l.pending_qty), pending_value: Number(l.pending_value) });
const toChallan = (c: SaleChallan): SaleChallan => ({ ...c, qty: Number(c.qty ?? 0), billed_qty: Number(c.billed_qty ?? 0), returned_qty: Number(c.returned_qty ?? 0),
  pending_qty: Number(c.pending_qty ?? 0), pending_value: Number(c.pending_value ?? 0) });

/** Every challan with goods still to be invoiced, oldest first, with those goods. */
export async function getOpenChallans(): Promise<OpenChallan[]> {
  const supabase = createClient(), ctx = await getUserContext();
  const [heads, lines, drafts] = await Promise.all([
    all<SaleChallan>("Challans", (a, b) => supabase.from("vw_sale_challans").select("*").eq("organisation_id", ctx.organisationId).eq("status", "POSTED").gt("pending_qty", 0)
      .order("challan_date").order("challan_no").range(a, b)),
    all<ChallanLine>("Challan items", (a, b) => supabase.from("vw_sale_challan_lines").select(LINE).eq("organisation_id", ctx.organisationId).gt("pending_qty", 0)
      .order("challan_id").order("line_no").range(a, b)),
    all<{ sale_challan_lines: { challan_id: string }; sales_invoices: { invoice_number: string } }>("Draft invoices", (a, b) => supabase.from("sales_invoice_lines")
      .select("id, sale_challan_lines!inner(challan_id), sales_invoices!inner(invoice_number, status, organisation_id)").not("challan_line_id", "is", null)
      .eq("sales_invoices.status", "DRAFT").eq("sales_invoices.organisation_id", ctx.organisationId).order("id").range(a, b)),
  ]);
  const byChallan = new Map<string, ChallanLine[]>();
  for (const l of lines) byChallan.set(l.challan_id, [...(byChallan.get(l.challan_id) ?? []), toLine(l)]);
  const draftOf = new Map<string, string[]>();
  for (const d of drafts) {
    const id = d.sale_challan_lines.challan_id, had = draftOf.get(id) ?? [];
    if (!had.includes(d.sales_invoices.invoice_number)) draftOf.set(id, [...had, d.sales_invoices.invoice_number]);
  }
  return heads.map((h) => ({ ...toChallan(h), lines: byChallan.get(h.id) ?? [], draft_invoices: draftOf.get(h.id)?.join(", ") ?? null }));
}

/** Drafts (all of them) and the latest 500 challans whatever their state. */
export async function getSaleChallans(): Promise<{ drafts: SaleChallan[]; latest: SaleChallan[] }> {
  const supabase = createClient(), ctx = await getUserContext();
  const [drafts, latest] = await Promise.all([
    all<SaleChallan>("Draft challans", (a, b) => supabase.from("vw_sale_challans").select("*").eq("organisation_id", ctx.organisationId).eq("status", "DRAFT").order("challan_date").order("challan_no").range(a, b)),
    supabase.from("vw_sale_challans").select("*").eq("organisation_id", ctx.organisationId).neq("status", "DRAFT").order("challan_date", { ascending: false }).order("challan_no", { ascending: false }).limit(500),
  ]);
  if (latest.error) throw new Error(`Challans: ${latest.error.message}`);
  return { drafts: drafts.map(toChallan), latest: ((latest.data ?? []) as SaleChallan[]).map(toChallan) };
}

/** Items and returns of one challan, for the opened row. */
export async function loadSaleChallan(id: string): Promise<{ lines: ChallanLine[]; returns: ChallanReturn[] } | null> {
  if (!isId(id)) return null;
  const supabase = createClient();
  await getUserContext();
  const [l, r] = await Promise.all([
    supabase.from("vw_sale_challan_lines").select(LINE).eq("challan_id", id).order("line_no"),
    supabase.from("sale_challan_returns").select("id, challan_line_id, return_date, qty, reason, cancelled_at, cancel_reason, locations(name)").eq("challan_id", id).order("created_at"),
  ]);
  if (l.error || r.error) { console.error("[sale-challans]", l.error?.message ?? r.error?.message); return null; }
  return {
    lines: ((l.data ?? []) as unknown as ChallanLine[]).map(toLine),
    returns: (r.data ?? []).map((x) => ({ id: x.id, challan_line_id: x.challan_line_id, return_date: x.return_date, qty: Number(x.qty), reason: x.reason, cancelled_at: x.cancelled_at,
      cancel_reason: x.cancel_reason, location: (x.locations as unknown as { name: string } | null)?.name ?? "" })),
  };
}

/** Numbers of the paper books that were never entered, and the days allowed until the invoice. */
export async function getChallanControls(): Promise<{ gaps: BookGap[]; days: number }> {
  const supabase = createClient(), ctx = await getUserContext();
  const [g, d] = await Promise.all([supabase.rpc("rpt_challan_book_gaps"), supabase.rpc("challan_invoice_days", { p_org: ctx.organisationId })]);
  const err = g.error ?? d.error;
  if (err) throw new Error(`Challan numbers: ${err.message}`);
  return { gaps: (g.data ?? []) as BookGap[], days: Number(d.data ?? 3) };
}

const text = (max: number) => z.string().trim().max(max).optional().or(z.literal(""));
const ChallanSchema = z.object({
  challan_date:     z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter the delivery date"),
  book_no:          text(20),
  manual_no:        z.string().trim().min(1, "Enter the number written on the paper challan").max(30),
  party_id:         z.string().uuid("Choose the party"),
  from_location:    z.string().uuid("Choose where the goods left from"),
  so_id:            z.string().uuid().optional().or(z.literal("")),
  delivery_address: text(500), vehicle_number: text(20), driver_name: text(100), eway_bill_number: text(20), received_by: text(100), narration: text(1000),
  lines: z.array(z.object({
    id:              z.string().uuid().nullish(),
    so_line_id:      z.string().uuid().optional().or(z.literal("")),
    product_id:      z.string().uuid("Choose the product of every item"),
    batch_id:        z.string().uuid().optional().or(z.literal("")),
    qty:             z.number({ invalid_type_error: "Enter the quantity of every item" }).positive("Enter the quantity of every item"),
    unit_of_measure: z.string().trim().min(1).max(20),
    unit_rate:       z.number({ invalid_type_error: "Check the rates" }).min(0, "A rate cannot be negative"),
    remarks:         text(200),
  })).min(1, "Add at least one item").max(200),
});
export type SaleChallanInput = z.input<typeof ChallanSchema>;

/** post = the goods leave the stock at once. With `edit` the challan of that id is corrected instead. */
export async function saveSaleChallan(input: SaleChallanInput, post: boolean, edit?: EditOf): Promise<Result<{ id: string; number: string }>> {
  const p = ChallanSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the challan" };
  const { lines, ...h } = p.data;
  const header = Object.fromEntries(Object.entries(h).map(([k, v]) => [k, v || null]));
  const items = lines.map((l) => ({ ...l, id: l.id ?? null, so_line_id: l.so_line_id || null, batch_id: l.batch_id || null, remarks: l.remarks || null }));
  try {
    await getUserContext();
    if (edit) {
      const r = await amendEntry("sale_challans", edit, header, items);
      refresh();
      return { success: true, id: edit.id, number: r.number };
    }
    const { data, error } = await createClient().rpc("save_sale_challan", { p_header: header, p_lines: items, p_post: post });
    if (error) throw new Error(error.message);
    refresh();
    return { success: true, ...(data as { id: string; number: string }) };
  } catch (err) { return fail(err, "Could not save the challan."); }
}

async function call(fn: string, args: Record<string, unknown>, fallback: string): Promise<Result> {
  try {
    await getUserContext();
    const { error } = await createClient().rpc(fn, args);
    if (error) throw new Error(error.message);
    refresh();
    return { success: true };
  } catch (err) { return fail(err, fallback); }
}

/** Draft -> the goods leave the stock on the delivery date. */
export async function postSaleChallan(id: string): Promise<Result> {
  return isId(id) ? call("post_sale_challan", { p_id: id }, "Could not take the goods out of stock.") : { success: false, error: "Challan not found" };
}
/** Admins: lets goods go that are on hold or blocked (licence, cash-only customer). Follow with postSaleChallan. */
export async function approveSaleChallan(id: string, reason: string, approvalRef?: string): Promise<Result> {
  return isId(id) ? call("approve_sale_challan", { p_id: id, p_reason: reason, p_ref: approvalRef?.trim() || null }, "Could not record the approval.") : { success: false, error: "Challan not found" };
}

const ReturnSchema = z.object({
  challan_id:  z.string().uuid(),
  return_date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter the date the goods came back"),
  location_id: z.string().uuid("Choose where the goods were put"),
  reason:      z.string().trim().min(5, "Write why the goods came back (at least 5 letters)").max(300),
  lines:       z.array(z.object({ line_id: z.string().uuid(), qty: z.number({ invalid_type_error: "Check the quantities" }).positive("Check the quantities") })).min(1, "Enter the quantity that came back"),
});
/** Goods that came back before they were invoiced. (Invoiced goods: Sales Returns.) */
export async function returnChallanGoods(input: z.input<typeof ReturnSchema>): Promise<Result> {
  const p = ReturnSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the return" };
  const r = p.data;
  return call("return_challan_goods", { p_challan: r.challan_id, p_date: r.return_date, p_location: r.location_id, p_reason: r.reason, p_lines: r.lines }, "Could not record the return.");
}
export async function cancelChallanReturn(id: string, reason: string): Promise<Result> {
  return isId(id) ? call("cancel_challan_return", { p_id: id, p_reason: reason }, "Could not cancel the return.") : { success: false, error: "Return not found" };
}
/** Admins. Only a reminder: a late challan can still be invoiced. */
export async function setChallanInvoiceDays(days: number): Promise<Result> {
  if (!Number.isInteger(days)) return { success: false, error: "Give a whole number of days" };
  return call("set_challan_invoice_days", { p_days: days }, "Could not save the setting.");
}
