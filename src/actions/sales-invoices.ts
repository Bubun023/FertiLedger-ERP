"use server";

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { fmsIdText } from "@/lib/party-master";
import { istToday } from "@/lib/daily-work";
import { invoiceFilters, type InvoiceList } from "@/lib/invoice-list";
import { VOUCHER_PAGE_SIZE } from "@/lib/voucher-list";
import { getUserContext, writeAuditLog } from "./context";
import type { CreditOver } from "@/lib/credit";
import { dbErrorMessage } from "@/lib/db-error";
import type { InvoiceSendInfo } from "@/lib/invoice-send";
import { paperNo } from "@/lib/sale-challans";
import { amendEntry, editOf, type EditOf } from "@/lib/entries-server";
import { computeLine, sumLines, resolveInvoiceType, round2, resolvePlaceOfSupply, supplyTypeMismatch, stateFromGstin } from "@/lib/gst";

// ─── Schemas ──────────────────────────────────────────────────
const InvLineSchema = z.object({
  id:              z.string().uuid().nullish(),      // the item it corrects (migration 084)
  product_id:      z.string().uuid("Select a product"),
  so_line_id:      z.string().uuid().optional().or(z.literal("")),
  // goods that already left on a challan (migration 088): the line bills them and moves no stock
  challan_line_id: z.string().uuid().optional().or(z.literal("")),
  description:     z.string().max(500).optional().or(z.literal("")),
  hsn_code:        z.string().min(1, "HSN required"),
  batch_id:        z.string().uuid().optional().or(z.literal("")),
  batch_number:    z.string().max(100).optional().or(z.literal("")),
  expiry_date:     z.string().optional().or(z.literal("")),
  qty:             z.number().min(0.001),
  unit_of_measure: z.string().min(1),
  unit_price:      z.number().min(0),
  mrp:             z.number().min(0).optional(),
  discount_percent:z.number().min(0).max(100).default(0),
  gst_rate:        z.number().min(0).max(28).default(0),
  // stock location of this line (migration 072); blank = the dispatch location
  location_id:     z.string().uuid().optional().or(z.literal("")),
});

const MFMS_DD_RE = /^[A-Za-z0-9][A-Za-z0-9/-]{3,29}$/;

const InvHeaderSchema = z.object({
  invoice_date:           z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  sale_type:              z.enum(["CASH","CREDIT","ADVANCE","SUBSIDY","EXCHANGE"]).default("CASH"),
  so_id:                  z.string().uuid().optional().or(z.literal("")),
  customer_id:            z.string().uuid().optional().or(z.literal("")),
  customer_name:          z.string().max(200).optional().or(z.literal("")),
  customer_gstin:         z.string().max(15).optional().or(z.literal("")),
  customer_phone:         z.string().max(15).optional().or(z.literal("")),
  customer_address:       z.string().max(500).optional().or(z.literal("")),
  customer_state_code:    z.string().length(2).optional().or(z.literal("")),
  from_location:          z.string().uuid("Select dispatch location"),
  ship_to_customer_id:    z.string().uuid().optional().or(z.literal("")),
  ship_to_address:        z.string().max(500).optional().or(z.literal("")),
  cf_delivery_order_ref:  z.string().max(100).optional().or(z.literal("")),
  cf_withdrawal_req_no:   z.string().max(100).optional().or(z.literal("")),
  eway_bill_number:       z.string().max(20).optional().or(z.literal("")),
  reinvoice_of_request_id: z.string().uuid().optional().or(z.literal("")),
  place_of_supply:        z.string().length(2).optional().or(z.literal("")),
  is_interstate:          z.boolean().default(false),
  is_reverse_charge:      z.boolean().default(false),
  payment_terms_days:     z.number().int().min(0).max(365).default(0),
  other_charges:          z.number().min(0).default(0),
  round_off:              z.number().default(0),
  narration:              z.string().max(1000).optional().or(z.literal("")),
  // MFMS dispatch id (migration 072); can also be added after posting with setInvoiceMfmsDd
  mfms_dd_number:         z.string().trim().regex(MFMS_DD_RE, "MFMS DD number: 4-30 letters / digits (/ and - allowed)").optional().or(z.literal("")),
});

type InvHeader = z.infer<typeof InvHeaderSchema>;
type InvLine = z.infer<typeof InvLineSchema>;
type Ctx = Awaited<ReturnType<typeof getUserContext>>;

export type SIFormState = {
  success?: boolean; error?: string;
  fieldErrors?: Record<string, string[]>;
  invoiceId?: string; invoiceNumber?: string;
  /** a correction: money of receipts that no longer fits the invoice and is free on the party's account */
  corrected?: boolean; freed?: number;
  /** posted over the customer's credit limit (migration 087) */
  creditOver?: CreditOver;
};

