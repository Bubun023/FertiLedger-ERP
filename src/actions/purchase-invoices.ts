"use server";

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { addDays, computePurchaseLine, purchaseTotals } from "@/lib/purchase-line";
import { amendEntry, editOf } from "@/lib/entries-server";
import { billFilters, type BillList } from "@/lib/purchase-list";
import { readPage } from "@/lib/read-page";
import type { RawFilters } from "@/lib/voucher-list";

// ─── Zod Schemas ──────────────────────────────────────────────
const InvoiceLineSchema = z.object({
  id:              z.string().uuid().nullish(),      // the item it corrects (migration 084)
  product_id:       z.string().uuid("Select a product"),
  po_line_id:       z.string().uuid().optional().or(z.literal("")),
  description:      z.string().max(500).optional().or(z.literal("")),
  hsn_code:         z.string().min(1, "HSN code is required"),
  batch_number:     z.string().max(100).optional().or(z.literal("")),
  manufacture_date: z.string().optional().or(z.literal("")),
  expiry_date:      z.string().optional().or(z.literal("")),
  received_qty:     z.number().min(0.001, "Quantity must be > 0"),
  free_qty:         z.number().min(0).default(0),
  unit_of_measure:  z.string().min(1, "UoM is required"),
  unit_price:       z.number().min(0),
  discount_percent: z.number().min(0).max(100).default(0),
  // how the item was typed (migration 097); without these it is a plain percent before GST
  discount_type:    z.enum(["PERCENT", "AMOUNT"]).default("PERCENT"),
  // every discount comes off before GST (client, 2027-01-01); the column of 097 always holds BEFORE_TAX now
  discount_basis:   z.literal("BEFORE_TAX", { errorMap: () => ({ message: "a discount is taken before GST. Refresh the page and enter it again." }) }).default("BEFORE_TAX"),
  discount_value:   z.number().min(0, "Discount cannot be negative").nullish(),
  entered_total:    z.number().min(0, "Total cannot be negative").nullish(),
  total_basis:      z.enum(["BEFORE_TAX", "AFTER_TAX"]).default("AFTER_TAX"),
  round_mode:       z.enum(["NONE", "AUTO", "MANUAL"]).default("NONE"),
  round_off:        z.number().default(0),
  gst_rate:         z.number().min(0).max(28).default(0),
});

const InvoiceHeaderSchema = z.object({
  supplier_id:          z.string().uuid("Select a supplier"),
  supplier_type:        z.enum(["REGISTERED","COMPOSITION","UNREGISTERED","IMPORT","SEZ"]).default("REGISTERED"),
  invoice_date:         z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Invalid date"),
  supplier_invoice_no:  z.string().max(50).optional().or(z.literal("")),
  supplier_invoice_date:z.string().optional().or(z.literal("")),
  po_id:                z.string().uuid().optional().or(z.literal("")),
  received_at_location: z.string().uuid("Select a receive location"),
  place_of_supply:      z.string().length(2).optional().or(z.literal("")),
  is_interstate:        z.boolean().default(false),
  is_reverse_charge:    z.boolean().default(false),
  payment_terms_days:   z.number().int().min(0).max(365).default(0),
  other_charges:        z.number().min(0).default(0),
  round_off:            z.number().default(0),          // of the whole invoice; the items have their own
  round_mode:           z.enum(["NONE", "AUTO", "MANUAL"]).default("MANUAL"),
  narration:            z.string().max(1000).optional().or(z.literal("")),
});

export type PIFormState = {
  success?: boolean;
  error?: string;
  fieldErrors?: Record<string, string[]>;
  invoiceId?: string;
  invoiceNumber?: string;
  /** a correction: money of payments that no longer fits the invoice */
  corrected?: boolean;
  freed?: number;
};

