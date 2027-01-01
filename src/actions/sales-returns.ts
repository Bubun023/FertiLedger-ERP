"use server";
// Phase D (migration 061): sales return requests and controlled re-invoicing.
// Return Request -> Compliance check -> Goods check -> Admin approval -> Credit Note -> Fresh Invoice.
// Every state change is a SECURITY DEFINER function; posting the credit note / fresh invoice
// goes through the normal post_credit_note / post_sales_invoice, which enforce the gate.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { amendEntry, type EditOf } from "@/lib/entries-server";
import { computeLine, sumLines, round2 } from "@/lib/gst";
import { createSalesInvoice } from "./sales-invoices";
import { istToday as today } from "@/lib/daily-work";
import { readPage } from "@/lib/read-page";
import { returnFilters, returnShow, type ReturnFilters, type ReturnList } from "@/lib/sales-list";
import type { RawFilters } from "@/lib/voucher-list";
import { ACTUAL_STATUSES, GOODS_BACK_STATUSES, IFMS_STATUSES, RETURN_REASONS, remainingToReinvoice } from "@/lib/sales-returns";

const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Pick a date");
type Result<T = object> = ({ success: true } & T) | { success: false; error: string };
const fail = (e: unknown, fallback: string) => ({ success: false as const, error: e instanceof Error ? e.message : fallback });

const GOODS_BACK = new Set(GOODS_BACK_STATUSES);

function revalidate() {
  revalidatePath("/sales/returns");
  revalidatePath("/sales/credit-notes");
  revalidatePath("/sales/invoices");
}

// ─── Register ─────────────────────────────────────────────────
export interface ReturnRegisterRow {
  request_id: string; request_no: string; request_date: string; status: string;
  reason_code: string; reason_detail: string; party_letter_ref: string; actual_status: string | null;
  compliance_status: string; custody_status: string; ifms_status: string | null; ifms_correction_ref: string | null;
  buyer_itc_claimed: boolean; itc_declaration_ref: string | null; approval_authority: string | null; approved_at: string | null;
  original_invoice_id: string; original_invoice_no: string; original_invoice_date: string;
  customer_id: string | null; customer_name: string | null;
  requested_qty: number | null; verified_qty: number | null; sold_by_buyer_qty: number | null;
  credit_note_id: string | null; credit_note_number: string | null; credit_note_date: string | null;
  credit_amount: number | null; credit_note_status: string | null;
  fresh_invoices: string | null; same_buyer_reinvoices: number; party_returns_12m: number; days_after_invoice: number;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
}

/** One page; filters as in the address of the list. Without any: what needs action. */
export async function getReturnRegister(params: RawFilters = {}): Promise<ReturnList> {
  await getUserContext();
  const f = returnFilters(params);
  const list = await readPage<{ filters: Omit<ReturnFilters, "show"> & { show: string } } & Omit<ReturnList, "filters">>("rpt_return_requests", { ...f, show: returnShow(f) });
  return { ...list, filters: { ...f, page: list.filters.page } };
}

/** Everything that matches the filters, for the CSV file. */
export async function getReturnExport(f: ReturnFilters): Promise<{ rows: ReturnRegisterRow[] } | { error: string }> {
  try {
    await getUserContext();
    const safe = returnFilters({ ...f, page: "1" }), { status, q, from, to } = safe, show = returnShow(safe);
    const { data, error } = await createClient().rpc("rpt_return_requests", { p_status: status === "ALL" ? null : status, p_show: show === "ALL" ? null : show,
      p_q: q || null, p_from: from || null, p_to: to || null, p_page: 1, p_size: 20000 });
    if (error) throw new Error(error.message);
    return { rows: data.rows as ReturnRegisterRow[] };
  } catch (e) { return { error: e instanceof Error ? e.message : "Could not load the returns." }; }
}

export interface ReturnRequestLine {
  id: string; original_line_id: string; product_id: string; batch_id: string | null;
  invoiced_qty: number; previously_returned_qty: number; requested_qty: number; sold_by_buyer_qty: number; verified_qty: number | null;
  products: { name: string; unit_of_measure: string } | null; batch_register: { batch_number: string } | null;
}
export interface ReturnRequestDetail {
  id: string; request_no: string; status: string; goods_delivered: boolean; goods_marketable: boolean; buyer_itc_claimed: boolean;
  current_location_note: string | null; subsidy_pos_status: string | null; reason_detail: string;
  compliance_note: string | null; custody_note: string | null; approval_note: string | null; rejection_note: string | null;
  return_location_id: string | null; actual_status: string | null;
  lines: ReturnRequestLine[];
}

