"use server";
// Phase C (migration 060): C&F receipt acknowledgement, claims, ownership / custody,
// direct dispatch register + delivery proof, and the monthly C&F statement vs iFMS.
// Every write goes through a SECURITY DEFINER function; nothing here changes stock.

import { createClient } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext, writeAuditLog } from "./context";
import { amendEntry, type EditOf } from "@/lib/entries-server";

const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Pick a date");
type Result<T = object> = ({ success: true } & T) | { success: false; error: string };
const fail = (e: unknown, fallback: string) => ({ success: false as const, error: e instanceof Error ? e.message : fallback });

// ─── C&F locations (for pickers) ──────────────────────────────
export interface CfLocation { id: string; name: string; code: string | null; custodian: string | null }

export async function getCfLocations(): Promise<CfLocation[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase
    .from("locations")
    .select("id,name,code,location_type,ownership,is_active,custodian:parties!locations_custodian_party_id_fkey(name)")
    .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).eq("is_active", true)
    .order("name");
  if (error) throw new Error(`Locations error: ${error.message}`);
  type Row = { id: string; name: string; code: string | null; location_type: string; ownership: string | null;
               custodian: { name: string } | { name: string }[] | null };
  return ((data ?? []) as unknown as Row[])
    .filter((l) => ["CF_DEPOT", "THIRD_PARTY", "COMPANY_DEPOT"].includes(l.location_type) || l.ownership === "CF_AGENT")
    .map((l) => ({ id: l.id, name: l.name, code: l.code,
                   custodian: Array.isArray(l.custodian) ? l.custodian[0]?.name ?? null : l.custodian?.name ?? null }));
}

// ─── Receipt acknowledgement ──────────────────────────────────
export interface PendingCfReceipt {
  ledger_id: string; movement_date: string; source_document_type: string | null; source_document_no: string | null;
  location_id: string; location_name: string; cf_agent_name: string | null; supplier_name: string | null;
  product_id: string; product_name: string; product_code: string | null; unit_of_measure: string;
  batch_id: string | null; batch_number: string | null; qty: number; days_pending: number;
}

export async function getPendingCfReceipts(): Promise<PendingCfReceipt[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("vw_cf_receipts_pending").select("*")
    .eq("organisation_id", ctx.organisationId)
    .order("movement_date").order("source_document_no").limit(2000);
  if (error) throw new Error(`Pending receipts error: ${error.message}`);
  return (data ?? []) as PendingCfReceipt[];
}

export interface CfReceiptAck {
  id: string; source_document_no: string | null; movement_date: string; book_qty: number; received_qty: number;
  damaged_qty: number; shortage_qty: number; ack_date: string; ack_ref: string; remarks: string | null; created_at: string;
  locations: { name: string } | null; products: { name: string; unit_of_measure: string } | null;
  batch_register: { batch_number: string } | null; cf_claims: { claim_no: string; status: string } | null;
}

export async function getCfReceiptAcks(): Promise<CfReceiptAck[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("cf_receipt_acks")
    .select("id,source_document_no,movement_date,book_qty,received_qty,damaged_qty,shortage_qty,ack_date,ack_ref,remarks,created_at,locations(name),products(name,unit_of_measure),batch_register(batch_number),cf_claims(claim_no,status)")
    .eq("organisation_id", ctx.organisationId)
    .order("ack_date", { ascending: false }).order("created_at", { ascending: false }).limit(300);
  if (error) throw new Error(`Acknowledgements error: ${error.message}`);
  return (data ?? []) as unknown as CfReceiptAck[];
}

const AckSchema = z.object({
  ackRef: z.string().trim().min(1, "Give the C&F acknowledgement reference").max(100),
  ackDate: isoDate,
  remarks: z.string().trim().max(500).optional(),
  lines: z.array(z.object({
    ledgerId: z.string().uuid(),
    received: z.number().min(0, "Quantities cannot be negative"),
    damaged: z.number().min(0, "Quantities cannot be negative"),
  })).min(1, "Choose at least one receipt line"),
});