// ─── Create Purchase Invoice (DRAFT) ─────────────────────────
// With "entry_id" in the form the invoice of that id is corrected instead (posted ones too: migration 084).
export async function createPurchaseInvoice(
  _prev: PIFormState,
  formData: FormData
): Promise<PIFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const rawHeader = {
      supplier_id:           formData.get("supplier_id") as string,
      supplier_type:         (formData.get("supplier_type") as string) || "REGISTERED",
      invoice_date:          formData.get("invoice_date") as string,
      supplier_invoice_no:   (formData.get("supplier_invoice_no") as string) || "",
      supplier_invoice_date: (formData.get("supplier_invoice_date") as string) || "",
      po_id:                 (formData.get("po_id") as string) || "",
      received_at_location:  formData.get("received_at_location") as string,
      place_of_supply:       (formData.get("place_of_supply") as string) || "",
      is_interstate:         formData.get("is_interstate") === "true",
      is_reverse_charge:     formData.get("is_reverse_charge") === "true",
      payment_terms_days:    Number(formData.get("payment_terms_days") || 0),
      other_charges:         Number(formData.get("other_charges") || 0),
      round_off:             Number(formData.get("round_off") || 0),
      round_mode:            (formData.get("round_mode") as string) || "MANUAL",
      narration:             (formData.get("narration") as string) || "",
    };

    const parsedHeader = InvoiceHeaderSchema.safeParse(rawHeader);
    if (!parsedHeader.success) {
      return { fieldErrors: parsedHeader.error.flatten().fieldErrors };
    }

    const linesJson = formData.get("lines") as string;
    let rawLines: unknown[];
    try { rawLines = JSON.parse(linesJson); }
    catch { return { error: "Invalid line items." }; }

    if (!Array.isArray(rawLines) || rawLines.length === 0) {
      return { error: "At least one line item is required." };
    }

    const parsedLines = z.array(InvoiceLineSchema).safeParse(rawLines);
    if (!parsedLines.success) {
      return { error: "Line validation: " + parsedLines.error.issues[0]?.message };
    }

    const lines = parsedLines.data;
    const h = parsedHeader.data;
    const isInterstate = h.is_interstate;

    const tooMuch = lines.findIndex((l) => l.discount_type === "PERCENT" && (l.discount_value ?? 0) > 100);
    if (tooMuch >= 0) return { error: `Item ${tooMuch + 1}: a discount cannot be more than 100%.` };

    // Server-side financial calculations (see lib/purchase-line.ts; the form shows the same figures)
    const calcs = lines.map((line) => computePurchaseLine({
      qty: line.received_qty, unitPrice: line.unit_price, gstRate: line.gst_rate, isInterstate, isRcm: h.is_reverse_charge,
      discountType: line.discount_type, discountValue: line.discount_value ?? line.discount_percent,
      enteredTotal: line.entered_total, totalBasis: line.total_basis, roundMode: line.round_mode, roundOff: line.round_off,
    }));
    // Under reverse charge the supplier's bill carries no GST: we owe the supplier the value only and pay the
    // GST to the government ourselves (posting books it as output tax + ITC). migration 069 checks this.
    const tot = purchaseTotals(calcs, { otherCharges: h.other_charges, isRcm: h.is_reverse_charge, roundMode: h.round_mode, roundOff: h.round_off });
    if (tot.error) return { error: tot.error };
    const netPayable = tot.net;

    const computedLines = lines.map((line, i) => {
      const c = calcs[i];
      // Landing cost = taxable / qty
      const landingCost = c.taxable / line.received_qty;

      return {
        tenant_id:            ctx.tenantId,
        line_no:              i + 1,
        po_line_id:           line.po_line_id || null,
        product_id:           line.product_id,
        description:          line.description || null,
        hsn_code:             line.hsn_code,
        batch_number:         line.batch_number || null,
        manufacture_date:     line.manufacture_date || null,
        expiry_date:          line.expiry_date || null,
        received_qty:         line.received_qty,
        free_qty:             line.free_qty,
        unit_of_measure:      line.unit_of_measure,
        unit_price:           c.unitPrice,
        discount_type:        line.discount_type,
        discount_basis:       line.discount_basis,
        discount_value:       line.discount_value ?? line.discount_percent,
        entered_total:        line.entered_total ?? null,
        total_basis:          line.total_basis,
        round_off:            c.roundOff,
        round_off_auto:       line.round_mode === "AUTO",
        // in percent of the price before GST, also when it was typed in rupees
        discount_percent:     c.gross > 0 ? Math.round((c.discount / c.gross) * 10000) / 100 : 0,
        discount_amount:      c.discount,
        taxable_amount:       c.taxable,
        gst_rate:             line.gst_rate,
        cgst_rate:            c.cgstRate,
        sgst_rate:            c.sgstRate,
        igst_rate:            c.igstRate,
        cgst_amount:          c.cgst,
        sgst_amount:          c.sgst,
        igst_amount:          c.igst,
        cess_amount:          0,
        line_total:           c.lineTotal,
        landing_cost_per_unit: Math.round(landingCost * 10000) / 10000,
      };
    });

    // Due date: the day picked or typed as days; 0 days = the invoice date itself when the form says so (due on receipt)
    const dueDate = h.payment_terms_days > 0 || formData.get("due_date") ? addDays(h.invoice_date, h.payment_terms_days) || null : null;

    const values = {
      invoice_date:          h.invoice_date,
      supplier_invoice_no:   h.supplier_invoice_no || null,
      supplier_invoice_date: h.supplier_invoice_date || null,
      supplier_id:           h.supplier_id,
      supplier_type:         h.supplier_type,
      received_at_location:  h.received_at_location,
      place_of_supply:       h.place_of_supply || null,
      is_interstate:         isInterstate,
      is_reverse_charge:     h.is_reverse_charge,
      payment_terms_days:    h.payment_terms_days,
      due_date:              dueDate,
      gross_amount:          tot.gross,
      total_discount:        tot.discount,
      taxable_amount:        tot.taxable,
      cgst_amount:           tot.cgst,
      sgst_amount:           tot.sgst,
      igst_amount:           tot.igst,
      other_charges:         h.other_charges,
      round_off:             tot.roundOff,          // items + whole invoice
      round_off_auto:        h.round_mode === "AUTO",
      net_payable:           netPayable,
      narration:             h.narration || null,
    };
    const edit = editOf(formData);
    if (edit) {
      const res = await amendEntry("purchase_invoices", edit, values, computedLines.map((l, i) => ({ ...l, id: lines[i].id ?? null })));
      revalidatePath("/purchases/invoices");
      return { success: true, invoiceId: edit.id, invoiceNumber: res.number, corrected: true, freed: res.freed };
    }

    // Generate invoice number
    const { data: piNumData } = await supabase.rpc("generate_pi_number", {
      p_tenant_id:       ctx.tenantId,
      p_organisation_id: ctx.organisationId,
    });
    const invoiceNumber = piNumData as string;

    // Insert header
    const { data: pi, error: piErr } = await supabase
      .from("purchase_invoices")
      .insert([{
        tenant_id:             ctx.tenantId,
        organisation_id:       ctx.organisationId,
        branch_id:             ctx.branchId,
        invoice_number:        invoiceNumber,
        ...values,
        po_id:                 h.po_id || null,
        cess_amount:           0,
        status:                "DRAFT",
        created_by:            ctx.userId,
      }])
      .select("id, invoice_number")
      .single();

    if (piErr || !pi) throw new Error(piErr?.message ?? "Failed to create invoice.");

    // Insert lines
    const lineInserts = computedLines.map((l) => ({ ...l, invoice_id: pi.id }));
    const { error: lineErr } = await supabase.from("purchase_invoice_lines").insert(lineInserts);
    if (lineErr) throw new Error("Invoice created but lines failed: " + lineErr.message);

    await writeAuditLog({
      ctx, action: "INSERT", tableName: "purchase_invoices",
      recordId: pi.id,
      newValues: { invoice_number: pi.invoice_number, supplier_id: h.supplier_id, net_payable: netPayable },
    });

    revalidatePath("/purchases/invoices");
    return { success: true, invoiceId: pi.id, invoiceNumber: pi.invoice_number };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to create purchase invoice." };
  }
}