export async function getReturnRequestDetail(requestId: string): Promise<ReturnRequestDetail | null> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("sales_return_requests")
    .select("id,request_no,status,goods_delivered,goods_marketable,buyer_itc_claimed,current_location_note,subsidy_pos_status,reason_detail,compliance_note,custody_note,approval_note,rejection_note,return_location_id,actual_status")
    .eq("id", requestId).eq("tenant_id", ctx.tenantId).maybeSingle();
  if (error) throw new Error(`Return request error: ${error.message}`);
  if (!data) return null;
  const { data: lines, error: lErr } = await supabase.from("sales_return_request_lines")
    .select("id,original_line_id,product_id,batch_id,invoiced_qty,previously_returned_qty,requested_qty,sold_by_buyer_qty,verified_qty,products(name,unit_of_measure),batch_register(batch_number)")
    .eq("request_id", requestId).order("id");
  if (lErr) throw new Error(`Return lines error: ${lErr.message}`);
  return { ...(data as Omit<ReturnRequestDetail, "lines">), lines: (lines ?? []) as unknown as ReturnRequestLine[] };
}

// ─── Picking the invoice to return ────────────────────────────
export interface ReturnableInvoice { id: string; invoice_number: string; invoice_date: string; customer_name: string | null }

/** Posted invoices for a picker: the latest 100, or the latest 100 that match the search (all invoices are searched: migration 094). */
export async function getReturnableInvoices(search = ""): Promise<ReturnableInvoice[]> {
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_sales_invoices", { p_status: "POSTED", p_q: search.trim().slice(0, 100) || null, p_size: 100 });
  if (error) throw new Error(`Invoices error: ${error.message}`);
  return (data.rows as { id: string; invoice_number: string; invoice_date: string; customer: string | null }[])
    .map((r) => ({ id: r.id, invoice_number: r.invoice_number, invoice_date: r.invoice_date, customer_name: r.customer }));
}

export interface ReturnableLine {
  id: string; line_no: number; product_name: string; batch_number: string | null; unit_of_measure: string;
  qty: number; credited: number; on_open_requests: number; open: number; unit_price: number;
  product_id: string; hsn_code: string; batch_id: string | null; gst_rate: number;
}

/** `exceptRequest`: the request being corrected does not stand in its own way. */
export async function getReturnableLines(invoiceId: string, exceptRequest?: string): Promise<ReturnableLine[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data: lines, error } = await supabase.from("sales_invoice_lines")
    .select("id,line_no,qty,unit_price,unit_of_measure,batch_number,product_id,hsn_code,batch_id,gst_rate,products(name),batch_register(batch_number)")
    .eq("invoice_id", invoiceId).eq("tenant_id", ctx.tenantId).order("line_no");
  if (error) throw new Error(`Invoice lines error: ${error.message}`);
  const ids = (lines ?? []).map((l) => l.id as string);
  if (ids.length === 0) return [];
  const [cn, rq] = await Promise.all([
    supabase.from("credit_note_lines").select("original_line_id,return_qty,credit_notes!inner(status)")
      .in("original_line_id", ids).eq("credit_notes.status", "POSTED"),
    supabase.from("sales_return_request_lines").select("request_id,original_line_id,requested_qty,verified_qty,sales_return_requests!inner(status)")
      .in("original_line_id", ids).in("sales_return_requests.status", ["SUBMITTED", "APPROVED"]),
  ]);
  if (cn.error) throw new Error(`Credit notes error: ${cn.error.message}`);
  if (rq.error) throw new Error(`Return requests error: ${rq.error.message}`);
  const credited = new Map<string, number>();
  for (const r of cn.data ?? []) credited.set(r.original_line_id as string, (credited.get(r.original_line_id as string) ?? 0) + Number(r.return_qty));
  const pending = new Map<string, number>();
  for (const r of (rq.data ?? []).filter((x) => x.request_id !== exceptRequest)) pending.set(r.original_line_id as string,
    (pending.get(r.original_line_id as string) ?? 0) + Number(r.verified_qty ?? r.requested_qty));
  type Row = { id: string; line_no: number; qty: number; unit_price: number; unit_of_measure: string; batch_number: string | null;
               product_id: string; hsn_code: string | null; batch_id: string | null; gst_rate: number | null;
               products: { name: string } | null; batch_register: { batch_number: string } | null };
  return ((lines ?? []) as unknown as Row[]).map((l) => {
    const c = credited.get(l.id) ?? 0, p = pending.get(l.id) ?? 0;
    return { id: l.id, line_no: l.line_no, product_name: l.products?.name ?? "—",
             batch_number: l.batch_register?.batch_number ?? l.batch_number, unit_of_measure: l.unit_of_measure,
             qty: Number(l.qty), credited: c, on_open_requests: p, open: Math.max(0, Number(l.qty) - c - p), unit_price: Number(l.unit_price),
             product_id: l.product_id, hsn_code: l.hsn_code ?? "", batch_id: l.batch_id, gst_rate: Number(l.gst_rate ?? 0) };
  });
}