export async function acknowledgeCfReceipt(input: z.infer<typeof AckSchema>): Promise<Result<{ count: number; claims: number }>> {
  const p = AckSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Invalid input" };
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const { data, error } = await supabase.rpc("acknowledge_cf_receipt", {
      p_ack_ref: p.data.ackRef, p_ack_date: p.data.ackDate, p_remarks: p.data.remarks || null,
      p_lines: p.data.lines.map((l) => ({ ledger_id: l.ledgerId, received: l.received, damaged: l.damaged })),
    });
    if (error) throw new Error(error.message);
    const ids = p.data.lines.map((l) => l.ledgerId);
    const { count } = await supabase.from("cf_receipt_acks").select("id", { count: "exact", head: true })
      .in("stock_ledger_id", ids).not("claim_id", "is", null);
    await writeAuditLog({ ctx, action: "CF_RECEIPT_ACK", tableName: "cf_receipt_acks", recordId: ids[0],
      newValues: { ack_ref: p.data.ackRef, lines: p.data.lines } });
    revalidatePath("/cf-management/receipts");
    revalidatePath("/cf-management/claims");
    return { success: true, count: Number(data ?? 0), claims: count ?? 0 };
  } catch (e) { return fail(e, "Could not save the acknowledgement."); }
}

// ─── Claims ───────────────────────────────────────────────────
export interface CfClaim {
  id: string; claim_no: string; claim_type: string; qty: number; claim_value: number; source: string;
  description: string; status: string; submitted_on: string | null; settled_amount: number | null;
  settlement_ref: string | null; settlement_note: string | null; created_at: string;
  locations: { name: string } | null; parties: { name: string } | null;
  products: { name: string } | null; batch_register: { batch_number: string } | null;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
}

export async function getCfClaims(): Promise<CfClaim[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("cf_claims")
    .select("id,claim_no,claim_type,qty,claim_value,source,description,status,submitted_on,settled_amount,settlement_ref,settlement_note,created_at,cancelled_at,cancelled_by_name,cancel_reason,corrected_at,locations(name),parties(name),products(name),batch_register(batch_number)")
    .eq("organisation_id", ctx.organisationId)
    .order("created_at", { ascending: false }).limit(500);
  if (error) throw new Error(`Claims error: ${error.message}`);
  return (data ?? []) as unknown as CfClaim[];
}

const ClaimSchema = z.object({
  locationId: z.string().uuid("Choose the location"),
  againstPartyId: z.string().uuid("Choose who the claim is against"),
  claimType: z.enum(["SHORTAGE", "DAMAGE", "SHORTAGE_AND_DAMAGE", "HANDLING", "OTHER"]),
  productId: z.string().uuid().optional().or(z.literal("")),
  qty: z.number().min(0),
  value: z.number().min(0),
  description: z.string().trim().min(10, "Describe the claim in at least 10 characters").max(1000),
});

export async function raiseCfClaim(input: z.infer<typeof ClaimSchema>): Promise<Result<{ claimNo: string }>> {
  const p = ClaimSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Invalid input" };
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const d = p.data;
    const { data, error } = await supabase.rpc("raise_cf_claim", {
      p_location: d.locationId, p_against_party: d.againstPartyId, p_type: d.claimType,
      p_product: d.productId || null, p_batch: null, p_qty: d.qty, p_value: d.value, p_description: d.description,
    });
    if (error) throw new Error(error.message);
    const row = data as { id: string; claim_no: string };
    await writeAuditLog({ ctx, action: "INSERT", tableName: "cf_claims", recordId: row.id, newValues: { ...d, claim_no: row.claim_no } });
    revalidatePath("/cf-management/claims");
    return { success: true, claimNo: row.claim_no };
  } catch (e) { return fail(e, "Could not raise the claim."); }
}

const OutcomeSchema = z.object({ settledAmount: z.number().min(0).optional(), reference: z.string().trim().max(100).optional(), note: z.string().trim().max(1000).optional() });