// ─── Post Purchase Invoice (DRAFT → POSTED) ──────────────────
// This is the critical action: updates stock_ledger + batch_register
export async function postPurchaseInvoice(invoiceId: string): Promise<PIFormState> {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    // One atomic database call: creates/updates batches, writes GRN stock entries,
    // the stock + ITC + creditors journal and marks the invoice POSTED (migration 038).
    const { error } = await supabase.rpc("post_purchase_invoice", { p_invoice_id: invoiceId });
    if (error) throw new Error(error.message);

    await writeAuditLog({
      ctx, action: "POST", tableName: "purchase_invoices",
      recordId: invoiceId, newValues: { status: "POSTED" },
    });

    revalidatePath("/purchases/invoices");
    revalidatePath("/inventory/batches");
    revalidatePath("/inventory/ledger");
    revalidatePath("/accounting/ap");
    return { success: true, invoiceId };
  } catch (err: unknown) {
    return { error: err instanceof Error ? err.message : "Failed to post invoice." };
  }
}

// ─── Get Purchase Invoices ────────────────────────────────────
/** One page of the purchase invoices; search, dates, counts and totals are done by the database (rpt_purchase_invoices). */
export async function getPurchaseInvoices(raw: RawFilters = {}): Promise<BillList> {
  await getUserContext();
  return readPage<BillList>("rpt_purchase_invoices", billFilters(raw));
}

// ─── Get Supplier Payables Summary ───────────────────────────
export async function getSupplierPayables() {
  try {
    const supabase = createClient();
    const ctx = await getUserContext();

    const { data, error } = await supabase
      .from("supplier_payables")
      .select("*")
      .eq("tenant_id", ctx.tenantId)
      .eq("organisation_id", ctx.organisationId)
      .gt("total_outstanding", 0)
      .order("total_outstanding", { ascending: false });

    if (error) throw new Error(error.message);
    return data ?? [];
  } catch (err) {
    console.error("[purchase-invoices] getSupplierPayables:", err);
    return [];
  }
}
