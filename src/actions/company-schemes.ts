"use server";

// Company scheme settlements: rebates, scheme discounts, turnover incentives and freight claims the supplier
// company owes us. Every change goes through the database functions of migration 065; tables are read-only.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { SCHEME_TYPES, SCHEME_BASES, SETTLEMENT_MODES } from "@/lib/company-schemes";
import type { SchemeBasis, SchemeType, SchemeClaimStatus, SettlementMode } from "@/lib/company-schemes";

export interface CompanyScheme {
  id: string;
  supplier_id: string;
  supplier_name: string;
  scheme_code: string;
  name: string;
  scheme_type: SchemeType;
  basis: SchemeBasis;
  rate: number;
  fixed_amount: number;
  period_from: string;
  period_to: string;
  claim_by: string | null;
  notes: string | null;
  status: "ACTIVE" | "CLOSED";
  product_ids: string[];
}

export interface SchemeClaim {
  id: string;
  claim_no: string;
  claim_date: string;
  period_from: string;
  period_to: string;
  status: SchemeClaimStatus;
  scheme_id: string;
  scheme_code: string;
  scheme_name: string;
  scheme_type: SchemeType;
  basis: SchemeBasis;
  claim_by: string | null;
  supplier_id: string;
  supplier_name: string;
  basis_qty: number;
  basis_value: number;
  invoice_count: number;
  computed_amount: number;
  claimed_amount: number;
  company_ref: string | null;
  accepted_amount: number;
  accepted_date: string | null;
  settled_amount: number;
  written_off_amount: number;
  outstanding_amount: number;
  short_accepted: number;
  days_pending: number | null;
  remarks: string | null;
  rejection_reason: string | null;
  write_off_reason: string | null;
}

export interface SchemeSettlement {
  id: string; mode: SettlementMode; settlement_date: string; amount: number;
  cgst_amount: number; sgst_amount: number; igst_amount: number; document_ref: string | null;
}

export interface Option { id: string; name: string }
export interface AccountOption { id: string; account_code: string; account_name: string }

export async function getCompanySchemes(): Promise<CompanyScheme[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("company_schemes")
    .select("id, supplier_id, scheme_code, name, scheme_type, basis, rate, fixed_amount, period_from, period_to, claim_by, notes, status, parties(name), company_scheme_products(product_id)")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
    .order("period_to", { ascending: false }).limit(500);
  if (error) throw new Error(`Schemes error: ${error.message}`);
  return (data ?? []).map((r) => {
    const party = r.parties as unknown as { name: string } | null;
    const prods = (r.company_scheme_products ?? []) as { product_id: string }[];
    return {
      id: r.id, supplier_id: r.supplier_id, supplier_name: party?.name ?? "", scheme_code: r.scheme_code, name: r.name,
      scheme_type: r.scheme_type, basis: r.basis, rate: Number(r.rate), fixed_amount: Number(r.fixed_amount),
      period_from: r.period_from, period_to: r.period_to, claim_by: r.claim_by, notes: r.notes, status: r.status,
      product_ids: prods.map((p) => p.product_id),
    } as CompanyScheme;
  });
}

export async function getSchemeClaims(): Promise<SchemeClaim[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("vw_scheme_claim_register").select("*")
    .eq("organisation_id", ctx.organisationId).order("claim_date", { ascending: false }).limit(500);
  if (error) throw new Error(`Scheme claims error: ${error.message}`);
  return (data ?? []) as SchemeClaim[];
}

export async function getSchemeSettlements(claimId: string): Promise<SchemeSettlement[]> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.from("scheme_settlements")
    .select("id, mode, settlement_date, amount, cgst_amount, sgst_amount, igst_amount, document_ref")
    .eq("tenant_id", ctx.tenantId).eq("claim_id", claimId).order("settlement_date");
  if (error) throw new Error(error.message);
  return (data ?? []) as SchemeSettlement[];
}

/** Suppliers, products and bank/cash accounts for the forms. */
export async function getSchemeFormOptions(): Promise<{ suppliers: Option[]; products: Option[]; accounts: AccountOption[] }> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const [sup, prod, acc] = await Promise.all([
    supabase.from("parties").select("id, name").eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
      .in("party_type", ["SUPPLIER", "BOTH"]).order("name").limit(2000),
    supabase.from("products").select("id, name").eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
      .order("name").limit(5000),
    supabase.from("chart_of_accounts").select("id, account_code, account_name")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
      .eq("account_type", "ASSET").eq("is_active", true).in("control_type", ["BANK", "CASH"]).order("account_code"),
  ]);
  if (sup.error) throw new Error(sup.error.message);
  if (prod.error) throw new Error(prod.error.message);
  if (acc.error) throw new Error(acc.error.message);
  return { suppliers: (sup.data ?? []) as Option[], products: (prod.data ?? []) as Option[], accounts: (acc.data ?? []) as AccountOption[] };
}

