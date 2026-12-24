"use server";

// ACR limits (migration 074): seasons, per-product per-season limits, the check shown on the farmer-sale form,
// admin exceptions and the usage report. The database enforces everything; these actions only call it.

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { getUserContext, writeAuditLog } from "./context";

export type SeasonType = "KHARIF" | "RABI" | "ZAID" | "OTHER";

export type AgriSeason = { id: string; name: string; season_type: SeasonType; start_date: string; end_date: string; is_active: boolean };
export type AcrLimit = {
  id: string; product_id: string; season_type: SeasonType; max_qty_per_farmer: number | null; max_qty_per_acre: number | null;
  enforcement: "WARN" | "BLOCK"; is_active: boolean; note: string | null; updated_at: string;
  products: { name: string; unit_of_measure: string } | null;
};
export type AcrStatus = {
  status: "NO_SEASON" | "NO_LIMIT" | "WITHIN" | "OVER" | "NO_LAND";
  season?: string; season_type?: SeasonType; season_start?: string; season_end?: string;
  used?: number; this_qty?: number; limit?: number | null; basis?: "PER_FARMER" | "PER_ACRE" | null;
  remaining?: number | null; remaining_after?: number | null; acres?: number | null; enforcement?: "WARN" | "BLOCK";
};
export type AcrUsageRow = {
  farmer_id: string; farmer_code: string | null; farmer_name: string; village: string | null; acres: number | null;
  linked_retailer_id: string | null; linked_retailer: string | null; product_id: string; product_name: string; unit_of_measure: string;
  sales: number; qty: number; limit_qty: number | null; basis: string | null; remaining: number | null; used_pct: number | null;
  status: "WITHIN" | "NEAR" | "OVER" | "NO_LAND"; enforcement: "WARN" | "BLOCK"; overrides: number;
};
type Result = { success: true } | { success: false; error: string };

const fail = (err: unknown, fallback: string): Result => ({ success: false, error: err instanceof Error ? err.message : fallback });
const num = (v: unknown) => (v == null ? null : Number(v));

// ─── reads ────────────────────────────────────────────────────
export async function getAgriSeasons(): Promise<AgriSeason[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("agri_seasons").select("id, name, season_type, start_date, end_date, is_active")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).order("start_date", { ascending: false });
  if (error) throw new Error(`Seasons: ${error.message}`);
  return (data ?? []) as AgriSeason[];
}

export async function getAcrLimits(): Promise<AcrLimit[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("acr_limits")
    .select("id, product_id, season_type, max_qty_per_farmer, max_qty_per_acre, enforcement, is_active, note, updated_at, products(name, unit_of_measure)")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).order("season_type");
  if (error) throw new Error(`ACR limits: ${error.message}`);
  return ((data ?? []) as unknown as AcrLimit[]).map((l) => ({
    ...l, max_qty_per_farmer: num(l.max_qty_per_farmer), max_qty_per_acre: num(l.max_qty_per_acre),
  })).sort((a, b) => (a.products?.name ?? "").localeCompare(b.products?.name ?? "") || a.season_type.localeCompare(b.season_type));
}

/** Usage per farmer and product in one season; optionally only the farmers linked to one retailer. */
export async function getAcrUsage(seasonId?: string, retailerId?: string): Promise<AcrUsageRow[]> {
  if (!seasonId || !z.string().uuid().safeParse(seasonId).success) return [];
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("rpt_acr_usage", {
    p_season: seasonId, p_retailer: retailerId && z.string().uuid().safeParse(retailerId).success ? retailerId : null,
  });
  if (error) throw new Error(`ACR usage: ${error.message}`);
  return ((data ?? []) as AcrUsageRow[]).map((r) => ({
    ...r, acres: num(r.acres), sales: Number(r.sales), qty: Number(r.qty), limit_qty: num(r.limit_qty), remaining: num(r.remaining),
    used_pct: num(r.used_pct), overrides: Number(r.overrides),
  }));
}

