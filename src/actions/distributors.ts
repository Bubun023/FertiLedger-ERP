"use server";

import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { getUserContext } from "./context";

export type DistributorParty = {
  id: string; name: string; gstin: string | null; district: string | null; is_distributor: boolean;
  /** the wholesale fertilizer licence that runs longest */
  licence: string | null; valid_to: string | null; verified: boolean | null;
};
export type DistributorRow = {
  party_id: string; product_id: string; product: string; code: string | null; category: string; unit: string;
  sold: number; sold_tonnes: number | null; sold_value: number; bought: number; bought_tonnes: number | null; bought_value: number; waiting: number;
};
export type DistributorTrade = { parties: DistributorParty[]; rows: DistributorRow[] };

const Period = z.object({ from: z.string().date("Choose both dates"), to: z.string().date("Choose both dates") })
  .refine((p) => p.from <= p.to, "The end date is before the start date.");

/** Goods really sold to and bought from other distributors (migration 102). */
export async function getDistributorTrade(raw: { from: string; to: string }): Promise<DistributorTrade | { error: string }> {
  try {
    const p = Period.safeParse(raw);
    if (!p.success) return { error: p.error.issues[0].message };
    await getUserContext();
    const { data, error } = await createClient().rpc("rpt_distributor_trade", { p_from: p.data.from, p_to: p.data.to });
    if (error) throw error;
    return data as DistributorTrade;
  } catch (e) { return { error: dbErrorMessage(e, "Could not load the distributor trade.") }; }
}
