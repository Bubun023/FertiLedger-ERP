import { describe, expect, it } from "vitest";
import { gmailLink, invoiceFileName, invoiceMessage, mailtoLink, mobileNumbers, whatsappLink, whatsappNumber, type InvoiceSendInfo } from "../invoice-send";

const inv: InvoiceSendInfo = {
  invoiceNumber: "INV/26-27/00001", invoiceDate: "2026-12-26", isMemo: false, isCash: false, amount: 123150, balance: 23150.5, dueDate: "2027-01-10",
  customerName: "RAM & SONS(RAM DAS)", companyName: "Demo Agro", phones: [], email: null,
};

describe("whatsappNumber", () => {
  it("accepts the ways an Indian mobile is written", () => {
    for (const s of ["9876543210", "+91 98765 43210", "098765-43210", "919876543210", "0091 9876543210"]) expect(whatsappNumber(s)).toBe("919876543210");
  });
  it("refuses landlines, short and foreign-looking numbers", () => {
    for (const s of ["", null, "03222-255123", "98765", "5876543210", "98765432101"]) expect(whatsappNumber(s)).toBeNull();
  });
});

it("finds every distinct mobile, also two in one field", () => {
  expect(mobileNumbers(["9876543210 / 8765432109", "+919876543210", null, "03222 255123"])).toEqual(["9876543210", "8765432109"]);
});

describe("invoiceMessage", () => {
  it("states number, amount, balance and due date", () => {
    const m = invoiceMessage(inv);
    expect(m.subject).toBe("Tax invoice INV/26-27/00001 from Demo Agro");
    expect(m.body).toContain("tax invoice INV/26-27/00001 dated 26-12-2026");
    expect(m.body).toContain("Amount: ₹1,23,150.00\nBalance due: ₹23,150.50\nDue date: 10-01-2027");
  });
  it("gives no due date once nothing is due, and no balance on a cash sale", () => {
    const paid = invoiceMessage({ ...inv, balance: 0 }).body;
    expect(paid).toContain("Balance due: nil");
    expect(paid).not.toContain("Due date");
    const cash = invoiceMessage({ ...inv, isMemo: true, isCash: true, customerName: null });
    expect(cash.body).not.toContain("Balance");
    expect(cash.body).toContain("Dear Customer");
    expect(cash.subject).toMatch(/^Cash memo/);
  });
});

it("builds links that carry the text unchanged", () => {
  const { subject, body } = invoiceMessage(inv);
  const wa = new URL(whatsappLink("98765 43210", body));
  expect(wa.pathname).toBe("/919876543210");
  expect(wa.searchParams.get("text")).toBe(body);
  expect(new URL(whatsappLink("", body)).pathname).toBe("/");
  const g = new URL(gmailLink(" a+b@x.in ", subject, body));
  expect([g.searchParams.get("to"), g.searchParams.get("su"), g.searchParams.get("body")]).toEqual(["a+b@x.in", subject, body]);
  expect(mailtoLink("a@x.in", subject, body)).toContain("%26%20SONS");
});

it("makes a usable PDF file name", () => {
  expect(invoiceFileName("INV/26-27/00001", "Demo Agro")).toBe("INV-26-27-00001 Demo Agro");
});
