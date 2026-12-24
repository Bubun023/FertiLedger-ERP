"use server";

// Purchase returns / debit notes to suppliers (migration 069).
// Users create DRAFT debit notes against a POSTED purchase invoice; post_purchase_return() posts them atomically
// (stock out of the invoice's batch when goods go back, ITC reversed, supplier debited, invoice outstanding reduced).
// Product, HSN, unit and GST rate always come from the invoice line, never from the browser.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { computeLine, sumLines, round2 } from "@/lib/gst";
import { DEBIT_NOTE_TYPES } from "@/lib/debit-notes";


export interface DebitNoteRow {
  id: string; return_number: string; return_date: string; status: string;
  return_type: string; return_reason: string; goods_returned: boolean;
  debit_note_number: string | null;
  supplier_id: string; supplier_name: string | null;
  original_invoice_id: string; invoice_number: string | null; supplier_invoice_no: string | null;
  location_name: string | null;
  taxable_amount: number; cgst_amount: number; sgst_amount: number; igst_amount: number; total_amount: number;
  posted_at: string | null;
}

export interface DebitNoteInvoice {
  id: string; invoice_number: string; supplier_invoice_no: string | null; invoice_date: string;
  supplier_id: string; supplier_name: string | null; is_interstate: boolean; is_reverse_charge: boolean;
  received_at_location: string | null; net_payable: number; outstanding_amount: number;
}

export interface ReturnableLine {
  invoice_line_id: string; line_no: number; product_id: string; product_name: string; hsn_code: string | null;
  unit_of_measure: string; unit_price: number; gst_rate: number; batch_id: string | null; batch_number: string | null;
  bought_qty: number; returned_qty: number; debited_value: number; taxable_amount: number;
}

const n = (v: unknown) => Number(v ?? 0) || 0;

export async function getPurchaseReturns(): Promise<DebitNoteRow[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("purchase_returns")
    .select(`id, return_number, return_date, status, return_type, return_reason, goods_returned, debit_note_number,
             supplier_id, parties(name), original_invoice_id, purchase_invoices(invoice_number, supplier_invoice_no),
             locations(name), taxable_amount, cgst_amount, sgst_amount, igst_amount, total_amount, posted_at`)
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
    .order("return_date", { ascending: false }).order("created_at", { ascending: false }).limit(300);
  if (error) throw new Error(error.message);
  /* eslint-disable @typescript-eslint/no-explicit-any */
  return (data ?? []).map((r: any) => ({
    id: r.id, return_number: r.return_number, return_date: r.return_date, status: r.status,
    return_type: r.return_type, return_reason: r.return_reason, goods_returned: !!r.goods_returned,
    debit_note_number: r.debit_note_number ?? null,
    supplier_id: r.supplier_id, supplier_name: r.parties?.name ?? null,
    original_invoice_id: r.original_invoice_id,
    invoice_number: r.purchase_invoices?.invoice_number ?? null, supplier_invoice_no: r.purchase_invoices?.supplier_invoice_no ?? null,
    location_name: r.locations?.name ?? null,
    taxable_amount: n(r.taxable_amount), cgst_amount: n(r.cgst_amount), sgst_amount: n(r.sgst_amount),
    igst_amount: n(r.igst_amount), total_amount: n(r.total_amount), posted_at: r.posted_at ?? null,
  }));
}

/** Posted purchase invoices a debit note can be raised against. */
export async function getDebitNoteInvoices(): Promise<DebitNoteInvoice[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("purchase_invoices")
    .select("id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, parties(name), is_interstate, is_reverse_charge, received_at_location, net_payable, outstanding_amount")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("status", "POSTED")
    .order("invoice_date", { ascending: false }).limit(1000);
  if (error) throw new Error(error.message);
  return (data ?? []).map((r: any) => ({
    id: r.id, invoice_number: r.invoice_number, supplier_invoice_no: r.supplier_invoice_no ?? null, invoice_date: r.invoice_date,
    supplier_id: r.supplier_id, supplier_name: r.parties?.name ?? null,
    is_interstate: !!r.is_interstate, is_reverse_charge: !!r.is_reverse_charge,
    received_at_location: r.received_at_location ?? null, net_payable: n(r.net_payable), outstanding_amount: n(r.outstanding_amount),
  }));
  /* eslint-enable @typescript-eslint/no-explicit-any */
}

