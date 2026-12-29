"use server";

// Imports the client's O-form register (src/lib/party-register.ts) into the party master, a few dealers per call so a
// long register never runs into the hosting time limit. Safe to repeat: a dealer already on file is only given newer LOA dates.
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext, writeAuditLog } from "./context";
import { addParty } from "./parties";
import { hasRole } from "@/lib/roles";

const DATE = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const text = z.string().trim().max(500).default("");
const DealerSchema = z.object({
  loa: z.string().regex(/^F\d{5}$/), name: z.string().trim().min(1).max(200), proprietor_name: text, mfms_id: z.string().regex(/^(\d{6,7})?$/),
  phone: text, alt_phone: text, fert_authorization: z.enum(["RETAILER", "WHOLESALER"]), sub_division: text, addr_village: text, post_office: text,
  police_station: text, address: text, district: text, pincode: text, state: text, state_code: text,
  dates: z.object({ issue_date: DATE, renewal_date: DATE.nullable(), expiry_date: DATE }).nullable(),
});
export type RegisterOutcome = { loa: string; result: "ADDED" | "LOA_UPDATED" | "UNCHANGED" | "FAILED"; message?: string };
const MAX_BATCH = 10;

type OnFile = {
  id: string; name: string; code: string | null; mfms_id: string | null; mfms_id_retail: string | null; is_active: boolean;
  licences: { licence_type: string; licence_number: string; valid_from: string; valid_to: string; renewal_date: string | null; is_loa: boolean; is_active: boolean; loa_level: string | null }[];
};

export async function importRegisterDealers(input: unknown): Promise<{ error: string } | { outcomes: RegisterOutcome[] }> {
  try {
    const parsed = z.array(DealerSchema).min(1).max(MAX_BATCH).safeParse(input);
    if (!parsed.success) return { error: `The register rows could not be read: ${parsed.error.issues[0]?.message}` };
    const ctx = await getUserContext();
    if (!hasRole(ctx.roleName, ["SUPER_ADMIN", "BRANCH_ADMIN", "ACCOUNTANT"])) return { error: "Only an admin or accountant can import data" };
    const supabase = createClient();
    const dealers = parsed.data;

    // who is already on file: by LOA number (licence or party code) or MFMS ID
    const loas = dealers.map((d) => d.loa), ids = dealers.map((d) => d.mfms_id).filter(Boolean);
    const lic = await supabase.from("licences").select("party_id").eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId)
      .in("licence_number", loas).not("party_id", "is", null);
    if (lic.error) throw new Error(lic.error.message);
    const partyIds = (lic.data ?? []).map((l) => l.party_id as string);
    const or = [`code.in.(${loas.join(",")})`, ids.length && `mfms_id.in.(${ids.join(",")})`, ids.length && `mfms_id_retail.in.(${ids.join(",")})`, partyIds.length && `id.in.(${partyIds.join(",")})`].filter(Boolean).join(",");
    const found = await supabase.from("parties")
      .select("id, name, code, mfms_id, mfms_id_retail, is_active, licences!licences_party_id_fkey(licence_type, licence_number, valid_from, valid_to, renewal_date, is_loa, is_active, loa_level)")
      .eq("tenant_id", ctx.tenantId).eq("organisation_id", ctx.organisationId).or(or);
    if (found.error) throw new Error(found.error.message);
    const onFile = (found.data ?? []) as unknown as OnFile[];

    const outcomes: RegisterOutcome[] = [];
    for (const d of dealers) {
      const matches = onFile.filter((p) => p.code === d.loa || (d.mfms_id && [p.mfms_id, p.mfms_id_retail].includes(d.mfms_id)) || p.licences.some((l) => l.licence_number === d.loa));
      const fail = (message: string) => { outcomes.push({ loa: d.loa, result: "FAILED", message }); };
      if (matches.length > 1) { fail(`${matches.length} parties already carry this LOA number or MFMS ID (${matches.map((m) => m.name).join(", ")})`); continue; }
      const p = matches[0];
      if (!p) { outcomes.push(await add(d)); continue; }

      const current = p.licences.filter((l) => l.is_loa && l.is_active);
      const ferts = current.filter((l) => l.licence_type === "FERTILIZER");      // one for wholesale and one for retail at most
      const fert = ferts.find((l) => l.licence_number === d.loa) ?? ferts[0];
      if (!p.is_active) { fail(`${p.name} is archived in FertiLedger: restore it first`); continue; }
      if (p.mfms_id && d.mfms_id && ![p.mfms_id, p.mfms_id_retail].includes(d.mfms_id)) { fail(`${p.name} has MFMS ID ${p.mfms_id} in FertiLedger, ${d.mfms_id} in the register`); continue; }
      if (fert && fert.licence_number !== d.loa) { fail(`${p.name} has LOA ${fert.licence_number} in FertiLedger, ${d.loa} in the register`); continue; }
      if (!d.dates || (fert && fert.valid_to >= d.dates.expiry_date)) { outcomes.push({ loa: d.loa, result: "UNCHANGED" }); continue; }

      if (!p.mfms_id) {
        const { error } = await supabase.from("parties").update({ mfms_id: d.mfms_id, updated_by: ctx.userId }).eq("id", p.id).eq("tenant_id", ctx.tenantId);
        if (error) { fail(dbErrorMessage(new Error(error.message), "Could not save the MFMS ID")); continue; }
      }
      // the other LOAs go back unchanged, otherwise saving would archive them
      const { error } = await supabase.rpc("save_party_loas", { p_party: p.id, p_applicable: true, p_loas: [
        ...current.filter((l) => l !== fert).map((l) => ({ type: l.licence_type, level: l.loa_level, number: l.licence_number, issue_date: l.valid_from, renewal_date: l.renewal_date, expiry_date: l.valid_to, verified: false })),
        { type: "FERTILIZER", level: fert?.loa_level ?? null, number: d.loa, ...d.dates, verified: false },
      ] });
      if (error) { fail(error.message); continue; }
      await writeAuditLog({ ctx, action: "UPDATE", tableName: "parties", recordId: p.id, newValues: { loa: d.loa, ...d.dates }, reason: "O-form register import" });
      outcomes.push({ loa: d.loa, result: "LOA_UPDATED" });
    }
    revalidatePath("/master-data/parties");
    return { outcomes };
  } catch (err) {
    return { error: dbErrorMessage(err, "The register could not be imported.") };
  }
}

async function add(d: z.infer<typeof DealerSchema>): Promise<RegisterOutcome> {
  const { loa, dates, ...fields } = d;
  const fd = new FormData();
  for (const [k, v] of Object.entries({ ...fields, code: loa, party_type: "CUSTOMER", is_customer: "true", loa_applicable: "true",
    is_retailer_licensed: String(d.fert_authorization === "RETAILER"), is_wholesaler_licensed: String(d.fert_authorization === "WHOLESALER") })) fd.set(k, v);
  if (dates) {
    fd.set("loa_fert_number", loa); fd.set("loa_fert_issue_date", dates.issue_date);
    fd.set("loa_fert_renewal_date", dates.renewal_date ?? ""); fd.set("loa_fert_expiry_date", dates.expiry_date);
  } else fd.set("loa_pending", "true");
  const r = await addParty({}, fd);
  return r.success ? { loa, result: "ADDED" } : { loa, result: "FAILED", message: r.error ?? "Could not be saved" };
}
