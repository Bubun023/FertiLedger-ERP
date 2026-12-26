// What the Send button loads for a posted invoice, through the real actions.
import { beforeAll, expect, it } from "vitest";
import { admin, tag, today, form, mustSucceed, seedStock, licenceCustomer, idByName } from "@/test/int/helpers";
import { actAs, signInAs } from "@/test/int/session";
import { createSalesInvoice, getInvoiceSendInfo, postSalesInvoice } from "@/actions/sales-invoices";
import { addParty } from "@/actions/parties";
import { invoiceMessage, mobileNumbers } from "@/lib/invoice-send";

let invoice: string;
beforeAll(async () => {
  for (const u of ["admin", "viewer"] as const) await signInAs(u);
  actAs("admin");
  mustSucceed(await addParty({}, form({ name: `Send Cust ${tag}`, party_type: "CUSTOMER", is_customer: true, gst_status: "UNREGISTERED",
    phone: "9876543210", alt_phone: "8765432109", email: "send@example.com" })), "addParty");
  const customer = await idByName("parties", `Send Cust ${tag}`);
  await admin.from("parties").update({ approval_status: "APPROVED" }).eq("id", customer);
  await licenceCustomer(customer);
  const stock = await seedStock("SND", 50, 10);
  const r = await createSalesInvoice({}, form({ invoice_date: today, sale_type: "CREDIT", customer_id: customer, from_location: stock.location, is_interstate: false, payment_terms_days: 15 },
    [{ product_id: stock.product, hsn_code: "3102", batch_id: stock.batch, qty: 10, unit_of_measure: "BAG", unit_price: 300, gst_rate: 5 }]));
  mustSucceed(r, "createSalesInvoice");
  invoice = r.invoiceId!;
});

it("refuses a draft and an unknown id", async () => {
  expect((await getInvoiceSendInfo(invoice)).error).toMatch(/posted/);
  expect((await getInvoiceSendInfo("nonsense")).error).toMatch(/not found/);
});
it("gives the customer's numbers, email, amount and due date once posted, to a viewer too", async () => {
  mustSucceed(await postSalesInvoice(invoice), "post");
  actAs("viewer");
  const { info, error } = await getInvoiceSendInfo(invoice);
  expect(error).toBeUndefined();
  expect(info).toMatchObject({ amount: 3150, balance: 3150, isCash: false, isMemo: false, email: "send@example.com" });
  expect(mobileNumbers(info!.phones)).toEqual(["9876543210", "8765432109"]);
  expect(info!.dueDate).not.toBeNull();
  expect(info!.companyName).not.toBe("");
  expect(invoiceMessage(info!).body).toMatch(/Balance due: ₹3,150\.00\nDue date: /);
});
