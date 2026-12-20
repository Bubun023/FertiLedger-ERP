"use server";
// Phase B: statutory fertilizer ledger, physical counts, iFMS stock statements and the
// four-way reconciliation with its exception register (migration 059).
// Every write goes through a SECURITY DEFINER function; nothing here changes stock.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";

const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Pick a date");

// ─── Statutory ledger ─────────────────────────────────────────
export interface FertLedgerRow {
  product_id: string; product_name: string; product_code: string | null; category: string;
  manufacturer: string | null; grade: string | null; is_subsidised: boolean;
  pack_size: number | null; pack_uom: string | null; uom: string;
  location_id: string | null; location_name: string | null; location_kind: string;
  batch_id: string | null; batch_number: string | null;
  opening: number; receipt_own: number; receipt_cf: number; opening_entry: number; transfer_in: number;
  sale_wholesale: number; sale_retail: number; sale_farmer: number; sale_other: number;
  sales_return: number; purchase_return: number; transfer_out: number;
  damaged: number; expired: number; shortage: number; excess: number; other_in: number; other_out: number;
  closing: number;
}

export async function getFertLedger(from: string, to: string, allCategories = false): Promise<FertLedgerRow[]> {
  const p = z.object({ from: isoDate, to: isoDate }).safeParse({ from, to });
  if (!p.success || to < from) throw new Error("Choose a valid period.");
  await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("rpt_fert_ledger", { p_from: from, p_to: to, p_all_categories: allCategories });
  if (error) throw new Error(`Statutory ledger error: ${error.message}`);
  return (data ?? []) as FertLedgerRow[];
}

// ─── Physical counts ──────────────────────────────────────────
export interface PhysicalCount {
  id: string; count_date: string; counted_qty: number; book_qty: number; variance_qty: number; remarks: string | null;
  created_at: string;
  locations: { name: string } | null;
  products: { name: string; unit_of_measure: string } | null;
  batch_register: { batch_number: string } | null;
}

export async function getPhysicalCounts(): Promise<PhysicalCount[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase
    .from("agri_physical_counts")
    .select("id,count_date,counted_qty,book_qty,variance_qty,remarks,created_at,locations(name),products(name,unit_of_measure),batch_register(batch_number)")
    .eq("organisation_id", ctx.organisationId)
    .order("count_date", { ascending: false }).order("created_at", { ascending: false })
    .limit(300);
  if (error) throw new Error(`Physical counts error: ${error.message}`);
  return (data ?? []) as unknown as PhysicalCount[];
}

const CountSchema = z.object({
  locationId: z.string().uuid("Choose a location"),
  productId:  z.string().uuid("Choose a product"),
  batchId:    z.string().uuid().optional().or(z.literal("")),
  countDate:  isoDate,
  counted:    z.number({ invalid_type_error: "Enter the counted quantity" }).min(0, "Quantity cannot be negative").max(1e9),
  remarks:    z.string().max(500).optional(),
});

export async function recordPhysicalCount(input: z.infer<typeof CountSchema>) {
  const p = CountSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid count" };
  const d = p.data;
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("record_physical_count", {
    p_location: d.locationId, p_product: d.productId, p_batch: d.batchId || null,
    p_count_date: d.countDate, p_counted: d.counted, p_remarks: d.remarks || null,
  });
  if (error) return { success: false as const, error: error.message };
  const row = data as { id: string; book_qty: number; variance_qty: number };
  await writeAuditLog({ ctx, action: "PHYSICAL_COUNT", tableName: "agri_physical_counts", recordId: row.id,
    newValues: { counted: d.counted, book: row.book_qty } });
  revalidatePath("/agri/physical-counts");
  return { success: true as const, bookQty: Number(row.book_qty), variance: Number(row.variance_qty) };
}

