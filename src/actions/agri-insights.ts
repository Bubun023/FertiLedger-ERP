"use server";
// Phase F: agri dashboard, anomaly reports and the subsidy claim-period lock (migration 063).
// Reports are read-only SQL functions (security invoker); every write goes through a SECURITY DEFINER function.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import {
  BREAKDOWN_DIMENSIONS, SUBSIDY_TYPES, defaultPeriod, isIsoDate,
  type AnomalySettings, type BreakdownDimension,
} from "@/lib/agri-insights";

function period(from?: string, to?: string): { p_from: string; p_to: string } {
  const d = defaultPeriod();
  const f = isIsoDate(from) ? from : d.from;
  const t = isIsoDate(to) ? to : d.to;
  if (t < f) throw new Error("The period end is before its start.");
  return { p_from: f, p_to: t };
}

async function report<T>(fn: string, args: Record<string, unknown>, label: string): Promise<T[]> {
  await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw new Error(`${label} error: ${error.message}`);
  return (data ?? []) as T[];
}

// ─── Dashboard ────────────────────────────────────────────────
export interface AgriDashboard {
  stock: { own_qty: number; cf_qty: number; in_transit_qty: number; subsidised_qty: number; unsaleable_qty: number;
           reserved_qty: number; requested_qty: number; value: number };
  farmer_sales: { sales: number; farmers: number; qty: number; amount: number; subsidy: number };
  subsidy: { unclaimed: number; claimed_pending: number };
  invoice_sales: { invoices: number; taxable: number; overrides: number };
  open_items: { recon_exceptions: number; cf_receipts_pending: number; cf_claims_open: number; undelivered: number;
                returns_open: number; licences_expiring: number; licences_expired: number };
  anomalies: { qty_per_acre: number; no_land: number; above_mrp: number; high_quantity: number; frequent: number; duplicates: number };
  settings: AnomalySettings;
}

export async function getAgriDashboard(from?: string, to?: string): Promise<AgriDashboard> {
  await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("rpt_agri_dashboard", period(from, to));
  if (error) throw new Error(`Agri dashboard error: ${error.message}`);
  return data as AgriDashboard;
}

// ─── Anomaly reports ──────────────────────────────────────────
export interface QtyPerAcreRow {
  farmer_id: string; farmer_code: string | null; farmer_name: string; village: string | null; district: string | null;
  acres: number | null; product_id: string; product_name: string; unit_of_measure: string; sales: number; qty: number;
  qty_per_acre: number | null; limit_per_acre: number; flag: "ABOVE_LIMIT" | "NO_LAND_RECORDED" | "OK";
}
export async function getQtyPerAcre(from?: string, to?: string): Promise<QtyPerAcreRow[]> {
  return report<QtyPerAcreRow>("rpt_qty_per_acre", period(from, to), "Quantity per acre");
}

export interface AboveMrpRow {
  source: "FARMER_SALE" | "TAX_INVOICE"; document_id: string; document_no: string; document_date: string; buyer: string | null;
  product_name: string; batch_number: string | null; qty: number; price_incl_tax: number; mrp: number;
  excess_per_unit: number; excess_total: number;
}
export async function getAboveMrp(from?: string, to?: string): Promise<AboveMrpRow[]> {
  return report<AboveMrpRow>("rpt_above_mrp", period(from, to), "Above-MRP report");
}

export interface HighQuantityRow {
  farmer_id: string; farmer_code: string | null; farmer_name: string; village: string | null; acres: number | null;
  product_name: string; unit_of_measure: string; sales: number; qty: number; largest_sale: number; threshold: number;
}
export async function getHighQuantity(from?: string, to?: string): Promise<HighQuantityRow[]> {
  return report<HighQuantityRow>("rpt_high_quantity", period(from, to), "High-quantity report");
}