// ─── 1. Request ───────────────────────────────────────────────
const RequestSchema = z.object({
  invoiceId: z.string().uuid("Choose the invoice"),
  requestDate: isoDate,
  reasonCode: z.enum(RETURN_REASONS, { errorMap: () => ({ message: "Choose the reason for the return" }) }),
  reasonDetail: z.string().trim().min(10, "Describe the reason in at least 10 characters").max(1000),
  partyLetterRef: z.string().trim().min(1, "Give the reference of the party's request letter").max(100),
  goodsDelivered: z.boolean(),
  goodsMarketable: z.boolean(),
  buyerItcClaimed: z.boolean(),
  currentLocationNote: z.string().trim().max(500).optional(),
  subsidyPosStatus: z.string().trim().max(200).optional(),
  lines: z.array(z.object({
    originalLineId: z.string().uuid(),
    requestedQty: z.number().positive("Each return line needs a quantity above zero"),
    soldByBuyerQty: z.number().min(0, "Quantity sold cannot be negative").default(0),
  })).min(1, "Choose at least one invoice line to return"),
});

export async function createReturnRequest(input: z.input<typeof RequestSchema>): Promise<Result<{ requestNo: string; requestId: string }>> {
  try {
    const p = RequestSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the return details" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const v = p.data;
    const { data, error } = await supabase.rpc("create_return_request", {
      p_invoice_id: v.invoiceId,
      p_header: {
        request_date: v.requestDate, reason_code: v.reasonCode, reason_detail: v.reasonDetail, party_letter_ref: v.partyLetterRef,
        goods_delivered: v.goodsDelivered, goods_marketable: v.goodsMarketable, buyer_itc_claimed: v.buyerItcClaimed,
        current_location_note: v.currentLocationNote ?? null, subsidy_pos_status: v.subsidyPosStatus ?? null,
      },
      p_lines: v.lines.map((l) => ({ original_line_id: l.originalLineId, requested_qty: l.requestedQty, sold_by_buyer_qty: l.soldByBuyerQty })),
    });
    if (error) throw new Error(error.message);
    const rq = data as { id: string; request_no: string };
    await writeAuditLog({ ctx, action: "INSERT", tableName: "sales_return_requests", recordId: rq.id,
      newValues: { request_no: rq.request_no, invoice_id: v.invoiceId, reason: v.reasonCode, party_letter_ref: v.partyLetterRef } });
    revalidate();
    return { success: true, requestNo: rq.request_no, requestId: rq.id };
  } catch (e) { return fail(e, "Could not record the return request."); }
}

const CorrectSchema = RequestSchema.omit({ invoiceId: true }).extend({
  lines: z.array(RequestSchema.shape.lines.element.extend({ id: z.string().uuid().optional() })).min(1, "A return needs at least one item: cancel the request if nothing comes back"),
  redoChecks: z.boolean().optional(),
});

