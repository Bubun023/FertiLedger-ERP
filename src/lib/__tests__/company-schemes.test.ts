import { describe, it, expect } from "vitest";
import { schemeEntitlement, settlementSupplierDebit, claimOutstanding } from "../company-schemes";

describe("schemeEntitlement (mirrors calc_scheme_entitlement)", () => {
  it("per unit: qty x rate", () => {
    expect(schemeEntitlement("PER_UNIT", 5, 0, 90, 18000)).toBe(450);
  });
  it("percent of value, rounded to paise", () => {
    expect(schemeEntitlement("PERCENT_OF_VALUE", 2, 0, 0, 23000)).toBe(460);
    expect(schemeEntitlement("PERCENT_OF_VALUE", 1.25, 0, 0, 1234.56)).toBe(15.43);
  });
  it("fixed ignores purchases", () => {
    expect(schemeEntitlement("FIXED", 0, 7500, 0, 0)).toBe(7500);
  });
  it("returns larger than purchases never give a negative entitlement", () => {
    expect(schemeEntitlement("PER_UNIT", 5, 0, -10, -2000)).toBe(0);
    expect(schemeEntitlement("PERCENT_OF_VALUE", 2, 0, -10, -2000)).toBe(0);
  });
});

describe("settlementSupplierDebit", () => {
  it("a bank receipt does not touch the supplier account", () => {
    expect(settlementSupplierDebit("BANK_RECEIPT", 100, 5, 5, 0)).toBe(0);
  });
  it("a financial credit note reduces the payable by its value only", () => {
    expect(settlementSupplierDebit("CREDIT_NOTE", 50, 9, 9, 0)).toBe(50);
  });
  it("a GST credit note reduces the payable by value plus GST", () => {
    expect(settlementSupplierDebit("GST_CREDIT_NOTE", 200, 5, 5, 0)).toBe(210);
    expect(settlementSupplierDebit("GST_CREDIT_NOTE", 200, 0, 0, 10)).toBe(210);
  });
});

describe("claimOutstanding", () => {
  it("accepted less settled less written off", () => {
    expect(claimOutstanding({ accepted_amount: 400, settled_amount: 350, written_off_amount: 0 })).toBe(50);
    expect(claimOutstanding({ accepted_amount: 400, settled_amount: 350, written_off_amount: 50 })).toBe(0);
  });
});
