import { describe, expect, it } from "vitest";
import { debitLine, netRate } from "../debit-notes";

const l = { bought_qty: 587, returned_qty: 0, debited_value: 0, taxable_amount: 1158619.02, gst_rate: 5 };
describe("debit note lines", () => {
  it("the rate offered is the one after discount, over paid and free units", () => expect(netRate(l)).toBe(1973.7973));
  it("the whole lot goes back at exactly the billed value; part of it, or another rate, is quantity x rate", () => {
    expect(debitLine(l, 587, netRate(l), true, false)).toMatchObject({ taxable: 1158619.02, cgst: 28965.48, sgst: 28965.48 });
    expect(debitLine(l, 100, netRate(l), true, false).taxable).toBe(197379.73);
    expect(debitLine(l, 587, 10, true, false).taxable).toBe(5870);
    const rest = { ...l, returned_qty: 100, debited_value: 197379.73 };
    expect(debitLine(rest, 487, netRate(l), true, false).taxable).toBe(961239.29);
    // a price claim made before: the value left is not the value of the goods left
    expect(debitLine({ ...l, debited_value: 5000 }, 587, netRate(l), true, false).taxable).toBe(1158619.02);
  });
});