/** What the posting recorded when the sale went over the limit. */
async function creditOverOf(invoiceId: string): Promise<CreditOver | undefined> {
  const { data } = await createClient().from("credit_excess").select("dues_after, credit_limit, cash_only").eq("invoice_id", invoiceId).maybeSingle();
  return data ? { dues_after: Number(data.dues_after), credit_limit: Number(data.credit_limit), cash_only: data.cash_only } : undefined;
}

// ─── Company state (for place of supply / interstate) ────────
/** The company's two-digit GST state code: organisations.state_code, else its GSTIN, else its default place of supply. */
export async function getCompanyStateCode(): Promise<string | null> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("organisations")
    .select("state_code, gstin, default_place_of_supply").eq("id", ctx.organisationId).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) return null;
  const sc = String(data.state_code ?? "").trim();
  if (/^\d{2}$/.test(sc)) return sc;
  const g = stateFromGstin(data.gstin as string | null);
  if (g) return g;
  const d = String(data.default_place_of_supply ?? "").trim();
  return /^\d{2}$/.test(d) ? d : null;
}

// ─── Create Sales Invoice (DRAFT) ────────────────────────────
// With "entry_id" in the form the invoice of that id is corrected instead (posted ones too: migration 084).
export async function createSalesInvoice(_prev: SIFormState, formData: FormData): Promise<SIFormState> {
  try {
    const ctx = await getUserContext();

    const parsedHeader = InvHeaderSchema.safeParse({
      invoice_date:        formData.get("invoice_date"),
      sale_type:           formData.get("sale_type") || "CASH",
      so_id:               formData.get("so_id") || "",
      customer_id:         formData.get("customer_id") || "",
      customer_name:       formData.get("customer_name") || "",
      customer_gstin:      formData.get("customer_gstin") || "",
      customer_phone:      formData.get("customer_phone") || "",
      customer_address:    formData.get("customer_address") || "",
      customer_state_code: formData.get("customer_state_code") || "",
      from_location:       formData.get("from_location"),
      ship_to_customer_id: formData.get("ship_to_customer_id") || "",
      ship_to_address:     formData.get("ship_to_address") || "",
      cf_delivery_order_ref: formData.get("cf_delivery_order_ref") || "",
      cf_withdrawal_req_no:  formData.get("cf_withdrawal_req_no") || "",
      eway_bill_number:    formData.get("eway_bill_number") || "",
      reinvoice_of_request_id: formData.get("reinvoice_of_request_id") || "",
      place_of_supply:     formData.get("place_of_supply") || "",
      is_interstate:       formData.get("is_interstate") === "true",
      is_reverse_charge:   formData.get("is_reverse_charge") === "true",
      payment_terms_days:  Number(formData.get("payment_terms_days") || 0),
      other_charges:       Number(formData.get("other_charges") || 0),
      round_off:           Number(formData.get("round_off") || 0),
      narration:           formData.get("narration") || "",
      mfms_dd_number:      formData.get("mfms_dd_number") || "",
    });
    if (!parsedHeader.success) {
      const fe = parsedHeader.error.flatten().fieldErrors;
      return { fieldErrors: fe, error: Object.values(fe)[0]?.[0] };
    }

    const linesJson = formData.get("lines") as string;
    let rawLines: unknown[];
    try { rawLines = JSON.parse(linesJson); } catch { return { error: "Invalid line items." }; }
    if (!Array.isArray(rawLines) || rawLines.length === 0) return { error: "At least one line required." };
    const parsedLines = z.array(InvLineSchema).safeParse(rawLines);
    if (!parsedLines.success) return { error: parsedLines.error.issues[0]?.message };

    const res = await saveDraftInvoice(ctx, parsedHeader.data, parsedLines.data, false, editOf(formData));
    if ("error" in res) return res;
    revalidatePath("/sales/invoices");
    if (res.corrected) for (const p of ["/sales/credit", "/daily"]) revalidatePath(p);
    return { success: true, invoiceId: res.id, invoiceNumber: res.number, corrected: res.corrected, freed: res.freed, creditOver: res.corrected ? await creditOverOf(res.id) : undefined };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to create invoice." };
  }
}

/**
 * Saves a DRAFT invoice (or counter memo). Totals are computed here from the lines, never taken from the browser.
 * Counter memos get their own number series (CM-...).
 */