// ─── iFMS stock statements ────────────────────────────────────
export interface IfmsStatement {
  id: string; fms_dealer_id: string; period_from: string; period_to: string; filename: string | null;
  qty_unit: "ERP" | "MT"; total_lines: number; mapped_lines: number; unmapped_lines: number; created_at: string;
}
export interface IfmsStockLine {
  id: string; line_no: number; fms_product_code: string | null; product_name: string | null; warehouse_code: string | null;
  raw_opening: number | null; raw_receipts: number | null; raw_sales: number | null; raw_closing: number | null;
  opening_qty: number | null; receipt_qty: number | null; sale_qty: number | null; closing_qty: number | null;
  factor: number | null; map_status: string; note: string | null;
  products: { name: string; unit_of_measure: string } | null;
  locations: { name: string } | null;
}

export async function getIfmsStatements(): Promise<IfmsStatement[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("ifms_stock_statements").select("*")
    .eq("organisation_id", ctx.organisationId).order("created_at", { ascending: false }).limit(100);
  if (error) throw new Error(`iFMS statements error: ${error.message}`);
  return (data ?? []) as IfmsStatement[];
}

export async function getIfmsStatementLines(statementId: string): Promise<IfmsStockLine[]> {
  if (!z.string().uuid().safeParse(statementId).success) throw new Error("Statement not found.");
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data: st } = await supabase.from("ifms_stock_statements").select("id")
    .eq("id", statementId).eq("organisation_id", ctx.organisationId).maybeSingle();
  if (!st) throw new Error("Statement not found.");
  const { data, error } = await supabase.from("ifms_stock_lines")
    .select("*,products(name,unit_of_measure),locations(name)")
    .eq("statement_id", statementId).order("line_no").limit(20000);
  if (error) throw new Error(`Statement lines error: ${error.message}`);
  return (data ?? []) as unknown as IfmsStockLine[];
}

const StatementSchema = z.object({
  filename:   z.string().max(200).optional().or(z.literal("")),
  dealerId:   z.string().trim().min(1, "iFMS dealer ID is required").max(50),
  periodFrom: isoDate,
  periodTo:   isoDate,
  qtyUnit:    z.enum(["ERP", "MT"]),
  lines: z.array(z.object({
    product_code: z.string().min(1).max(50),
    product_name: z.string().max(200).optional(),
    warehouse:    z.string().max(50).optional(),
    opening:      z.number().min(0).max(1e12).optional(),
    receipts:     z.number().min(0).max(1e12).optional(),
    sales:        z.number().min(0).max(1e12).optional(),
    closing:      z.number().min(0).max(1e12),
  })).min(1, "The file contains no stock lines").max(20000, "Too many lines (max 20,000 per statement)"),
});
export type IfmsStatementInput = z.infer<typeof StatementSchema>;

export async function importIfmsStatement(input: IfmsStatementInput) {
  const p = StatementSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid statement" };
  const d = p.data;
  if (d.periodTo < d.periodFrom) return { success: false as const, error: "The period ends before it starts." };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("import_ifms_stock", {
    p_organisation_id: ctx.organisationId, p_filename: d.filename || null, p_dealer_id: d.dealerId,
    p_period_from: d.periodFrom, p_period_to: d.periodTo, p_qty_unit: d.qtyUnit, p_lines: d.lines,
  });
  if (error) return { success: false as const, error: error.message };
  const st = data as IfmsStatement;
  await writeAuditLog({ ctx, action: "IFMS_STOCK_IMPORT", tableName: "ifms_stock_statements", recordId: st.id,
    newValues: { lines: st.total_lines, mapped: st.mapped_lines, dealer: d.dealerId } });
  revalidatePath("/agri/ifms-stock");
  return { success: true as const, statement: st };
}

// ─── Reconciliation ───────────────────────────────────────────
export interface ReconRun {
  id: string; period_from: string; period_to: string; ifms_statement_id: string | null; fms_import_batch_id: string | null;
  products_checked: number; exceptions: number; gl_stock_value: number | null; subledger_stock_value: number | null; created_at: string;
}
export interface ReconLine {
  id: string; product_id: string;
  erp_opening: number; erp_receipts: number; erp_sales: number; erp_losses: number; erp_in_transit: number; erp_closing: number;
  stock_value: number; physical_qty: number | null; physical_book_qty: number | null;
  gst_purchase_qty: number; gst_sales_qty: number;
  ifms_opening: number | null; ifms_receipts: number | null; ifms_sales: number | null; ifms_closing: number | null;
  pos_qty: number | null; erp_subsidised_qty: number; exception_count: number;
  products: { name: string; unit_of_measure: string } | null;
}
export interface ReconException {
  id: string; exception_type: string; source: string; reference: string | null;
  erp_value: number | null; other_value: number | null; difference: number | null; detail: string;
  status: "OPEN" | "RESOLVED" | "ACCEPTED"; resolution_note: string | null; resolved_at: string | null;
  products: { name: string } | null; locations: { name: string } | null;
}

