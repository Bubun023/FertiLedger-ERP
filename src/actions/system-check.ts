"use server";

// Which database is this site connected to, and has it had every migration? (Administration > System Check)
import { createClient } from "@/lib/supabase/server";
import { SCHEMA_PROBES, probeStatus, projectRef, type ProbeStatus } from "@/lib/schema-check";
import { getUserContext } from "./context";

export type SystemCheckRow = { migration: string; what: string; object: string; status: ProbeStatus; detail: string | null };
export type SystemCheck = { project: string; rows: SystemCheckRow[] };

const isAdmin = (role: string | null) => role === "SUPER_ADMIN" || role === "BRANCH_ADMIN";

async function probe(from: string): Promise<SystemCheckRow[]> {
  const supabase = createClient();
  return Promise.all(SCHEMA_PROBES.filter((p) => p.migration >= from).map(async (p) => {
    const { error } = p.rpc !== undefined ? await supabase.rpc(p.rpc) : await supabase.from(p.table).select(p.column).limit(1);
    return { migration: p.migration, what: p.what, object: p.rpc !== undefined ? `${p.rpc}()` : `${p.table}.${p.column}`, status: probeStatus(error), detail: error?.message ?? null };
  }));
}

/** Admins only; null for everyone else. */
export async function getSystemCheck(): Promise<SystemCheck | null> {
  if (!isAdmin((await getUserContext()).roleName)) return null;
  return { project: projectRef(process.env.NEXT_PUBLIC_SUPABASE_URL), rows: await probe("000") };
}

/** Recent migrations the database has not had, for the notice on an admin's dashboard. */
export async function getMissingUpdates(): Promise<string[]> {
  if (!isAdmin((await getUserContext()).roleName)) return [];
  return Array.from(new Set((await probe("071")).filter((r) => r.status === "MISSING").map((r) => r.migration)));
}