async function saveDraftInvoice(ctx: Ctx, h: InvHeader, lines: InvLine[], counterMemo: boolean, edit: EditOf | null = null):
  Promise<{ id: string; number: string; corrected?: boolean; freed?: number } | { error: string; fieldErrors?: Record<string, string[]> }> {
    const supabase = createClient();

    // Interstate must follow the states (the database refuses to post a contradicting invoice: migration 069)
    const placeOfSupply = resolvePlaceOfSupply(h.place_of_supply, h.customer_gstin, h.customer_state_code);
    const mismatch = supplyTypeMismatch(await getCompanyStateCode(), placeOfSupply, h.is_interstate);
    if (mismatch) return { error: mismatch, fieldErrors: { is_interstate: [mismatch] } };

    // Server-side financial calculations (NEVER trusted from browser).
    // Header totals are the sum of the rounded line figures (see lib/gst.ts).
    const calcs = lines.map((line) => computeLine({
      qty: line.qty, unitPrice: line.unit_price, discountPercent: line.discount_percent,
      gstRate: line.gst_rate, isInterstate: h.is_interstate,
    }));
    const tot = sumLines(calcs);
    const grossAmt = tot.gross, totalDiscount = tot.discount, taxableTotal = tot.taxable;
    const cgstTotal = tot.cgst, sgstTotal = tot.sgst, igstTotal = tot.igst;

    const computedLines = lines.map((line, i) => {
      const c = calcs[i];
      return {
        tenant_id: ctx.tenantId, line_no: i + 1,
        so_line_id:      line.so_line_id || null,
        challan_line_id: line.challan_line_id || null,
        location_id:     line.location_id && line.location_id !== h.from_location ? line.location_id : null,
        product_id:      line.product_id,
        description:     line.description || null,
        hsn_code:        line.hsn_code,
        batch_id:        line.batch_id || null,
        batch_number:    line.batch_number || null,
        expiry_date:     line.expiry_date || null,
        qty:             line.qty,
        unit_of_measure: line.unit_of_measure,
        unit_price:      line.unit_price,
        mrp:             line.mrp ?? null,
        discount_percent: line.discount_percent,
        discount_amount:  c.discount,
        taxable_amount:   c.taxable,
        gst_rate:        line.gst_rate,
        cgst_rate:       c.cgstRate, cgst_amount: c.cgst,
        sgst_rate:       c.sgstRate, sgst_amount: c.sgst,
        igst_rate:       c.igstRate, igst_amount: c.igst,
        cess_amount:     0,
        line_total:      c.lineTotal,
      };
    });

    const netReceivable = round2(taxableTotal + cgstTotal + sgstTotal + igstTotal + h.other_charges + h.round_off);
    const invoiceType = resolveInvoiceType(h.customer_gstin || null, h.is_interstate, netReceivable);

    const dueDate = h.payment_terms_days > 0
      ? new Date(new Date(h.invoice_date).getTime() + h.payment_terms_days * 86400000).toISOString().split("T")[0]
      : null;

    const values = {
      invoice_date: h.invoice_date,
      invoice_type: invoiceType, sale_type: h.sale_type,
      so_id: h.so_id || null,
      customer_id: h.customer_id || null, customer_name: h.customer_name || null,
      customer_gstin: h.customer_gstin || null, customer_phone: h.customer_phone || null,
      customer_address: h.customer_address || null,
      customer_state_code: h.customer_state_code || null,
      from_location: h.from_location,
      // Bill-to is customer_id; ship-to is whoever physically receives the goods (Phase C, migration 060).
      ship_to_customer_id: h.ship_to_customer_id || null,
      ship_to_address: h.ship_to_address || null,
      cf_delivery_order_ref: h.cf_delivery_order_ref?.trim() || null,
      cf_withdrawal_req_no: h.cf_withdrawal_req_no?.trim() || null,
      eway_bill_number: h.eway_bill_number?.trim() || null,
      place_of_supply: placeOfSupply,
      is_interstate: h.is_interstate, is_reverse_charge: h.is_reverse_charge,
      payment_terms_days: h.payment_terms_days, due_date: dueDate,
      gross_amount:    Math.round(grossAmt * 100) / 100,
      total_discount:  Math.round(totalDiscount * 100) / 100,
      taxable_amount:  Math.round(taxableTotal * 100) / 100,
      cgst_amount:     Math.round(cgstTotal * 100) / 100,
      sgst_amount:     Math.round(sgstTotal * 100) / 100,
      igst_amount:     Math.round(igstTotal * 100) / 100,
      other_charges:   h.other_charges,
      round_off:       h.round_off,
      net_receivable:  Math.round(netReceivable * 100) / 100,
      narration: h.narration || null,
    };
    if (edit) {
      const r = await amendEntry("sales_invoices", edit, values, computedLines.map((l, i) => ({ ...l, id: lines[i].id ?? null })));
      return { id: edit.id, number: r.number, corrected: true, freed: r.freed };
    }

    // Invoice number of the invoice date's financial year: INV/26-27/00001 (counter memos CM/26-27/00001), migration 073
    const { data: invNumData, error: numErr } = await supabase.rpc("generate_invoice_number", {
      p_tenant_id: ctx.tenantId, p_org_id: ctx.organisationId, p_prefix: counterMemo ? "CM" : "INV", p_date: h.invoice_date,
    });
    if (numErr || !invNumData) return { error: `Could not number the invoice: ${numErr?.message ?? "no number returned"}` };
    const invoiceNumber = invNumData as string;

    const { data: si, error: siErr } = await supabase.from("sales_invoices").insert([{
      tenant_id: ctx.tenantId, organisation_id: ctx.organisationId, branch_id: ctx.branchId,
      ...values, invoice_number: invoiceNumber, cess_amount: 0,
      // fresh invoice for returned goods (Phase D, migration 061): posting checks it against the credited return
      reinvoice_of_request_id: h.reinvoice_of_request_id || null,
      is_counter_memo: counterMemo,
      mfms_dd_number: h.mfms_dd_number ? h.mfms_dd_number.toUpperCase() : null,
      status: "DRAFT", created_by: ctx.userId,
    }]).select("id, invoice_number").single();

    if (siErr || !si) {
      if (siErr?.message.includes("uq_si_mfms_dd")) return { error: `MFMS DD number ${h.mfms_dd_number} is already on another invoice` };
      throw new Error(siErr?.message ?? "Failed to create invoice.");
    }

    const lineInserts = computedLines.map((l) => ({ ...l, invoice_id: si.id }));
    const { error: lErr } = await supabase.from("sales_invoice_lines").insert(lineInserts);
    if (lErr) throw new Error("Invoice saved but lines failed: " + lErr.message);

    await writeAuditLog({ ctx, action: "INSERT", tableName: "sales_invoices", recordId: si.id,
      newValues: { invoice_number: si.invoice_number, invoice_type: invoiceType, net_receivable: netReceivable, counter_memo: counterMemo } });
    return { id: si.id, number: si.invoice_number };
}

