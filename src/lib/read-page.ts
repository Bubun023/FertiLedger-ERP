import { createClient } from "@/lib/supabase/server";
import { VOUCHER_PAGE_SIZE } from "@/lib/voucher-list";

type Filters = { status: string; show: string; q: string; from: string; to: string; page: number };
/** Server only: one page of a list that a rpt_* function searches, counts and totals (migrations 095, 096). Throws on a failed query. */
export async function readPage<L extends { filters: Filters }>(fn: string, f: L["filters"]): Promise<L> {
  const { data, error } = await createClient().rpc(fn, {
    p_status: f.status === "ALL" ? null : f.status, p_show: f.show === "ALL" ? null : f.show,
    p_q: f.q || null, p_from: f.from || null, p_to: f.to || null, p_page: f.page, p_size: VOUCHER_PAGE_SIZE,
  });
  if (error) throw new Error(error.message);
  const { page, ...list } = data as Omit<L, "filters"> & { page: number };
  return { ...list, filters: { ...f, page } } as unknown as L;
}