export async function getPurchaseReturnableLines(invoiceId: string): Promise<ReturnableLine[]> {
  if (!z.string().uuid().safeParse(invoiceId).success) return [];
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("vw_purchase_returnable_lines")
    .select("invoice_line_id, line_no, product_id, product_name, hsn_code, unit_of_measure, unit_price, gst_rate, batch_id, batch_number, bought_qty, returned_qty, debited_value, taxable_amount")
    .eq("invoice_id", invoiceId).eq("organisation_id", ctx.organisationId).order("line_no");
  if (error) throw new Error(error.message);
  return (data ?? []).map((r) => ({
    ...r, unit_price: n(r.unit_price), gst_rate: n(r.gst_rate), bought_qty: n(r.bought_qty), returned_qty: n(r.returned_qty),
    debited_value: n(r.debited_value), taxable_amount: n(r.taxable_amount),
  })) as ReturnableLine[];
}

const DebitNoteSchema = z.object({
  original_invoice_id: z.string().uuid("Choose the purchase invoice"),
  return_date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Date required"),
  goods_returned: z.boolean(),
  return_from_location: z.string().uuid().optional().or(z.literal("")),
  return_type: z.enum(DEBIT_NOTE_TYPES),
  return_reason: z.string().trim().min(3, "Give the reason"),
  debit_note_number: z.string().trim().max(100).optional().or(z.literal("")),
  narration: z.string().trim().max(1000).optional().or(z.literal("")),
  lines: z.array(z.object({
    invoice_line_id: z.string().uuid(),
    qty: z.number().positive("Quantity must be more than zero"),
    unit_price: z.number().positive("Rate must be more than zero"),
  })).min(1, "Add at least one line"),
}).refine((d) => !d.goods_returned || !!d.return_from_location, {
  message: "Choose the location the goods go back from", path: ["return_from_location"],
});
export type DebitNoteInput = z.input<typeof DebitNoteSchema>;