// ─── Post Sales Invoice (DRAFT → POSTED) ─────────────────────
// Posts GST liability and reduces stock from batch_register
export async function postSalesInvoice(invoiceId: string): Promise<SIFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    // One atomic database call: validates stock/batches, writes the stock ledger,
    // the cost-of-goods + sales + GST journal and marks the invoice POSTED (migration 038).
    const { error } = await supabase.rpc("post_sales_invoice", { p_invoice_id: invoiceId });
    if (error) throw new Error(error.message);

    await writeAuditLog({ ctx, action: "POST", tableName: "sales_invoices", recordId: invoiceId,
      newValues: { status: "POSTED" } });
    revalidatePath("/sales/invoices");
    revalidatePath("/inventory/ledger");
    revalidatePath("/accounting/ar");
    revalidatePath("/sales/credit");
    return { success: true, invoiceId, creditOver: await creditOverOf(invoiceId) };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to post invoice." };
  }
}

// ─── Compliance override for a fertilizer sale on hold or blocked (migrations 057, 060) ──
// Super Admin / Branch Admin only; enforced in the database. A BLOCKED sale also needs the
// reference of the written approval from the competent authority. Kept in the audit log.
export async function recordSaleComplianceOverride(invoiceId: string, reason: string, approvalRef?: string): Promise<SIFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const { error } = await supabase.rpc("approve_sale_eligibility_override", {
      p_invoice_id: invoiceId,
      p_reason: reason,
      p_approval_ref: approvalRef?.trim() || null,
    });
    if (error) throw new Error(error.message);

    await writeAuditLog({ ctx, action: "OVERRIDE", tableName: "sales_eligibility_overrides", recordId: invoiceId,
      newValues: { reason, approval_ref: approvalRef ?? null }, reason });
    revalidatePath("/sales/invoices");
    revalidatePath("/reports/licence-check");
    return { success: true, invoiceId };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to record the override." };
  }
}

// ─── Get Sales Invoices ───────────────────────────────────────
/** One page of the invoices; search, dates, counts and totals are done by the database (rpt_sales_invoices). */
export async function getSalesInvoices(raw: Record<string, string | string[] | undefined> = {}): Promise<InvoiceList> {
  const f = invoiceFilters(raw);
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_sales_invoices", {
    p_status: f.status === "ALL" ? null : f.status, p_type: f.type === "ALL" ? null : f.type, p_show: f.show === "ALL" ? null : f.show,
    p_q: f.q || null, p_from: f.from || null, p_to: f.to || null, p_page: f.page, p_size: VOUCHER_PAGE_SIZE,
  });
  if (error) throw new Error(error.message);
  const list = data as Omit<InvoiceList, "filters"> & { page: number };
  return { rows: list.rows, total: list.total, counts: list.counts, totals: list.totals, filters: { ...f, page: list.page } };
}

export type InvoiceCustomer = { id: string; name: string; display_name: string | null; gstin: string | null; phone: string | null; address: string | null;
  fert_authorization: string | null; state_code: string | null; credit_days: number | null };