/** Corrects a request under its number. Other goods, quantities or answers = both checks and the approval are done again (the database decides). */
export async function correctReturnRequest(input: z.input<typeof CorrectSchema>, edit: EditOf): Promise<Result<{ requestNo: string }>> {
  try {
    const p = CorrectSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the return details" };
    const v = p.data;
    const r = await amendEntry("sales_return_requests", edit, {
      request_date: v.requestDate, reason_code: v.reasonCode, reason_detail: v.reasonDetail, party_letter_ref: v.partyLetterRef,
      goods_delivered: v.goodsDelivered, goods_marketable: v.goodsMarketable, buyer_itc_claimed: v.buyerItcClaimed,
      current_location_note: v.currentLocationNote || null, subsidy_pos_status: v.subsidyPosStatus || null, ...(v.redoChecks ? { redo_checks: true } : {}),
    }, v.lines.map((l) => ({ id: l.id ?? null, original_line_id: l.originalLineId, requested_qty: l.requestedQty, sold_by_buyer_qty: l.soldByBuyerQty })));
    revalidate();
    return { success: true, requestNo: r.number };
  } catch (e) { return fail(e, "Could not correct the return request."); }
}

// ─── 2. Compliance check ──────────────────────────────────────
const ComplianceSchema = z.object({
  requestId: z.string().uuid(),
  passed: z.boolean(),
  note: z.string().trim().max(1000).optional(),
  ifmsStatus: z.enum(IFMS_STATUSES).optional(),
  ifmsRef: z.string().trim().max(100).optional(),
  itcDeclarationRef: z.string().trim().max(100).optional(),
});

export async function verifyReturnCompliance(input: z.input<typeof ComplianceSchema>): Promise<Result> {
  try {
    const p = ComplianceSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the compliance details" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const v = p.data;
    const { error } = await supabase.rpc("verify_return_compliance", {
      p_request: v.requestId, p_passed: v.passed, p_note: v.note || null, p_ifms_status: v.ifmsStatus ?? null,
      p_ifms_ref: v.ifmsRef || null, p_itc_declaration_ref: v.itcDeclarationRef || null,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: v.passed ? "VERIFY" : "REJECT", tableName: "sales_return_requests", recordId: v.requestId,
      newValues: { compliance: v.passed ? "VERIFIED" : "FAILED", ifms_status: v.ifmsStatus, ifms_ref: v.ifmsRef, itc_ref: v.itcDeclarationRef },
      reason: v.note });
    revalidate();
    return { success: true };
  } catch (e) { return fail(e, "Could not record the compliance check."); }
}

// ─── 3. Goods / custody check ─────────────────────────────────
const CustodySchema = z.object({
  requestId: z.string().uuid(),
  actualStatus: z.enum(ACTUAL_STATUSES, { errorMap: () => ({ message: "Choose what actually happened to the goods" }) }),
  returnLocationId: z.string().uuid().optional().or(z.literal("")),
  note: z.string().trim().max(1000).optional(),
  lines: z.array(z.object({ lineId: z.string().uuid(), verifiedQty: z.number().min(0, "Verified quantities cannot be negative") })).min(1),
});

export async function verifyReturnCustody(input: z.input<typeof CustodySchema>): Promise<Result> {
  try {
    const p = CustodySchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the goods details" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const v = p.data;
    const { error } = await supabase.rpc("verify_return_custody", {
      p_request: v.requestId, p_actual_status: v.actualStatus,
      p_return_location: GOODS_BACK.has(v.actualStatus) ? (v.returnLocationId || null) : null,
      p_lines: v.lines.map((l) => ({ line_id: l.lineId, verified_qty: l.verifiedQty })), p_note: v.note || null,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "VERIFY", tableName: "sales_return_requests", recordId: v.requestId,
      newValues: { actual_status: v.actualStatus, return_location_id: v.returnLocationId || null, lines: v.lines }, reason: v.note });
    revalidate();
    return { success: true };
  } catch (e) { return fail(e, "Could not record the goods check."); }
}

// ─── 4. Approval / rejection ──────────────────────────────────
export async function approveReturnRequest(requestId: string, authority: string, note: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(requestId).success) return { success: false, error: "Return request not found" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("approve_return_request", { p_request: requestId, p_authority: authority, p_note: note });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "APPROVE", tableName: "sales_return_requests", recordId: requestId,
      newValues: { status: "APPROVED", authority }, reason: note });
    revalidate();
    return { success: true };
  } catch (e) { return fail(e, "Could not approve the return."); }
}