export async function getReconRuns(): Promise<ReconRun[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("agri_recon_runs").select("*")
    .eq("organisation_id", ctx.organisationId).order("created_at", { ascending: false }).limit(50);
  if (error) throw new Error(`Reconciliation runs error: ${error.message}`);
  return (data ?? []) as ReconRun[];
}

export async function getReconDetail(runId: string): Promise<{ lines: ReconLine[]; exceptions: ReconException[] }> {
  if (!z.string().uuid().safeParse(runId).success) throw new Error("Reconciliation not found.");
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data: run } = await supabase.from("agri_recon_runs").select("id")
    .eq("id", runId).eq("organisation_id", ctx.organisationId).maybeSingle();
  if (!run) throw new Error("Reconciliation not found.");
  const [lines, exc] = await Promise.all([
    supabase.from("agri_recon_lines").select("*,products(name,unit_of_measure)").eq("run_id", runId).limit(5000),
    supabase.from("agri_recon_exceptions").select("*,products(name),locations(name)").eq("run_id", runId)
      .order("source").order("exception_type").limit(10000),
  ]);
  if (lines.error) throw new Error(`Reconciliation lines error: ${lines.error.message}`);
  if (exc.error) throw new Error(`Exceptions error: ${exc.error.message}`);
  const sorted = ((lines.data ?? []) as unknown as ReconLine[]).sort((a, b) => (a.products?.name ?? "").localeCompare(b.products?.name ?? ""));
  return { lines: sorted, exceptions: (exc.data ?? []) as unknown as ReconException[] };
}

const RunSchema = z.object({
  from: isoDate, to: isoDate,
  ifmsStatementId: z.string().uuid().optional().or(z.literal("")),
  fmsBatchId: z.string().uuid().optional().or(z.literal("")),
});

export async function runReconciliation(input: z.infer<typeof RunSchema>) {
  const p = RunSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid period" };
  const d = p.data;
  if (d.to < d.from) return { success: false as const, error: "The period ends before it starts." };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("run_agri_reconciliation", {
    p_organisation_id: ctx.organisationId, p_from: d.from, p_to: d.to,
    p_ifms_statement_id: d.ifmsStatementId || null, p_fms_batch_id: d.fmsBatchId || null,
  });
  if (error) return { success: false as const, error: error.message };
  const run = data as ReconRun;
  await writeAuditLog({ ctx, action: "AGRI_RECONCILIATION", tableName: "agri_recon_runs", recordId: run.id,
    newValues: { from: d.from, to: d.to, exceptions: run.exceptions } });
  revalidatePath("/agri/reconciliation");
  return { success: true as const, run };
}

export async function resolveReconException(id: string, status: "RESOLVED" | "ACCEPTED", note: string) {
  const p = z.object({
    id: z.string().uuid(), status: z.enum(["RESOLVED", "ACCEPTED"]),
    note: z.string().trim().min(10, "Write a note of at least 10 characters").max(1000),
  }).safeParse({ id, status, note });
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid input" };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("resolve_agri_exception", { p_id: p.data.id, p_status: p.data.status, p_note: p.data.note });
  if (error) return { success: false as const, error: error.message };
  await writeAuditLog({ ctx, action: "AGRI_EXCEPTION_" + p.data.status, tableName: "agri_recon_exceptions", recordId: p.data.id,
    newValues: { note: p.data.note } });
  revalidatePath("/agri/reconciliation");
  return { success: true as const, exception: data as ReconException };
}