export async function createPurchaseReturn(input: DebitNoteInput): Promise<{ success: boolean; error?: string; id?: string; number?: string }> {
  try {
    const parsed = DebitNoteSchema.safeParse(input);
    if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? "Invalid debit note" };
    const d = parsed.data;
    const supabase = createClient();
    const ctx = await getUserContext();

    const { data: inv, error: invErr } = await supabase.from("purchase_invoices")
      .select("id, invoice_number, invoice_date, status, supplier_id, supplier_gstin, is_interstate")
      .eq("id", d.original_invoice_id).eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).maybeSingle();
    if (invErr) throw new Error(invErr.message);
    if (!inv || inv.status !== "POSTED") return { success: false, error: "The purchase invoice must be posted." };
    if (d.return_date < inv.invoice_date) return { success: false, error: `A debit note cannot be dated before the invoice (${inv.invoice_date}).` };

    const avail = await getPurchaseReturnableLines(d.original_invoice_id);
    const byId = new Map(avail.map((l) => [l.invoice_line_id, l]));
    const seen = new Set<string>();
    for (const l of d.lines) {
      const src = byId.get(l.invoice_line_id);
      if (!src) return { success: false, error: "A line does not belong to this invoice." };
      if (seen.has(l.invoice_line_id)) return { success: false, error: `"${src.product_name}" appears twice.` };
      seen.add(l.invoice_line_id);
      if (d.goods_returned && l.qty > src.bought_qty - src.returned_qty + 1e-9) {
        return { success: false, error: `"${src.product_name}": only ${src.bought_qty - src.returned_qty} can still be returned.` };
      }
    }

    const isInterstate = !!inv.is_interstate;
    const calcs = d.lines.map((l) => computeLine({ qty: l.qty, unitPrice: l.unit_price, gstRate: byId.get(l.invoice_line_id)!.gst_rate, isInterstate }));
    const tot = sumLines(calcs);
    const total = round2(tot.taxable + tot.cgst + tot.sgst + tot.igst);

    const { data: num, error: numErr } = await supabase.rpc("generate_pr_number",
      { p_tenant_id: ctx.tenantId, p_organisation_id: ctx.organisationId, p_date: d.return_date });
    if (numErr) throw new Error(numErr.message);

    const { data: head, error: hErr } = await supabase.from("purchase_returns").insert([{
      tenant_id: ctx.tenantId, organisation_id: ctx.organisationId, branch_id: ctx.branchId,
      return_number: num as string, return_date: d.return_date,
      original_invoice_id: inv.id, supplier_id: inv.supplier_id, supplier_gstin: inv.supplier_gstin ?? null,
      goods_returned: d.goods_returned, return_from_location: d.goods_returned ? d.return_from_location : null,
      return_type: d.return_type, return_reason: d.return_reason,
      debit_note_number: d.debit_note_number || null, narration: d.narration || null,
      taxable_amount: tot.taxable, cgst_amount: tot.cgst, sgst_amount: tot.sgst, igst_amount: tot.igst, total_amount: total,
      status: "DRAFT", created_by: ctx.userId,
    }]).select("id, return_number").single();
    if (hErr || !head) throw new Error(hErr?.message ?? "Could not save the debit note.");

    const rows = d.lines.map((l, i) => {
      const src = byId.get(l.invoice_line_id)!, c = calcs[i];
      return {
        return_id: head.id, tenant_id: ctx.tenantId, invoice_line_id: l.invoice_line_id,
        product_id: src.product_id, hsn_code: src.hsn_code, batch_id: d.goods_returned ? src.batch_id : null,
        return_qty: l.qty, unit_of_measure: src.unit_of_measure, unit_price: l.unit_price,
        taxable_amount: c.taxable, gst_rate: src.gst_rate, gst_amount: round2(c.cgst + c.sgst + c.igst),
        cgst_amount: c.cgst, sgst_amount: c.sgst, igst_amount: c.igst, line_total: c.lineTotal,
      };
    });
    const { error: lErr } = await supabase.from("purchase_return_lines").insert(rows);
    if (lErr) {
      await supabase.from("purchase_returns").update({ status: "CANCELLED", cancelled_at: new Date().toISOString() })
        .eq("id", head.id).eq("tenant_id", ctx.tenantId);
      throw new Error("Could not save the debit note lines: " + lErr.message);
    }

    await writeAuditLog({ ctx, action: "INSERT", tableName: "purchase_returns", recordId: head.id,
      newValues: { return_number: head.return_number, invoice: inv.invoice_number, goods_returned: d.goods_returned, total } });
    revalidatePath("/purchases/returns");
    return { success: true, id: head.id, number: head.return_number };
  } catch (err) {
    return { success: false, error: err instanceof Error ? err.message : "Could not save the debit note." };
  }
}

export async function postPurchaseReturn(id: string): Promise<{ success: boolean; error?: string }> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const { error } = await supabase.rpc("post_purchase_return", { p_return_id: id });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "POST", tableName: "purchase_returns", recordId: id, newValues: { status: "POSTED" } });
    revalidatePath("/purchases/returns");
    revalidatePath("/purchases/invoices");
    revalidatePath("/inventory/ledger");
    return { success: true };
  } catch (err) {
    return { success: false, error: err instanceof Error ? err.message : "Could not post the debit note." };
  }
}

export async function cancelPurchaseReturn(id: string): Promise<{ success: boolean; error?: string }> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.from("purchase_returns")
      .update({ status: "CANCELLED", cancelled_at: new Date().toISOString(), updated_by: ctx.userId })
      .eq("id", id).eq("tenant_id", ctx.tenantId).eq("status", "DRAFT").select("id");
    if (error) throw new Error(error.message);
    if (!data?.length) return { success: false, error: "Only a draft debit note can be cancelled." };
    await writeAuditLog({ ctx, action: "CANCEL", tableName: "purchase_returns", recordId: id, newValues: { status: "CANCELLED" } });
    revalidatePath("/purchases/returns");
    return { success: true };
  } catch (err) {
    return { success: false, error: err instanceof Error ? err.message : "Could not cancel the debit note." };
  }
}