/** Customers for the invoice form. getParties() also runs the approval checks, which take seconds and are not needed here. */
export async function getInvoiceCustomers(): Promise<InvoiceCustomer[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("parties")
    .select("id, name, display_name, gstin, phone, address, fert_authorization, state_code, credit_days")
    .eq("tenant_id", ctx.tenantId).eq("is_active", true).or("is_customer.eq.true,party_type.in.(CUSTOMER,BOTH)").order("display_name", { ascending: true });
  if (error) throw new Error(error.message);
  return data ?? [];
}

export type CounterMemoRow = { id: string; invoice_number: string; invoice_date: string; customer_name: string | null; net_receivable: number; status: string };
/** Today's counter memos, newest first. */
export async function getCounterMemos(): Promise<CounterMemoRow[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("sales_invoices")
    .select("id, invoice_number, invoice_date, customer_name, net_receivable, status")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
    .eq("is_active", true).eq("is_counter_memo", true).eq("invoice_date", istToday()).order("created_at", { ascending: false });
  if (error) throw new Error(error.message);
  return data ?? [];
}

// ─── Get Customer Receivables ────────────────────────────────
export async function getCustomerReceivables() {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.from("customer_receivables")
      .select("*").eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
      .gt("total_outstanding", 0).order("total_outstanding", { ascending: false });
    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) { console.error("[sales-invoices] receivables:", err); return []; }
}

// ─── Get GST Sales Register ───────────────────────────────────
export async function getGSTSalesRegister(fromDate: string, toDate: string) {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.from("gst_sales_register")
      .select("*").eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
      .eq("status", "POSTED")
      .gte("invoice_date", fromDate).lte("invoice_date", toDate)
      .order("invoice_date", { ascending: false });
    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) { console.error("[sales-invoices] gst-register:", err); return []; }
}

// ─── MFMS DD number (migration 072) ───────────────────────────
// The dispatch id the MFMS portal gives once the sale is entered there. Can be added after posting; changing it
// needs a reason (kept in the invoice's history).
export async function setInvoiceMfmsDd(invoiceId: string, ddNumber: string, reason?: string): Promise<SIFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const dd = ddNumber.trim();
    if (!MFMS_DD_RE.test(dd)) return { error: "MFMS DD number: 4-30 letters / digits (/ and - allowed)" };
    const { error } = await supabase.rpc("set_invoice_mfms_dd", { p_invoice: invoiceId, p_dd: dd, p_reason: reason?.trim() || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "MFMS_DD", tableName: "sales_invoices", recordId: invoiceId,
      newValues: { mfms_dd_number: dd.toUpperCase() }, reason: reason?.trim() || undefined });
    revalidatePath("/sales/invoices");
    return { success: true, invoiceId };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to record the MFMS DD number." };
  }
}

export type MfmsDdPending = {
  id: string; invoice_number: string; invoice_date: string; customer_name: string | null;
  net_receivable: number; days_pending: number; fertilizer_qty: number;
};
/** Posted fertilizer invoices still waiting for their MFMS DD number. */
export async function getMfmsDdPending(): Promise<MfmsDdPending[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("vw_mfms_dd_pending")
    .select("id, invoice_number, invoice_date, customer_name, net_receivable, days_pending, fertilizer_qty")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
    .order("invoice_date", { ascending: true });
  if (error) throw new Error(`MFMS DD pending: ${error.message}`);
  return (data ?? []) as MfmsDdPending[];
}

// ─── Invoicing an order ───────────────────────────────────────
export type OrderToInvoice = {
  id: string; order_number: string; order_date: string; customer_id: string | null; customer_name: string | null;
  from_location: string | null;
  lines: { id: string; line_no: number; product_id: string; description: string | null; pending_qty: number; reserved_qty: number;
           unit_of_measure: string; unit_price: number; discount_percent: number; gst_rate: number; location_id: string | null }[];
};
/** Confirmed / partly invoiced orders with something still to invoice (for "Load from order" on the invoice form). */
export async function getOrdersToInvoice(): Promise<OrderToInvoice[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("sales_orders")
    .select(`id, order_number, order_date, customer_id, customer_name, from_location,
             parties!sales_orders_customer_id_fkey(name, display_name),
             sales_order_lines(id, line_no, product_id, description, pending_qty, reserved_qty, unit_of_measure, unit_price,
                               discount_percent, gst_rate, location_id, is_closed)`)
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
    .in("status", ["CONFIRMED", "PARTIALLY_INVOICED"]).order("order_date", { ascending: true });
  if (error) throw new Error(`Orders to invoice: ${error.message}`);
  /* eslint-disable @typescript-eslint/no-explicit-any */
  return ((data ?? []) as any[]).map((o) => ({
    id: o.id, order_number: o.order_number, order_date: o.order_date, customer_id: o.customer_id,
    customer_name: o.parties?.display_name ?? o.parties?.name ?? o.customer_name ?? null, from_location: o.from_location,
    lines: (o.sales_order_lines ?? [])
      .filter((l: any) => !l.is_closed && Number(l.pending_qty) > 0)
      .sort((a: any, b: any) => a.line_no - b.line_no)
      .map((l: any) => ({ ...l, pending_qty: Number(l.pending_qty), reserved_qty: Number(l.reserved_qty), unit_price: Number(l.unit_price),
                          discount_percent: Number(l.discount_percent), gst_rate: Number(l.gst_rate) })),
  })).filter((o) => o.lines.length > 0);
  /* eslint-enable @typescript-eslint/no-explicit-any */
}

