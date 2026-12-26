import { describe, expect, it } from "vitest";
import { allocationLabel, canLift, freeQty, mayDecideAllocation, mayEnterAllocation, papersPending, toLift, type AllocationLine, type CompanyAllocation } from "@/lib/company-allocations";

const line = (qty: number, lifted_qty: number, orders: [number, number][] = []) =>
  ({ qty, lifted_qty, orders: orders.map(([q, l]) => ({ qty: q, lifted_qty: l })) }) as unknown as AllocationLine;
const alloc = (status: CompanyAllocation["status"], lines: AllocationLine[], valid_until: string | null = null) => ({ status, lines, valid_until });

describe("company allocations", () => {
  it("free = still to lift less what is set aside and not lifted", () => {
    expect(toLift(line(120, 70))).toBe(50);
    expect(freeQty(line(120, 70, [[100, 70], [20, 0]]))).toBe(0);
    expect(freeQty(line(0.3, 0.1))).toBe(0.2);
    expect(freeQty(line(120, 80, [[100, 70]]))).toBe(10);
  });
  it("labels", () => {
    const t = "2026-12-26";
    expect(allocationLabel(alloc("APPROVED", [line(10, 0)]), t).text).toBe("To lift");
    expect(allocationLabel(alloc("APPROVED", [line(10, 4)], t), t).text).toBe("Partly lifted");
    expect(allocationLabel(alloc("APPROVED", [line(10, 4)], "2026-12-25"), t).tone).toBe("danger");
    expect(allocationLabel(alloc("APPROVED", [line(10, 10)], "2026-12-25"), t).text).toBe("Fully lifted");
    expect(canLift(alloc("PENDING", [line(10, 0)]))).toBe(false);
  });
  it("papers and rights", () => {
    expect(papersPending({ liftings: [{ invoice_pending: false, mfms_pending: true }] as CompanyAllocation["liftings"] })).toBe(true);
    expect(papersPending({ liftings: [] })).toBe(false);
    expect([mayEnterAllocation("SALES_MANAGER"), mayEnterAllocation("STOCK_MANAGER"), mayDecideAllocation("STOCK_MANAGER"), mayDecideAllocation(null)]).toEqual([false, true, false, false]);
  });
});