/** What the farmer has bought this season against the product's limit (for the farmer-sale form). */
export async function checkAcr(farmerId: string, productId: string, saleDate: string, qty: number): Promise<AcrStatus | null> {
  const ok = z.object({ f: z.string().uuid(), p: z.string().uuid(), d: z.string().regex(/^\d{4}-\d{2}-\d{2}$/) })
    .safeParse({ f: farmerId, p: productId, d: saleDate });
  if (!ok.success) return null;
  const supabase = createClient();
  await getUserContext();
  const { data, error } = await supabase.rpc("acr_check", { p_farmer: farmerId, p_product: productId, p_date: saleDate,
    p_qty: Number.isFinite(qty) && qty > 0 ? qty : 0 });
  if (error) throw new Error(`ACR check: ${error.message}`);
  return data as AcrStatus;
}

// ─── maintenance ──────────────────────────────────────────────
const SeasonSchema = z.object({
  id:          z.string().uuid().optional().or(z.literal("")),
  name:        z.string().trim().min(2, "Give the season a name, e.g. Kharif 2027").max(60),
  season_type: z.enum(["KHARIF", "RABI", "ZAID", "OTHER"]),
  start_date:  z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Start date"),
  end_date:    z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "End date"),
  is_active:   z.boolean().default(true),
});
export async function saveAgriSeason(input: z.input<typeof SeasonSchema>): Promise<Result> {
  try {
    const parsed = SeasonSchema.safeParse(input);
    if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? "Check the season" };
    const s = parsed.data;
    if (s.end_date < s.start_date) return { success: false, error: "The season must end on or after its start" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc("save_agri_season", {
      p_id: s.id || null, p_name: s.name, p_season_type: s.season_type, p_start: s.start_date, p_end: s.end_date, p_active: s.is_active,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: s.id ? "UPDATE" : "INSERT", tableName: "agri_seasons", recordId: (data as { id?: string })?.id, newValues: s });
    revalidatePath("/fms/acr");
    return { success: true };
  } catch (err) { return fail(err, "Could not save the season."); }
}

const LimitSchema = z.object({
  product_id:         z.string().uuid("Choose a product"),
  season_type:        z.enum(["KHARIF", "RABI", "ZAID", "OTHER"]),
  max_qty_per_farmer: z.number().positive("Max per farmer must be more than 0").nullable(),
  max_qty_per_acre:   z.number().positive("Max per acre must be more than 0").nullable(),
  enforcement:        z.enum(["WARN", "BLOCK"]),
  is_active:          z.boolean().default(true),
  note:               z.string().trim().max(300).optional().or(z.literal("")),
}).refine((l) => l.max_qty_per_farmer != null || l.max_qty_per_acre != null, { message: "Give a maximum per farmer, per acre, or both" });
export async function saveAcrLimit(input: z.input<typeof LimitSchema>): Promise<Result> {
  try {
    const parsed = LimitSchema.safeParse(input);
    if (!parsed.success) return { success: false, error: parsed.error.issues[0]?.message ?? "Check the limit" };
    const l = parsed.data;
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc("save_acr_limit", {
      p_product: l.product_id, p_season_type: l.season_type, p_max_per_farmer: l.max_qty_per_farmer, p_max_per_acre: l.max_qty_per_acre,
      p_enforcement: l.enforcement, p_active: l.is_active, p_note: l.note || null,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "UPSERT", tableName: "acr_limits", recordId: (data as { id?: string })?.id, newValues: l });
    revalidatePath("/fms/acr");
    return { success: true };
  } catch (err) { return fail(err, "Could not save the limit."); }
}

/** Super Admin / Branch Admin: let ONE farmer sale go over a blocking limit (written reason + approval reference). */
export async function approveAcrOverride(saleId: string, reason: string, approvalRef: string): Promise<Result> {
  try {
    if (!z.string().uuid().safeParse(saleId).success) return { success: false, error: "Farmer sale not found" };
    const supabase = createClient();
    const ctx = await getUserContext();
    const { data, error } = await supabase.rpc("approve_acr_override", { p_sale: saleId, p_reason: reason, p_approval_ref: approvalRef });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "ACR_OVERRIDE", tableName: "farmer_sales", recordId: saleId,
      newValues: { override_id: (data as { id?: string })?.id, approval_ref: approvalRef }, reason });
    revalidatePath("/sales/memo");
    revalidatePath("/fms/acr");
    return { success: true };
  } catch (err) { return fail(err, "Could not record the exception."); }
}