// ─── Retail counter memo (migration 072) ──────────────────────
const CounterLineSchema = z.object({
  product_id:       z.string().uuid("Choose a product"),
  qty:              z.number().positive("Quantity must be more than 0"),
  unit_price:       z.number().min(0),
  discount_percent: z.number().min(0).max(100).default(0),
});
const CounterSchema = z.object({
  location_id:  z.string().uuid("Choose the counter"),
  buyer_name:   z.string().trim().max(200).optional().or(z.literal("")),
  buyer_phone:  z.string().trim().regex(/^[6-9]\d{9}$/, "10-digit mobile").optional().or(z.literal("")),
  buyer_place:  z.string().trim().max(200).optional().or(z.literal("")),
  lines:        z.array(CounterLineSchema).min(1, "Add at least one item"),
});
export type CounterMemoInput = z.input<typeof CounterSchema>;

/**
 * Earliest-expiry-first batches holding saleable stock of a product at a location, enough for `qty`.
 * Returns the allocation, or the shortage.
 */
async function pickBatchesFefo(orgId: string, productId: string, locationId: string, qty: number):
  Promise<{ alloc: { batch_id: string | null; batch_number: string | null; expiry_date: string | null; qty: number }[] } | { short: number }> {
  const supabase = createClient();
  const { data: bal, error } = await supabase.from("stock_balance").select("batch_id, balance_qty")
    .eq("organisation_id", orgId).eq("product_id", productId).eq("location_id", locationId).gt("balance_qty", 0);
  if (error) throw new Error(error.message);
  const ids = (bal ?? []).map((b) => b.batch_id).filter(Boolean) as string[];
  const { data: bats, error: bErr } = ids.length
    ? await supabase.from("batch_register").select("id, batch_number, expiry_date, status").in("id", ids)
    : { data: [] as { id: string; batch_number: string; expiry_date: string | null; status: string }[], error: null };
  if (bErr) throw new Error(bErr.message);
  const today = istToday();
  const meta = new Map((bats ?? []).map((b) => [b.id, b]));
  const rows = (bal ?? [])
    .map((b) => ({ batch_id: b.batch_id as string | null, qty: Number(b.balance_qty), m: b.batch_id ? meta.get(b.batch_id) : undefined }))
    .filter((r) => !r.batch_id || (r.m && !["QUARANTINE", "EXPIRED", "RECALLED"].includes(r.m.status) && (!r.m.expiry_date || r.m.expiry_date >= today)))
    .sort((a, b) => (a.m?.expiry_date ?? "9999-12-31").localeCompare(b.m?.expiry_date ?? "9999-12-31"));
  const alloc: { batch_id: string | null; batch_number: string | null; expiry_date: string | null; qty: number }[] = [];
  let left = qty;
  for (const r of rows) {
    if (left <= 1e-9) break;
    const take = Math.min(left, r.qty);
    alloc.push({ batch_id: r.batch_id, batch_number: r.m?.batch_number ?? null, expiry_date: r.m?.expiry_date ?? null,
                 qty: Math.round(take * 1000) / 1000 });
    left -= take;
  }
  return left > 1e-9 ? { short: Math.round(left * 1000) / 1000 } : { alloc };
}