/** Corrects a claim under its number. Once it is closed only its outcome can change (the database decides). */
export async function correctCfClaim(input: { claim?: z.infer<typeof ClaimSchema>; outcome?: z.infer<typeof OutcomeSchema> }, edit: EditOf): Promise<Result<{ claimNo: string }>> {
  const p = z.object({ claim: ClaimSchema.optional(), outcome: OutcomeSchema.optional() }).safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Invalid input" };
  try {
    const { claim: c, outcome: o } = p.data;
    const r = await amendEntry("cf_claims", edit, {
      ...(c ? { location_id: c.locationId, against_party_id: c.againstPartyId, claim_type: c.claimType, product_id: c.productId || null, qty: c.qty, claim_value: c.value, description: c.description } : {}),
      ...(o ? { settled_amount: o.settledAmount ?? null, settlement_ref: o.reference || null, settlement_note: o.note || null } : {}),
    }, null);
    revalidatePath("/cf-management/claims");
    return { success: true, claimNo: r.number };
  } catch (e) { return fail(e, "Could not correct the claim."); }
}

const ClaimUpdateSchema = z.object({
  claimId: z.string().uuid(),
  status: z.enum(["SUBMITTED", "SETTLED", "REJECTED", "WRITTEN_OFF"]),
  amount: z.number().min(0).optional(),
  reference: z.string().trim().max(100).optional(),
  note: z.string().trim().max(1000).optional(),
});

export async function updateCfClaim(input: z.infer<typeof ClaimUpdateSchema>): Promise<Result> {
  const p = ClaimUpdateSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Invalid input" };
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const d = p.data;
    const { error } = await supabase.rpc("update_cf_claim", {
      p_claim: d.claimId, p_status: d.status, p_amount: d.amount ?? null, p_ref: d.reference || null, p_note: d.note || null,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "UPDATE", tableName: "cf_claims", recordId: d.claimId, newValues: d, reason: d.note });
    revalidatePath("/cf-management/claims");
    return { success: true };
  } catch (e) { return fail(e, "Could not update the claim."); }
}

// ─── Ownership and custody ────────────────────────────────────
export interface CustodyRow {
  stock_position: "ON_HAND" | "IN_TRANSIT"; owner_name: string;
  location_id: string; location_name: string; location_code: string | null; location_type: string;
  custody_type: string; custodian_name: string | null; is_cf: boolean;
  product_id: string; product_name: string; product_code: string | null; category: string;
  grade: string | null; is_subsidised: boolean; unit_of_measure: string;
  batch_id: string | null; batch_number: string | null; expiry_date: string | null; batch_status: string | null;
  qty: number; reserved_qty: number; requested_qty: number; saleable: boolean; available_for_sale: number;
  value_at_cost: number; transfer_no: string | null;
}

export async function getStockCustody(): Promise<CustodyRow[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("vw_stock_custody").select("*")
    .eq("organisation_id", ctx.organisationId)
    .order("location_name").order("product_name").limit(10000);
  if (error) throw new Error(`Custody error: ${error.message}`);
  return (data ?? []) as CustodyRow[];
}

// ─── Dispatch register + delivery proof ───────────────────────
export interface DispatchRow {
  invoice_id: string; invoice_number: string; invoice_date: string; net_receivable: number;
  location_id: string; location_name: string; location_type: string; from_cf: boolean;
  dispatch_mode: "CF_DIRECT" | "OWN_WAREHOUSE"; cf_agent_name: string | null;
  bill_to_id: string | null; bill_to_name: string | null; ship_to_id: string | null; ship_to_name: string | null;
  ship_to_address: string | null; cf_delivery_order_ref: string | null; cf_withdrawal_req_no: string | null;
  eway_bill_number: string | null; gate_pass_no: string | null; vehicle_no: string | null;
  delivery_status: "PENDING" | "DELIVERED" | "PARTLY_DELIVERED" | "REFUSED";
  delivered_on: string | null; received_by_name: string | null; proof_ref: string | null; delivery_remarks: string | null;
  days_to_deliver: number;
}

