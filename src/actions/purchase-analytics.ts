"use server";

import { z } from "zod";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import { MAX_MONTHS, monthsBetween, type Analytics } from "@/lib/purchase-analytics";
import { getUserContext } from "./context";

const Schema = z.object({
  from: z.string().date("Choose both dates"), to: z.string().date("Choose both dates"),
  by: z.enum(["SUPPLIER", "PRODUCT"]),
  kind: z.enum(["COMPANY", "WHOLESALER", "UNMARKED"]).nullish(),
  category: z.string().max(40).nullish(),
  supplier: z.string().uuid().nullish(), product: z.string().uuid().nullish(),
});

/** Posted purchase invoices by supplier or product and month. */
export async function getPurchaseAnalytics(raw: z.input<typeof Schema>): Promise<Analytics | { error: string }> {
  try {
    const p = Schema.safeParse(raw);
    if (!p.success) return { error: p.error.issues[0].message };
    const f = p.data;
    if (f.to < f.from) return { error: "The end date is before the start date." };
    if (monthsBetween(f.from, f.to).length > MAX_MONTHS) return { error: `Choose at most ${MAX_MONTHS} months.` };
    await getUserContext();
    const { data, error } = await createClient().rpc("rpt_purchase_analytics", {
      p_from: f.from, p_to: f.to, p_by: f.by, p_kind: f.kind ?? null, p_category: f.category ?? null, p_supplier: f.supplier ?? null, p_product: f.product ?? null,
    });
    if (error) throw error;
    return data as Analytics;
  } catch (e) { return { error: dbErrorMessage(e, "Could not load the purchase analytics.") }; }
}