export interface FrequentBuyerRow {
  farmer_id: string; farmer_code: string | null; farmer_name: string; village: string | null; phone: string | null;
  total_sales: number; max_in_window: number; window_days: number; first_sale: string; last_sale: string; total_qty: number;
}
export async function getFrequentBuyers(from?: string, to?: string): Promise<FrequentBuyerRow[]> {
  return report<FrequentBuyerRow>("rpt_frequent_buyers", period(from, to), "Frequent-buyer report");
}

export interface DuplicateFarmerRow {
  match_type: string; match_key: string; farmers: number; farmer_ids: string[]; farmer_codes: string[]; farmer_names: string[];
}
export async function getDuplicateFarmers(): Promise<DuplicateFarmerRow[]> {
  return report<DuplicateFarmerRow>("rpt_duplicate_farmers", {}, "Duplicate-identity report");
}

export interface BreakdownRow { dimension_value: string; sales: number; farmers: number; qty: number; amount: number; subsidy: number }
export async function getFarmerSalesBreakdown(dimension: BreakdownDimension = "DISTRICT", from?: string, to?: string): Promise<BreakdownRow[]> {
  if (!BREAKDOWN_DIMENSIONS.includes(dimension)) throw new Error("Unknown breakdown.");
  return report<BreakdownRow>("rpt_farmer_sales_breakdown", { ...period(from, to), p_dimension: dimension }, "Farmer sales breakdown");
}

export interface BuyerCategoryRow {
  buyer_category: string; gst_registered: boolean; under_override: boolean; invoices: number; buyers: number; taxable: number; total: number;
}
export async function getSalesByBuyerCategory(from?: string, to?: string): Promise<BuyerCategoryRow[]> {
  return report<BuyerCategoryRow>("rpt_sales_by_buyer_category", period(from, to), "Sales by buyer category");
}

// ─── Thresholds ───────────────────────────────────────────────
export async function getAnomalySettings(): Promise<AnomalySettings> {
  await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("anomaly_settings");
  if (error) throw new Error(`Anomaly settings error: ${error.message}`);
  return data as AnomalySettings;
}

const SettingsSchema = z.object({
  qtyPerAcre:    z.number({ invalid_type_error: "Enter the quantity per acre" }).positive("Must be above zero").max(1e6),
  highQty:       z.number({ invalid_type_error: "Enter the high-quantity threshold" }).positive("Must be above zero").max(1e9),
  frequentCount: z.number().int().min(2, "At least 2 purchases").max(1000),
  frequentDays:  z.number().int().min(1, "At least 1 day").max(366, "At most 366 days"),
});

export async function setAnomalySettings(input: z.infer<typeof SettingsSchema>) {
  const p = SettingsSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid thresholds" };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { error } = await supabase.rpc("set_anomaly_settings", {
    p_qty_per_acre: p.data.qtyPerAcre, p_high_qty: p.data.highQty,
    p_frequent_count: p.data.frequentCount, p_frequent_days: p.data.frequentDays,
  });
  if (error) return { success: false as const, error: error.message };
  await writeAuditLog({ ctx, action: "ANOMALY_SETTINGS", tableName: "organisation_settings", newValues: p.data });
  revalidatePath("/agri/anomalies"); revalidatePath("/agri/dashboard");
  return { success: true as const };
}

// ─── Subsidy claim-period lock ────────────────────────────────
export interface SubsidyPeriodClosure {
  id: string; subsidy_type: string | null; period_from: string; period_to: string; status: "CLOSED" | "REOPENED";
  note: string | null; closed_at: string; reopened_at: string | null; reopen_reason: string | null;
}

export async function getSubsidyPeriodClosures(): Promise<SubsidyPeriodClosure[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase
    .from("subsidy_period_closures")
    .select("id,subsidy_type,period_from,period_to,status,note,closed_at,reopened_at,reopen_reason")
    .eq("organisation_id", ctx.organisationId)
    .order("period_from", { ascending: false })
    .limit(200);
  if (error) throw new Error(`Claim periods error: ${error.message}`);
  return (data ?? []) as SubsidyPeriodClosure[];
}