/** Saves and posts a counter memo in one go: walk-in cash sale, batches picked earliest-expiry first. */
export async function createCounterMemo(input: CounterMemoInput): Promise<SIFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const parsed = CounterSchema.safeParse(input);
    if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Check the memo" };
    const m = parsed.data;

    // product facts come from the product master, never from the browser
    const { data: prods, error: pErr } = await supabase.from("products")
      .select("id, name, hsn_code, unit_of_measure, gst_rate, mrp, category")
      .eq("organisation_id", ctx.organisationId).in("id", Array.from(new Set(m.lines.map((l) => l.product_id))));
    if (pErr) throw new Error(pErr.message);
    const byId = new Map((prods ?? []).map((p) => [p.id, p]));

    const lines: InvLine[] = [];
    for (const l of m.lines) {
      const p = byId.get(l.product_id);
      if (!p) return { error: "Unknown product" };
      if (p.category === "FERTILIZER") return { error: `${p.name}: fertilizer is sold to farmers through Farmer Sales (PoS), not on a counter memo` };
      const pick = await pickBatchesFefo(ctx.organisationId, l.product_id, m.location_id, l.qty);
      if ("short" in pick) return { error: `${p.name}: not enough saleable stock at the counter (short by ${pick.short})` };
      for (const a of pick.alloc) {
        lines.push({
          product_id: l.product_id, so_line_id: "", description: p.name, hsn_code: p.hsn_code ?? "",
          batch_id: a.batch_id ?? "", batch_number: a.batch_number ?? "", expiry_date: a.expiry_date ?? "",
          qty: a.qty, unit_of_measure: p.unit_of_measure, unit_price: l.unit_price, mrp: p.mrp == null ? undefined : Number(p.mrp),
          discount_percent: l.discount_percent, gst_rate: Number(p.gst_rate ?? 0), location_id: "",
        });
      }
    }

    // a walk-in buyer at our own counter: supply is within the state
    const companyState = await getCompanyStateCode();
    const header: InvHeader = {
      invoice_date: istToday(), sale_type: "CASH", so_id: "",
      customer_id: "", customer_name: m.buyer_name || "Counter sale", customer_gstin: "", customer_phone: m.buyer_phone || "",
      customer_address: m.buyer_place || "", customer_state_code: "", from_location: m.location_id,
      ship_to_customer_id: "", ship_to_address: "", cf_delivery_order_ref: "", cf_withdrawal_req_no: "", eway_bill_number: "",
      reinvoice_of_request_id: "", place_of_supply: companyState ?? "", is_interstate: false, is_reverse_charge: false,
      payment_terms_days: 0, other_charges: 0, round_off: 0, narration: "Retail counter memo", mfms_dd_number: "",
    };
    const saved = await saveDraftInvoice(ctx, header, lines, true);
    if ("error" in saved) return saved;

    const { error: postErr } = await supabase.rpc("post_sales_invoice", { p_invoice_id: saved.id });
    if (postErr) {
      revalidatePath("/sales/invoices");
      return { error: `Memo ${saved.number} was saved as a draft but not posted: ${postErr.message}`, invoiceId: saved.id, invoiceNumber: saved.number };
    }
    await writeAuditLog({ ctx, action: "POST", tableName: "sales_invoices", recordId: saved.id, newValues: { status: "POSTED", counter_memo: true } });
    revalidatePath("/sales/invoices");
    revalidatePath("/sales/counter");
    return { success: true, invoiceId: saved.id, invoiceNumber: saved.number };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to save the counter memo." };
  }
}

// ─── Printable invoice / memo ─────────────────────────────────
export type InvoicePrint = {
  company: { name: string; tradeName: string | null; gstin: string | null; address: string; stateCode: string | null;
             fertLicence: string | null; dealerId: string | null };
  invoice: Record<string, unknown> & { invoice_number: string; invoice_date: string; is_counter_memo: boolean; status: string };
  customer: { name: string; gstin: string | null; address: string | null; phone: string | null; mfmsId: string | null } | null;
  shipTo: { name: string; address: string | null } | null;
  /** the handwritten challans these goods were delivered on */ challans: string[];
  lines: { line_no: number; product: string; hsn_code: string; batch_number: string | null; expiry_date: string | null;
           location: string | null; qty: number; free_qty: number; unit_of_measure: string; unit_price: number; mrp: number | null;
           discount_amount: number; taxable_amount: number; gst_rate: number; cgst_amount: number; sgst_amount: number;
           igst_amount: number; line_total: number }[];
};

