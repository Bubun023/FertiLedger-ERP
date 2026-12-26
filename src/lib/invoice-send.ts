// Sending a posted invoice by WhatsApp or email. Nothing is sent by the server: these functions build the message and the
// links that open WhatsApp / Gmail / the mail app with it, and the user attaches the PDF and presses send. Pure, unit tested.

export interface InvoiceSendInfo {
  invoiceNumber: string;
  invoiceDate: string;        // YYYY-MM-DD
  isMemo: boolean;
  /** paid at the counter / cash sale: no balance is mentioned */
  isCash: boolean;
  amount: number;
  balance: number;
  dueDate: string | null;
  customerName: string | null;
  companyName: string;
  /** as written on the invoice and the party, may be badly formatted */
  phones: string[];
  email: string | null;
}

const dmy = (iso: string) => iso.slice(0, 10).split("-").reverse().join("-");
const inr = (n: number) => `₹${n.toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

/** An Indian mobile number as WhatsApp wants it (91 + 10 digits), or null when it is not one (landline, short, blank). */
export function whatsappNumber(raw: string | null | undefined): string | null {
  const d = (raw ?? "").replace(/\D/g, "").replace(/^0+/, "");
  const m = /^(?:91)?([6-9]\d{9})$/.exec(d);
  return m ? `91${m[1]}` : null;
}

/** The distinct mobile numbers (10 digits) found in the given fields; one field may hold two numbers, e.g. "98… / 97…". */
export function mobileNumbers(fields: (string | null | undefined)[]): string[] {
  const out: string[] = [];
  for (const f of fields) {
    for (const part of (f ?? "").split(/[/,;&|]|\bor\b/i)) {
      const n = whatsappNumber(part)?.slice(2);
      if (n && !out.includes(n)) out.push(n);
    }
  }
  return out;
}

export function invoiceMessage(i: InvoiceSendInfo): { subject: string; body: string } {
  const what = i.isMemo ? "cash memo" : "tax invoice";
  const lines = [
    `Dear ${i.customerName?.trim() || "Customer"},`,
    "",
    `Please find attached our ${what} ${i.invoiceNumber} dated ${dmy(i.invoiceDate)}.`,
    `Amount: ${inr(i.amount)}`,
  ];
  if (!i.isCash) {
    lines.push(`Balance due: ${i.balance > 0 ? inr(i.balance) : "nil"}`);
    if (i.balance > 0 && i.dueDate) lines.push(`Due date: ${dmy(i.dueDate)}`);
  }
  lines.push("", "Thank you,", i.companyName);
  return { subject: `${i.isMemo ? "Cash memo" : "Tax invoice"} ${i.invoiceNumber} from ${i.companyName}`, body: lines.join("\n") };
}

/** Without a valid number WhatsApp asks which contact to send to. */
export function whatsappLink(phone: string, body: string): string {
  const n = whatsappNumber(phone);
  return `https://wa.me/${n ?? ""}?text=${encodeURIComponent(body)}`;
}
export function gmailLink(to: string, subject: string, body: string): string {
  return `https://mail.google.com/mail/?view=cm&fs=1&to=${encodeURIComponent(to.trim())}&su=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`;
}
export function mailtoLink(to: string, subject: string, body: string): string {
  return `mailto:${encodeURIComponent(to.trim())}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body.replace(/\n/g, "\r\n"))}`;
}

/** Page title of the printed invoice: browsers use it as the file name of "Save as PDF", where "/" is not allowed. */
export function invoiceFileName(invoiceNumber: string, companyName: string): string {
  return `${invoiceNumber} ${companyName}`.replace(/[\\/:*?"<>|]+/g, "-").replace(/\s+/g, " ").trim();
}
