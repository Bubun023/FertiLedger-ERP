/**
 * ACR limits (migration 074) through the REAL server actions: season, a blocking limit set by FMS compliance,
 * the check shown on the form, a refused farmer sale, an admin exception, the usage report.
 */
import { beforeAll, describe, expect, it } from "vitest";
import { signInAs, actAs } from "@/test/int/session";
import { admin, tag, today, form, mustSucceed, tenantId, seedStock } from "@/test/int/helpers";
import { getAgriSeasons, saveAgriSeason, saveAcrLimit, getAcrLimits, checkAcr, approveAcrOverride, getAcrUsage } from "@/actions/acr";
import { createFarmerSale, postFarmerSale } from "@/actions/farmer-sales";

const ids = {} as Record<string, string>;
let stock: Awaited<ReturnType<typeof seedStock>>;
const day = (n: number) => new Date(Date.now() + n * 864e5).toISOString().slice(0, 10);

function sale(n: number, qty: number) {
  return createFarmerSale({}, form({
    farmer_id: ids.farmer, product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, sale_at_location: stock.location,
    sale_date: today, qty_sold: qty, unit_of_measure: "BAG", selling_price_per_unit: 20, subsidy_per_unit: 0, gst_rate: 0,
    subsidy_type: "NONE", fms_dealer_id: `DLR-${tag}`, pos_transaction_id: `ACR-${tag}-${n}`, cash_received: qty * 20,
  }));
}

beforeAll(async () => {
  for (const u of ["admin", "fms", "viewer"] as const) await signInAs(u);
  actAs("admin");
  stock = await seedStock("ACR", 100, 10);
  ids.farmer = ((await admin.from("farmers").select("id").eq("first_name", "Ramesh").eq("tenant_id", await tenantId()).single()).data!).id;
  // a season around today (an earlier run on the same database may already have one)
  let season = (await getAgriSeasons()).find((s) => s.is_active && s.start_date <= today && s.end_date >= today);
  if (!season) {
    mustSucceed(await saveAgriSeason({ name: `Season ${tag}`, season_type: "OTHER", start_date: day(-30), end_date: day(30) }), "saveAgriSeason");
    season = (await getAgriSeasons()).find((s) => s.name === `Season ${tag}`)!;
  }
  ids.season = season.id;
  ids.seasonType = season.season_type;
});

describe("ACR limits", () => {
  it("FMS compliance sets a blocking limit; a viewer cannot", async () => {
    actAs("viewer");
    const v = await saveAcrLimit({ product_id: stock.product, season_type: ids.seasonType as "OTHER", max_qty_per_farmer: 1, max_qty_per_acre: null, enforcement: "BLOCK" });
    expect(v.success).toBe(false);
    actAs("fms");
    mustSucceed(await saveAcrLimit({ product_id: stock.product, season_type: ids.seasonType as "OTHER", max_qty_per_farmer: 10,
      max_qty_per_acre: null, enforcement: "BLOCK", note: `test ${tag}` }), "saveAcrLimit");
    expect((await getAcrLimits()).find((l) => l.product_id === stock.product)).toMatchObject({ max_qty_per_farmer: 10, enforcement: "BLOCK" });
    actAs("admin");
  });

  it("the form check shows what is left", async () => {
    const r = await checkAcr(ids.farmer, stock.product, today, 4);
    expect(r).toMatchObject({ status: "WITHIN", used: 0, limit: 10, remaining_after: 6, enforcement: "BLOCK" });
  });

  it("refuses a sale over the limit until an admin approves an exception", async () => {
    const a = await sale(1, 8);
    mustSucceed(a, "createFarmerSale 8");
    mustSucceed(await postFarmerSale(a.saleId!), "postFarmerSale 8");
    expect((await checkAcr(ids.farmer, stock.product, today, 5))?.status).toBe("OVER");

    const b = await sale(2, 5);
    mustSucceed(b, "createFarmerSale 5");
    const refused = await postFarmerSale(b.saleId!);
    expect(refused.error).toMatch(/^ACR limit/);

    actAs("fms");
    expect((await approveAcrOverride(b.saleId!, "farmer leased more land", "DAO/77")).success).toBe(false);
    actAs("admin");
    mustSucceed(await approveAcrOverride(b.saleId!, "farmer leased more land this season", "DAO/77"), "approveAcrOverride");
    mustSucceed(await postFarmerSale(b.saleId!), "postFarmerSale 5 with exception");
    const snap = (await admin.from("farmer_sales").select("acr_snapshot").eq("id", b.saleId!).single()).data!.acr_snapshot as Record<string, unknown>;
    expect(snap).toMatchObject({ status: "OVER", enforcement: "BLOCK" });
    expect(snap.override_id).toBeTruthy();
  });

  it("the usage report shows the farmer over the limit with one exception", async () => {
    const row = (await getAcrUsage(ids.season)).find((r) => r.farmer_id === ids.farmer && r.product_id === stock.product);
    expect(row).toMatchObject({ qty: 13, limit_qty: 10, status: "OVER", overrides: 1, enforcement: "BLOCK" });
    expect(await getAcrUsage()).toEqual([]);
  });
});
