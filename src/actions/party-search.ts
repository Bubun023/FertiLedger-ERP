"use server";
// The search box for a customer on a form (migration 105): a few parties at a time instead of the whole master.

import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext } from "./context";

export interface FoundParty {
  id: string; name: string; code: string | null; gstin: string | null; phone: string | null; address: string | null; place: string | null; district: string | null;
  fert_authorization: string | null; state_code: string | null; credit_days: number | null; approval: string; is_active: boolean;
}

async function read(args: { p_q?: string | null; p_kind?: "CUSTOMER" | "SUPPLIER"; p_ids?: string[] }): Promise<{ rows: FoundParty[]; total: number }> {
  await getUserContext();
  const { data, error } = await createClient().rpc("rpt_find_parties", args);
  if (error) throw new Error(dbErrorMessage(error, "Could not search the parties."));
  return data as { rows: FoundParty[]; total: number };
}

/** Active customers: the first 20 that match, and how many there are. */
export async function findCustomers(search = "") {
  return read({ p_q: search.trim().slice(0, 100) || null, p_kind: "CUSTOMER" });
}

/** These parties, archived ones too. */
export async function getPartiesById(ids: string[]): Promise<FoundParty[]> {
  const list = Array.from(new Set(ids)).filter((id) => z.string().uuid().safeParse(id).success);
  return list.length ? (await read({ p_ids: list })).rows : [];
}