export interface SubsidyLateAdjustment {
  id: string; action: "POST" | "CANCEL"; reason: string; approval_ref: string; approved_at: string; used_at: string | null;
  farmer_sales: { sale_number: string; sale_date: string; farmer_name: string } | null;
}

export async function getSubsidyLateAdjustments(): Promise<SubsidyLateAdjustment[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase
    .from("subsidy_late_adjustments")
    .select("id,action,reason,approval_ref,approved_at,used_at,farmer_sales(sale_number,sale_date,farmer_name)")
    .eq("organisation_id", ctx.organisationId)
    .order("approved_at", { ascending: false })
    .limit(200);
  if (error) throw new Error(`Late adjustments error: ${error.message}`);
  return (data ?? []) as unknown as SubsidyLateAdjustment[];
}

const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Pick a date");
const CloseSchema = z.object({
  subsidyType: z.enum(SUBSIDY_TYPES).nullable(),
  from: isoDate, to: isoDate,
  note: z.string().max(500).optional(),
}).refine((v) => v.to >= v.from, { message: "The period end is before its start" });

export async function closeSubsidyPeriod(input: z.infer<typeof CloseSchema>) {
  const p = CloseSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid period" };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.rpc("close_subsidy_period", {
    p_subsidy_type: p.data.subsidyType, p_from: p.data.from, p_to: p.data.to, p_note: p.data.note || null,
  });
  if (error) return { success: false as const, error: error.message };
  await writeAuditLog({ ctx, action: "CLOSE_SUBSIDY_PERIOD", tableName: "subsidy_period_closures",
    recordId: (data as { id?: string } | null)?.id, newValues: p.data });
  revalidatePath("/fms/subsidy");
  return { success: true as const };
}

const ReopenSchema = z.object({
  closureId: z.string().uuid(),
  reason: z.string().trim().min(10, "Explain why (at least 10 characters)").max(500),
});

export async function reopenSubsidyPeriod(input: z.infer<typeof ReopenSchema>) {
  const p = ReopenSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid request" };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { error } = await supabase.rpc("reopen_subsidy_period", { p_closure: p.data.closureId, p_reason: p.data.reason });
  if (error) return { success: false as const, error: error.message };
  await writeAuditLog({ ctx, action: "REOPEN_SUBSIDY_PERIOD", tableName: "subsidy_period_closures",
    recordId: p.data.closureId, reason: p.data.reason });
  revalidatePath("/fms/subsidy");
  return { success: true as const };
}

const LateSchema = z.object({
  saleNumber: z.string().trim().min(1, "Enter the farmer sale number").max(60),
  action: z.enum(["POST", "CANCEL"]),
  reason: z.string().trim().min(10, "Give a written reason (at least 10 characters)").max(500),
  approvalRef: z.string().trim().min(1, "Give the reference of the written approval").max(120),
});

export async function approveSubsidyLateAdjustment(input: z.infer<typeof LateSchema>) {
  const p = LateSchema.safeParse(input);
  if (!p.success) return { success: false as const, error: p.error.issues[0]?.message ?? "Invalid approval" };
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data: sale, error: findErr } = await supabase
    .from("farmer_sales").select("id")
    .eq("organisation_id", ctx.organisationId).eq("sale_number", p.data.saleNumber).maybeSingle();
  if (findErr) return { success: false as const, error: findErr.message };
  if (!sale) return { success: false as const, error: `Farmer sale ${p.data.saleNumber} not found` };
  const { data, error } = await supabase.rpc("approve_subsidy_late_adjustment", {
    p_sale: sale.id, p_action: p.data.action, p_reason: p.data.reason, p_approval_ref: p.data.approvalRef,
  });
  if (error) return { success: false as const, error: error.message };
  await writeAuditLog({ ctx, action: "SUBSIDY_LATE_ADJUSTMENT", tableName: "subsidy_late_adjustments",
    recordId: (data as { id?: string } | null)?.id, newValues: { sale_id: sale.id, ...p.data } });
  revalidatePath("/fms/subsidy");
  return { success: true as const };
}