export async function rejectReturnRequest(requestId: string, note: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(requestId).success) return { success: false, error: "Return request not found" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("reject_return_request", { p_request: requestId, p_note: note });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "REJECT", tableName: "sales_return_requests", recordId: requestId,
      newValues: { status: "REJECTED" }, reason: note });
    revalidate();
    return { success: true };
  } catch (e) { return fail(e, "Could not reject the return."); }
}

// ─── 5. Credit note from an approved request ──────────────────
// Lines = the verified quantities, at the original line's price, discount and GST rate (computed by lib/gst).
export async function createCreditNoteFromReturn(requestId: string, creditNoteDate?: string): Promise<Result<{ cnId: string; cnNumber: string }>> {
  try {
    if (!z.string().uuid().safeParse(requestId).success) return { success: false, error: "Return request not found" };
    if (creditNoteDate && !isoDate.safeParse(creditNoteDate).success) return { success: false, error: "Pick a valid credit note date" };
    const ctx = await getUserContext();
    const supabase = createClient();

    const { data: rq, error: rqErr } = await supabase.from("sales_return_requests")
      .select("id,request_no,status,reason_code,reason_detail,actual_status,return_location_id,original_invoice_id,customer_id")
      .eq("id", requestId).eq("tenant_id", ctx.tenantId).maybeSingle();
    if (rqErr) throw new Error(rqErr.message);
    if (!rq) return { success: false, error: "Return request not found" };
    if (rq.status !== "APPROVED") return { success: false, error: `Return request ${rq.request_no} is ${rq.status}: only an approved request can be credited.` };

    const { data: existing } = await supabase.from("credit_notes").select("credit_note_number")
      .eq("return_request_id", requestId).eq("status", "DRAFT").limit(1);
    if (existing && existing.length > 0) {
      return { success: false, error: `Draft credit note ${existing[0].credit_note_number} already exists for ${rq.request_no}: post it from the register.` };
    }

    const { data: inv, error: invErr } = await supabase.from("sales_invoices")
      .select("id,customer_name,customer_gstin,is_interstate").eq("id", rq.original_invoice_id).single();
    if (invErr || !inv) throw new Error(invErr?.message ?? "Original invoice not found");

    const { data: lines, error: lErr } = await supabase.from("sales_return_request_lines")
      .select("original_line_id,verified_qty,sales_invoice_lines!inner(product_id,hsn_code,batch_id,unit_of_measure,unit_price,discount_percent,gst_rate)")
      .eq("request_id", requestId).gt("verified_qty", 0);
    if (lErr) throw new Error(lErr.message);
    type L = { original_line_id: string; verified_qty: number;
               sales_invoice_lines: { product_id: string; hsn_code: string; batch_id: string | null; unit_of_measure: string;
                                      unit_price: number; discount_percent: number; gst_rate: number } };
    const rows = (lines ?? []) as unknown as L[];
    if (rows.length === 0) return { success: false, error: "Nothing was verified on this request." };

    const isInterstate = Boolean(inv.is_interstate);
    const calcs = rows.map((r) => computeLine({
      qty: Number(r.verified_qty), unitPrice: Number(r.sales_invoice_lines.unit_price),
      discountPercent: Number(r.sales_invoice_lines.discount_percent ?? 0), gstRate: Number(r.sales_invoice_lines.gst_rate), isInterstate,
    }));
    const tot = sumLines(calcs);
    const goodsBack = GOODS_BACK.has(rq.actual_status as string);
    const reason = ["DAMAGED", "QUALITY"].includes(rq.reason_code as string) ? "GOODS_DEFECTIVE" : "RETURN_OF_GOODS";

    const { data: cnNo, error: noErr } = await supabase.rpc("generate_cn_number",
      { p_tenant_id: ctx.tenantId, p_org_id: ctx.organisationId, p_date: creditNoteDate || today() });
    if (noErr) throw new Error(noErr.message);

    const { data: cn, error: cnErr } = await supabase.from("credit_notes").insert([{
      tenant_id: ctx.tenantId, organisation_id: ctx.organisationId, branch_id: ctx.branchId,
      credit_note_number: cnNo as string, credit_note_date: creditNoteDate || today(),
      reason, reason_detail: `${rq.request_no}: ${rq.reason_detail}`.slice(0, 1000),
      original_invoice_id: rq.original_invoice_id, customer_id: rq.customer_id,
      customer_name: inv.customer_name, customer_gstin: inv.customer_gstin,
      goods_returned: goodsBack, return_to_location: goodsBack ? rq.return_location_id : null,
      taxable_amount: tot.taxable, cgst_amount: tot.cgst, sgst_amount: tot.sgst, igst_amount: tot.igst,
      total_amount: round2(tot.taxable + tot.cgst + tot.sgst + tot.igst),
      status: "DRAFT", created_by: ctx.userId, return_request_id: requestId,
    }]).select("id,credit_note_number").single();
    if (cnErr || !cn) throw new Error(cnErr?.message ?? "Could not create the credit note.");

    const { error: clErr } = await supabase.from("credit_note_lines").insert(rows.map((r, i) => ({
      credit_note_id: cn.id, tenant_id: ctx.tenantId, original_line_id: r.original_line_id,
      product_id: r.sales_invoice_lines.product_id, hsn_code: r.sales_invoice_lines.hsn_code, batch_id: r.sales_invoice_lines.batch_id,
      return_qty: Number(r.verified_qty), unit_of_measure: r.sales_invoice_lines.unit_of_measure,
      unit_price: Number(r.sales_invoice_lines.unit_price), taxable_amount: calcs[i].taxable, gst_rate: Number(r.sales_invoice_lines.gst_rate),
      cgst_amount: calcs[i].cgst, sgst_amount: calcs[i].sgst, igst_amount: calcs[i].igst, line_total: calcs[i].lineTotal,
    })));
    if (clErr) {
      await supabase.from("credit_notes").update({ status: "CANCELLED" }).eq("id", cn.id).eq("tenant_id", ctx.tenantId);
      throw new Error("Could not save the credit note lines: " + clErr.message);
    }
    await writeAuditLog({ ctx, action: "INSERT", tableName: "credit_notes", recordId: cn.id,
      newValues: { cn_number: cn.credit_note_number, return_request: rq.request_no, total_amount: round2(tot.taxable + tot.cgst + tot.sgst + tot.igst) } });
    revalidate();
    return { success: true, cnId: cn.id, cnNumber: cn.credit_note_number };
  } catch (e) { return fail(e, "Could not create the credit note."); }
}

