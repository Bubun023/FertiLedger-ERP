import { describe, expect, it } from "vitest";
import { ROLES, hasRole, isAdminRole, isDraftsOnly, roleLabel, showInMenu } from "@/lib/roles";
import { mayDecideRequest, mayRaiseRequest } from "@/lib/purchase-requests";
import { mayDecideAllocation, mayEnterMfmsRef, maySetAside } from "@/lib/company-allocations";

describe("roles", () => {
  it("only the 2s are drafts only, and no role acts as an admin", () => {
    expect(ROLES.filter((r) => isDraftsOnly(r.name)).map((r) => r.name)).toEqual(["CO_2", "DO_2"]);
    expect(ROLES.some((r) => r.actsAs?.some(isAdminRole))).toBe(false);
    expect(isDraftsOnly(null)).toBe(false);
  });
  it("the Manager passes the older roles' checks, not the admin ones", () => {
    expect(hasRole("MANAGER", ["ACCOUNTANT"])).toBe(true);
    expect(hasRole("MANAGER", ["SUPER_ADMIN", "BRANCH_ADMIN"])).toBe(false);
    expect([mayRaiseRequest("MANAGER"), mayDecideRequest("MANAGER"), mayDecideAllocation("MANAGER"), mayEnterMfmsRef("MANAGER")]).toEqual([true, false, false, true]);
    expect([maySetAside("CO_1"), mayRaiseRequest("CO_1"), mayRaiseRequest("DO_1"), mayRaiseRequest("DO_2"), mayRaiseRequest(null)]).toEqual([true, false, true, false, false]);
  });
  it("names", () => {
    expect(roleLabel("CO_2")).toBe("CO-2 (new Counter Operator)");
    expect(roleLabel(null)).toBe("");
  });
  it("the menu follows the grade", () => {
    expect(showInMenu("SUPER_ADMIN", "Administration", "/admin/users")).toBe(true);
    expect(showInMenu("MANAGER", "Bank", "/bank/accounts")).toBe(true);
    expect(showInMenu("CO_1", "Purchases", "/purchases/invoices")).toBe(false);
    expect(showInMenu("CO_1", "Sales", "/sales/counter")).toBe(true);
    expect(showInMenu("CO_2", "Sales", "/sales/counter")).toBe(false);
    expect(showInMenu("DO_2", "Purchases", "/purchases/invoices")).toBe(true);
    expect(showInMenu("CO_2", "Administration", "/admin/users")).toBe(false);
  });
});
