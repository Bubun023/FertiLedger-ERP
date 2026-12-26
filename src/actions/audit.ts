"use server";

import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { typeTables, type AuditFilter, type AuditPage } from "@/lib/audit";
import { getUserContext } from "./context";

const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional().or(z.literal(""));
const uuid = z.string().uuid().optional().or(z.literal(""));
const schema = z.object({
  from: day, to: day, kind: z.string().max(20).optional(), type: z.string().max(60).optional(), user: uuid,
  search: z.string().max(100).optional(), record: uuid, group: uuid, items: z.boolean().optional(),
});

/** Entries of the audit log, newest first. Needs audit_log.read (checked in the database). */
export async function getAuditLog(filter: AuditFilter = {}, offset = 0, limit = 50): Promise<AuditPage> {
  await getUserContext();
  const f = schema.parse(filter);
  const { data, error } = await createClient().rpc("rpt_audit_log", {
    p_from: f.from || null, p_to: f.to || null, p_kinds: f.kind ? [f.kind] : null, p_tables: typeTables(f.type), p_user: f.user || null,
    p_search: f.search || null, p_record: f.record || null, p_group: f.group || null, p_items: f.items ?? false, p_limit: limit, p_offset: offset,
  });
  if (error) throw new Error(error.message);
  return data as AuditPage;
}

/** For the screen: an error comes back as text instead of being thrown (thrown messages are hidden in production). */
export async function loadAuditLog(filter: AuditFilter, offset = 0, limit = 50): Promise<{ data: AuditPage } | { error: string }> {
  try { return { data: await getAuditLog(filter, offset, limit) }; }
  catch (e) { return { error: dbErrorMessage(e, "The audit log could not be read.") }; }
}

export async function getAuditPeople(): Promise<{ id: string; name: string }[]> {
  await getUserContext();
  const { data, error } = await createClient().rpc("audit_people");
  if (error) throw new Error(error.message);
  return (data ?? []) as { id: string; name: string }[];
}