// ─── 6. Fresh invoice for goods that came back ────────────────
// Draft from the credited lines: same product and batch, from the return location, at the CURRENT GST rate.
// Posting runs the normal eligibility / stock checks plus require_reinvoice_rules.
const ReinvoiceSchema = z.object({
  requestId: z.string().uuid(),
  customerId: z.string().uuid("Choose the buyer"),
  invoiceDate: isoDate,
  saleType: z.enum(["CASH", "CREDIT"]).default("CREDIT"),
  unitPrice: z.record(z.string(), z.number().min(0)).optional(),   // product_id -> new price; default = original price
});

export async function createReinvoiceDraft(input: z.input<typeof ReinvoiceSchema>): Promise<Result<{ invoiceId: string; invoiceNumber: string; sameBuyer: boolean }>> {
  try {
    const p = ReinvoiceSchema.safeParse(input);
    if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Check the invoice details" };
    const v = p.data;
    const ctx = await getUserContext();
    const supabase = createClient();

    const { data: rq, error } = await supabase.from("sales_return_requests")
      .select("id,request_no,status,actual_status,return_location_id,customer_id")
      .eq("id", v.requestId).eq("tenant_id", ctx.tenantId).maybeSingle();
    if (error) throw new Error(error.message);
    if (!rq) return { success: false, error: "Return request not found" };
    if (rq.status !== "CREDITED") return { success: false, error: `Return request ${rq.request_no} must be credited before re-invoicing.` };
    if (!GOODS_BACK.has(rq.actual_status as string) || !rq.return_location_id) {
      return { success: false, error: `No goods came back on ${rq.request_no}: there is nothing to re-invoice.` };
    }

    const { data: cnLines, error: cErr } = await supabase.from("credit_note_lines")
      .select("product_id,batch_id,return_qty,unit_price,hsn_code,unit_of_measure,credit_notes!inner(return_request_id,status),products(gst_rate)")
      .eq("credit_notes.return_request_id", v.requestId).eq("credit_notes.status", "POSTED");
    if (cErr) throw new Error(cErr.message);
    const { data: done, error: dErr } = await supabase.from("sales_invoice_lines")
      .select("product_id,qty,free_qty,sales_invoices!inner(reinvoice_of_request_id,status)")
      .eq("sales_invoices.reinvoice_of_request_id", v.requestId).eq("sales_invoices.status", "POSTED");
    if (dErr) throw new Error(dErr.message);
    const used = new Map<string, number>();
    for (const r of done ?? []) used.set(r.product_id as string, (used.get(r.product_id as string) ?? 0) + Number(r.qty) + Number(r.free_qty ?? 0));

    type C = { product_id: string; batch_id: string | null; return_qty: number; unit_price: number; hsn_code: string; unit_of_measure: string;
               products: { gst_rate: number | null } | null };
    const lines = remainingToReinvoice((cnLines ?? []) as unknown as C[], used).map(({ line: c, qty }) => ({
      product_id: c.product_id, hsn_code: c.hsn_code, batch_id: c.batch_id ?? "", qty, unit_of_measure: c.unit_of_measure,
      unit_price: v.unitPrice?.[c.product_id] ?? Number(c.unit_price), discount_percent: 0, gst_rate: Number(c.products?.gst_rate ?? 0),
      description: `Re-invoice of returned goods (${rq.request_no})`,
    }));
    if (lines.length === 0) return { success: false, error: `Everything returned on ${rq.request_no} has already been re-invoiced.` };

    const { data: party, error: pErr } = await supabase.from("parties")
      .select("id,name,gstin,phone,address,state_code").eq("id", v.customerId).eq("tenant_id", ctx.tenantId).maybeSingle();
    if (pErr) throw new Error(pErr.message);
    if (!party) return { success: false, error: "Buyer not found" };

    const fd = new FormData();
    const set = (k: string, val: unknown) => fd.set(k, val == null ? "" : String(val));
    set("invoice_date", v.invoiceDate); set("sale_type", v.saleType);
    set("customer_id", party.id); set("customer_name", party.name); set("customer_gstin", party.gstin);
    set("customer_phone", party.phone); set("customer_address", party.address);
    set("customer_state_code", party.state_code && String(party.state_code).length === 2 ? party.state_code : "");
    set("from_location", rq.return_location_id); set("reinvoice_of_request_id", rq.id);
    set("narration", `Fresh invoice for goods returned on ${rq.request_no}`);
    set("lines", JSON.stringify(lines));
    const res = await createSalesInvoice({}, fd);
    if (!res.success || !res.invoiceId) {
      const fe = res.fieldErrors ? Object.entries(res.fieldErrors).map(([k, m]) => `${k}: ${m?.[0]}`).join("; ") : "";
      return { success: false, error: res.error ?? (fe || "Could not create the fresh invoice.") };
    }
    revalidate();
    return { success: true, invoiceId: res.invoiceId, invoiceNumber: res.invoiceNumber ?? "", sameBuyer: party.id === rq.customer_id };
  } catch (e) { return fail(e, "Could not create the fresh invoice."); }
}