/** What the signed-in user may do here (the database enforces it anyway). */
export async function getSchemeRights(): Promise<{ canCreate: boolean; canPost: boolean; isAdmin: boolean }> {
  const supabase = createClient();
  const ctx = await getUserContext();
  const [c, p] = await Promise.all([
    supabase.rpc("has_permission", { p_module: "accounting", p_action: "create" }),
    supabase.rpc("has_permission", { p_module: "accounting", p_action: "post" }),
  ]);
  return {
    canCreate: c.data === true, canPost: p.data === true,
    isAdmin: ctx.roleName === "SUPER_ADMIN" || ctx.roleName === "BRANCH_ADMIN",
  };
}

// ─── Mutations ────────────────────────────────────────────────
const iso = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter a valid date");
const money = z.number().finite().nonnegative();
const fail = (error: string) => ({ success: false as const, error });

function refresh() {
  revalidatePath("/accounting/settlements");
  revalidatePath("/accounting/trial-balance");
}

const SchemeSchema = z.object({
  id: z.string().uuid().optional().or(z.literal("")),
  supplierId: z.string().uuid("Choose the supplier"),
  schemeCode: z.string().trim().min(1, "Enter a scheme code").max(40),
  name: z.string().trim().min(1, "Enter the scheme name").max(200),
  schemeType: z.enum(SCHEME_TYPES),
  basis: z.enum(SCHEME_BASES),
  rate: money,
  fixedAmount: money,
  periodFrom: iso,
  periodTo: iso,
  claimBy: iso.optional().or(z.literal("")),
  notes: z.string().trim().max(1000).optional().or(z.literal("")),
  productIds: z.array(z.string().uuid()).max(500),
});

export async function saveCompanyScheme(input: z.infer<typeof SchemeSchema>) {
  const p = SchemeSchema.safeParse(input);
  if (!p.success) return fail(p.error.issues[0]?.message ?? "Invalid input");
  const d = p.data;
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.rpc("save_company_scheme", {
    p_id: d.id || null, p_supplier_id: d.supplierId, p_scheme_code: d.schemeCode, p_name: d.name,
    p_scheme_type: d.schemeType, p_basis: d.basis, p_rate: d.rate, p_fixed_amount: d.fixedAmount,
    p_period_from: d.periodFrom, p_period_to: d.periodTo, p_claim_by: d.claimBy || null, p_notes: d.notes || null,
    p_product_ids: d.productIds,
  });
  if (error) return fail(error.message);
  const s = data as { id: string; scheme_code: string };
  await writeAuditLog({ ctx, action: d.id ? "SCHEME_UPDATE" : "SCHEME_CREATE", tableName: "company_schemes", recordId: s.id,
    newValues: { scheme_code: s.scheme_code, basis: d.basis, rate: d.rate, fixed_amount: d.fixedAmount } });
  refresh();
  return { success: true as const, id: s.id };
}

export async function setCompanySchemeStatus(id: string, status: "ACTIVE" | "CLOSED") {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("set_company_scheme_status", { p_id: id, p_status: status });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_STATUS", tableName: "company_schemes", recordId: id, newValues: { status } });
  refresh();
  return { success: true as const };
}

export async function previewSchemeEntitlement(schemeId: string, periodFrom: string, periodTo: string) {
  if (!iso.safeParse(periodFrom).success || !iso.safeParse(periodTo).success) return fail("Enter the claim period");
  const supabase = createClient();
  const { data, error } = await supabase.rpc("calc_scheme_entitlement", { p_scheme_id: schemeId, p_from: periodFrom, p_to: periodTo });
  if (error) return fail(error.message);
  const row = (Array.isArray(data) ? data[0] : data) as { basis_qty: number; basis_value: number; invoice_count: number; computed_amount: number } | undefined;
  return {
    success: true as const,
    qty: Number(row?.basis_qty ?? 0), value: Number(row?.basis_value ?? 0),
    invoices: Number(row?.invoice_count ?? 0), amount: Number(row?.computed_amount ?? 0),
  };
}

const ClaimSchema = z.object({
  schemeId: z.string().uuid("Choose the scheme"),
  periodFrom: iso, periodTo: iso, claimDate: iso,
  claimedAmount: z.number().positive().optional(),
  remarks: z.string().trim().max(500).optional().or(z.literal("")),
});