export async function getDispatchRegister(filters?: { fromDate?: string; toDate?: string }): Promise<DispatchRow[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  let q = supabase.from("vw_dispatch_register").select("*")
    .eq("organisation_id", ctx.organisationId)
    .order("invoice_date", { ascending: false }).order("invoice_number", { ascending: false }).limit(1000);
  if (filters?.fromDate) q = q.gte("invoice_date", filters.fromDate);
  if (filters?.toDate) q = q.lte("invoice_date", filters.toDate);
  const { data, error } = await q;
  if (error) throw new Error(`Dispatch register error: ${error.message}`);
  return (data ?? []) as DispatchRow[];
}

const DeliverySchema = z.object({
  invoiceId: z.string().uuid(),
  status: z.enum(["DELIVERED", "PARTLY_DELIVERED", "REFUSED"]),
  deliveredOn: isoDate,
  receivedBy: z.string().trim().min(2, "Give the name of the person who received the goods").max(200),
  proofRef: z.string().trim().min(1, "Give the proof of delivery reference").max(100),
  receiverPhone: z.string().trim().max(20).optional(),
  vehicle: z.string().trim().max(20).optional(),
  remarks: z.string().trim().max(1000).optional(),
});

export async function confirmDelivery(input: z.infer<typeof DeliverySchema>): Promise<Result> {
  const p = DeliverySchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Invalid input" };
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const d = p.data;
    const { data, error } = await supabase.rpc("confirm_sales_delivery", {
      p_invoice_id: d.invoiceId, p_status: d.status, p_delivered_on: d.deliveredOn, p_received_by: d.receivedBy,
      p_proof_ref: d.proofRef, p_receiver_party: null, p_receiver_phone: d.receiverPhone || null,
      p_vehicle: d.vehicle || null, p_remarks: d.remarks || null,
    });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "DELIVERY", tableName: "sales_deliveries", recordId: (data as { id: string }).id,
      newValues: d });
    revalidatePath("/cf-management/dispatch");
    return { success: true };
  } catch (e) { return fail(e, "Could not record the delivery."); }
}

// ─── Monthly C&F statement ────────────────────────────────────
export interface CfMonthlyStatement {
  id: string; location_id: string; period_from: string; period_to: string; statement_ref: string;
  ifms_statement_id: string | null; handling_charges: number; storage_charges: number; other_charges: number;
  pending_ack_count: number; pending_ack_qty: number; pending_withdrawal_count: number; pending_withdrawal_qty: number;
  in_transit_out_qty: number; undelivered_count: number; open_claims_count: number; open_claims_value: number;
  lines_total: number; lines_with_difference: number; status: "OPEN" | "CLOSED"; remarks: string | null;
  closing_note: string | null; closed_at: string | null; created_at: string;
  locations: { name: string } | null; parties: { name: string } | null;
}

export async function getCfMonthlyStatements(): Promise<CfMonthlyStatement[]> {
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("cf_monthly_statements")
    .select("*,locations(name),parties(name)")
    .eq("organisation_id", ctx.organisationId)
    .order("period_to", { ascending: false }).limit(200);
  if (error) throw new Error(`C&F statements error: ${error.message}`);
  return (data ?? []) as unknown as CfMonthlyStatement[];
}

export interface CfMonthlyLine {
  id: string; line_level: "PRODUCT" | "BATCH"; product_id: string; batch_id: string | null;
  erp_qty: number; cf_qty: number | null; ifms_qty: number | null; cf_diff: number | null; ifms_diff: number | null;
  products: { name: string; unit_of_measure: string } | null; batch_register: { batch_number: string } | null;
}