export async function getInvoiceForPrint(invoiceId: string): Promise<InvoicePrint | null> {
  if (!z.string().uuid().safeParse(invoiceId).success) return null;   // a mistyped print link is "not found", not a crash
  const supabase = createClient();
  const ctx = await getUserContext();
  const [{ data: inv, error }, { data: org, error: oErr }, { data: names, error: nErr }] = await Promise.all([
    supabase.from("sales_invoices").select(`*, locations(name),
        parties!sales_invoices_customer_id_fkey(gstin, phone, mfms_id, mfms_id_retail),
        sales_invoice_lines(line_no, hsn_code, batch_number, expiry_date, qty, free_qty, unit_of_measure, unit_price, mrp,
                            discount_amount, taxable_amount, gst_rate, cgst_amount, sgst_amount, igst_amount, line_total,
                            products(name), locations(name), sale_challan_lines(sale_challans(manual_no, book_no, challan_date)))`)
      .eq("id", invoiceId).eq("tenant_id", ctx.tenantId).maybeSingle(),
    supabase.from("organisations").select("legal_name, trade_name, gstin, address, state_code, fertilizer_licence_no, fms_dealer_id")
      .eq("id", ctx.organisationId).maybeSingle(),
    // Bill to = GST name, Ship to = LOA name (migration 076); fixed on the invoice when it was posted
    supabase.rpc("invoice_bill_ship", { p_invoice: invoiceId }),
  ]);
  if (error) throw new Error(error.message);
  if (oErr) throw new Error(oErr.message);
  if (nErr) throw new Error(nErr.message);
  if (!inv) return null;
  /* eslint-disable @typescript-eslint/no-explicit-any */
  const i = inv as any;
  const addr = org?.address && typeof org.address === "object"
    ? Object.values(org.address as Record<string, unknown>).filter((v) => typeof v === "string" && v.trim()).join(", ")
    : String(org?.address ?? "");
  const p = i.parties;
  const bs = (names ?? {}) as { bill_to_name?: string; bill_to_address?: string; ship_to_name?: string; ship_to_address?: string };
  return {
    company: { name: org?.legal_name ?? "", tradeName: org?.trade_name ?? null, gstin: org?.gstin ?? null, address: addr,
               stateCode: org?.state_code ?? null, fertLicence: org?.fertilizer_licence_no ?? null, dealerId: org?.fms_dealer_id ?? null },
    invoice: i,
    shipTo: bs.ship_to_name ? { name: bs.ship_to_name, address: bs.ship_to_address ?? null } : null,
    customer: p ? { name: bs.bill_to_name ?? "", gstin: i.customer_gstin ?? p.gstin ?? null, address: bs.bill_to_address ?? null,
                    phone: i.customer_phone ?? p.phone ?? null, mfmsId: fmsIdText(p.mfms_id, p.mfms_id_retail) || null }
              : (i.customer_name ? { name: i.customer_name, gstin: i.customer_gstin, address: i.customer_address, phone: i.customer_phone, mfmsId: null } : null),
    challans: Array.from(new Set(((i.sales_invoice_lines ?? []) as any[]).map((l) => l.sale_challan_lines?.sale_challans).filter(Boolean)
      .sort((a, b) => a.challan_date.localeCompare(b.challan_date)).map((c) => `${paperNo(c)} dated ${c.challan_date.split("-").reverse().join("-")}`))),
    lines: ((i.sales_invoice_lines ?? []) as any[]).sort((a, b) => a.line_no - b.line_no).map((l) => ({
      line_no: l.line_no, product: l.products?.name ?? "", hsn_code: l.hsn_code, batch_number: l.batch_number, expiry_date: l.expiry_date,
      location: l.locations?.name ?? i.locations?.name ?? null, qty: Number(l.qty), free_qty: Number(l.free_qty ?? 0),
      unit_of_measure: l.unit_of_measure, unit_price: Number(l.unit_price), mrp: l.mrp == null ? null : Number(l.mrp),
      discount_amount: Number(l.discount_amount ?? 0), taxable_amount: Number(l.taxable_amount), gst_rate: Number(l.gst_rate),
      cgst_amount: Number(l.cgst_amount ?? 0), sgst_amount: Number(l.sgst_amount ?? 0), igst_amount: Number(l.igst_amount ?? 0),
      line_total: Number(l.line_total),
    })),
  };
  /* eslint-enable @typescript-eslint/no-explicit-any */
}

// ─── Send by WhatsApp / email: what the message needs (nothing is sent from the server) ───
export async function getInvoiceSendInfo(invoiceId: string): Promise<{ info?: InvoiceSendInfo; error?: string }> {
  if (!z.string().uuid().safeParse(invoiceId).success) return { error: "Invoice not found." };
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const [{ data: inv, error }, { data: org, error: oErr }] = await Promise.all([
      supabase.from("sales_invoices")
        .select(`invoice_number, invoice_date, status, sale_type, is_counter_memo, net_receivable, outstanding_amount, due_date,
                 customer_name, customer_phone, bill_to_name, parties!sales_invoices_customer_id_fkey(display_name, name, phone, alt_phone, email)`)
        .eq("id", invoiceId).eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).maybeSingle(),
      supabase.from("organisations").select("legal_name, trade_name").eq("id", ctx.organisationId).maybeSingle(),
    ]);
    if (error) throw new Error(error.message);
    if (oErr) throw new Error(oErr.message);
    if (!inv) return { error: "Invoice not found." };
    if (inv.status !== "POSTED") return { error: "Only a posted invoice can be sent to the customer." };
    const p = inv.parties as unknown as { display_name: string | null; name: string; phone: string | null; alt_phone: string | null; email: string | null } | null;
    const amount = Number(inv.net_receivable);
    return { info: {
      invoiceNumber: inv.invoice_number, invoiceDate: inv.invoice_date, isMemo: !!inv.is_counter_memo, isCash: inv.sale_type === "CASH",
      amount, balance: Number(inv.outstanding_amount ?? amount), dueDate: inv.due_date,
      customerName: inv.bill_to_name ?? p?.display_name ?? p?.name ?? inv.customer_name,
      companyName: org?.trade_name || org?.legal_name || "",
      phones: [inv.customer_phone, p?.phone, p?.alt_phone].filter((x): x is string => !!x), email: p?.email || null,
    } };
  } catch (err) {
    return { error: dbErrorMessage(err, "Could not load the invoice.") };
  }
}