export async function createSchemeClaim(input: z.infer<typeof ClaimSchema>) {
  const p = ClaimSchema.safeParse(input);
  if (!p.success) return fail(p.error.issues[0]?.message ?? "Invalid input");
  const d = p.data;
  const supabase = createClient();
  const ctx = await getUserContext();
  const { data, error } = await supabase.rpc("create_scheme_claim", {
    p_scheme_id: d.schemeId, p_period_from: d.periodFrom, p_period_to: d.periodTo, p_claim_date: d.claimDate,
    p_claimed_amount: d.claimedAmount === undefined ? null : Math.round(d.claimedAmount * 100) / 100,
    p_remarks: d.remarks || null,
  });
  if (error) return fail(error.message);
  const c = data as { id: string; claim_no: string; claimed_amount: number };
  await writeAuditLog({ ctx, action: "SCHEME_CLAIM_CREATE", tableName: "scheme_claims", recordId: c.id,
    newValues: { claim_no: c.claim_no, claimed_amount: c.claimed_amount } });
  refresh();
  return { success: true as const, claimNo: c.claim_no, amount: Number(c.claimed_amount) };
}

export async function submitSchemeClaim(claimId: string, companyRef: string) {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("submit_scheme_claim", { p_claim_id: claimId, p_company_ref: companyRef || null });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_CLAIM_SUBMIT", tableName: "scheme_claims", recordId: claimId, newValues: { company_ref: companyRef } });
  refresh();
  return { success: true as const };
}

export async function cancelSchemeClaim(claimId: string) {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("cancel_scheme_claim", { p_claim_id: claimId });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_CLAIM_CANCEL", tableName: "scheme_claims", recordId: claimId });
  refresh();
  return { success: true as const };
}

const AcceptSchema = z.object({
  claimId: z.string().uuid(), amount: z.number().positive("Enter the accepted amount"), date: iso,
  companyRef: z.string().trim().max(100),
});

export async function acceptSchemeClaim(input: z.infer<typeof AcceptSchema>) {
  const p = AcceptSchema.safeParse(input);
  if (!p.success) return fail(p.error.issues[0]?.message ?? "Invalid input");
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("accept_scheme_claim", {
    p_claim_id: p.data.claimId, p_accepted_amount: Math.round(p.data.amount * 100) / 100, p_date: p.data.date,
    p_company_ref: p.data.companyRef || null,
  });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_CLAIM_ACCEPT", tableName: "scheme_claims", recordId: p.data.claimId,
    newValues: { accepted_amount: p.data.amount, company_ref: p.data.companyRef } });
  refresh();
  return { success: true as const };
}

export async function rejectSchemeClaim(claimId: string, reason: string) {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("reject_scheme_claim", { p_claim_id: claimId, p_reason: reason });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_CLAIM_REJECT", tableName: "scheme_claims", recordId: claimId, reason });
  refresh();
  return { success: true as const };
}

const SettleSchema = z.object({
  claimId: z.string().uuid(),
  mode: z.enum(SETTLEMENT_MODES),
  date: iso,
  amount: z.number().positive("Enter the amount"),
  cgst: money, sgst: money, igst: money,
  documentRef: z.string().trim().max(100).optional().or(z.literal("")),
  accountId: z.string().uuid().optional().or(z.literal("")),
});

export async function recordSchemeSettlement(input: z.infer<typeof SettleSchema>) {
  const p = SettleSchema.safeParse(input);
  if (!p.success) return fail(p.error.issues[0]?.message ?? "Invalid input");
  const d = p.data;
  const r2 = (n: number) => Math.round(n * 100) / 100;
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("record_scheme_settlement", {
    p_claim_id: d.claimId, p_mode: d.mode, p_date: d.date, p_amount: r2(d.amount),
    p_cgst: r2(d.cgst), p_sgst: r2(d.sgst), p_igst: r2(d.igst),
    p_document_ref: d.documentRef || null, p_account_id: d.accountId || null,
  });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_SETTLEMENT", tableName: "scheme_claims", recordId: d.claimId,
    newValues: { mode: d.mode, amount: d.amount, gst: r2(d.cgst + d.sgst + d.igst), document_ref: d.documentRef } });
  refresh();
  revalidatePath("/accounting/ap");
  return { success: true as const };
}

export async function writeOffSchemeBalance(claimId: string, reason: string) {
  const supabase = createClient();
  const ctx = await getUserContext();
  const { error } = await supabase.rpc("write_off_scheme_balance", { p_claim_id: claimId, p_reason: reason });
  if (error) return fail(error.message);
  await writeAuditLog({ ctx, action: "SCHEME_WRITE_OFF", tableName: "scheme_claims", recordId: claimId, reason });
  refresh();
  return { success: true as const };
}