export async function getCfMonthlyLines(statementId: string): Promise<CfMonthlyLine[]> {
  if (!z.string().uuid().safeParse(statementId).success) throw new Error("Invalid statement");
  await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("cf_monthly_statement_lines")
    .select("id,line_level,product_id,batch_id,erp_qty,cf_qty,ifms_qty,cf_diff,ifms_diff,products(name,unit_of_measure),batch_register(batch_number)")
    .eq("statement_id", statementId).limit(5000);
  if (error) throw new Error(`Statement lines error: ${error.message}`);
  return (data ?? []) as unknown as CfMonthlyLine[];
}

/** Book stock at a C&F location by batch, to pre-fill the agent's statement. */
export async function getCfBookStock(locationId: string) {
  if (!z.string().uuid().safeParse(locationId).success) return [];
  const ctx = await getUserContext();
  const supabase = createClient();
  const { data, error } = await supabase.from("vw_stock_custody")
    .select("product_id,product_name,unit_of_measure,batch_id,batch_number,qty")
    .eq("organisation_id", ctx.organisationId).eq("location_id", locationId).eq("stock_position", "ON_HAND")
    .order("product_name");
  if (error) throw new Error(error.message);
  return (data ?? []) as { product_id: string; product_name: string; unit_of_measure: string;
                           batch_id: string | null; batch_number: string | null; qty: number }[];
}

const StatementSchema = z.object({
  locationId: z.string().uuid("Choose the C&F location"),
  periodFrom: isoDate, periodTo: isoDate,
  statementRef: z.string().trim().min(1, "Give the C&F statement reference").max(100),
  handling: z.number().min(0, "Charges cannot be negative"),
  storage: z.number().min(0, "Charges cannot be negative"),
  other: z.number().min(0, "Charges cannot be negative"),
  remarks: z.string().trim().max(1000).optional(),
  lines: z.array(z.object({
    productId: z.string().uuid(),
    batchId: z.string().uuid().nullable(),
    cfQty: z.number().min(0, "Quantities cannot be negative"),
  })),
}).refine((v) => v.periodFrom <= v.periodTo, { message: "The period ends before it starts" });

export async function recordCfMonthlyStatement(input: z.infer<typeof StatementSchema>): Promise<Result<{ id: string; differences: number }>> {
  const p = StatementSchema.safeParse(input);
  if (!p.success) return { success: false, error: p.error.issues[0]?.message ?? "Invalid input" };
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const d = p.data;
    const { data, error } = await supabase.rpc("record_cf_monthly_statement", {
      p_location: d.locationId, p_period_from: d.periodFrom, p_period_to: d.periodTo, p_statement_ref: d.statementRef,
      p_lines: d.lines.map((l) => ({ product_id: l.productId, batch_id: l.batchId, cf_qty: l.cfQty })),
      p_handling: d.handling, p_storage: d.storage, p_other: d.other, p_remarks: d.remarks || null, p_ifms_statement_id: null,
    });
    if (error) throw new Error(error.message);
    const st = data as { id: string; lines_with_difference: number };
    await writeAuditLog({ ctx, action: "CF_MONTHLY_STATEMENT", tableName: "cf_monthly_statements", recordId: st.id,
      newValues: { ...d, lines: d.lines.length } });
    revalidatePath("/cf-management/monthly");
    return { success: true, id: st.id, differences: st.lines_with_difference };
  } catch (e) { return fail(e, "Could not save the statement."); }
}

export async function closeCfMonthlyStatement(statementId: string, note: string): Promise<Result> {
  if (!z.string().uuid().safeParse(statementId).success) return { success: false, error: "Invalid statement" };
  try {
    const ctx = await getUserContext();
    const supabase = createClient();
    const { error } = await supabase.rpc("close_cf_monthly_statement", { p_statement_id: statementId, p_note: note.trim() || null });
    if (error) throw new Error(error.message);
    await writeAuditLog({ ctx, action: "CLOSE", tableName: "cf_monthly_statements", recordId: statementId,
      newValues: { status: "CLOSED" }, reason: note });
    revalidatePath("/cf-management/monthly");
    return { success: true };
  } catch (e) { return fail(e, "Could not close the statement."); }
}