// Same-buyer re-invoice: Super Admin / Branch Admin only, with the written approval reference (enforced in the database).
export async function approveReinvoiceOverride(invoiceId: string, reason: string, approvalRef: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(invoiceId).success) return { success: false, error: "Invoice not found" };
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("approve_reinvoice_override", { p_invoice_id: invoiceId, p_reason: reason, p_approval_ref: approvalRef });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "OVERRIDE", tableName: "reinvoice_overrides", recordId: invoiceId,
      newValues: { approval_ref: approvalRef }, reason });
    revalidate();
    return { success: true };
  } catch (e) { return fail(e, "Could not record the override."); }
}

// Draft fresh invoices waiting to be posted, per request (for the register's actions)
export interface ReinvoiceDraft { id: string; invoice_number: string; reinvoice_of_request_id: string; customer_id: string | null; customer_name: string | null }

export async function getReinvoiceDrafts(): Promise<ReinvoiceDraft[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("sales_invoices")
    .select("id,invoice_number,reinvoice_of_request_id,customer_id,customer_name")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("status", "DRAFT").eq("is_active", true)
    .not("reinvoice_of_request_id", "is", null);
  if (error) throw new Error(`Draft invoices error: ${error.message}`);
  return (data ?? []) as ReinvoiceDraft[];
}
