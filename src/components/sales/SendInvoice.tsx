"use client";

import { useEffect, useState } from "react";
import { Copy, FileDown, Mail, MessageCircle, Send, X } from "lucide-react";
import { toast } from "sonner";
import { getInvoiceSendInfo } from "@/actions/sales-invoices";
import { gmailLink, invoiceMessage, mailtoLink, mobileNumbers, whatsappLink, whatsappNumber } from "@/lib/invoice-send";

/** "Send" on a posted invoice: save the PDF, then open WhatsApp / Gmail / the mail app with the message ready. */
export default function SendInvoice({ invoiceId, invoiceNumber, label, onPrintPage }: {
  invoiceId: string; invoiceNumber: string;
  /** show a full button with the word Send instead of the small icon */
  label?: boolean;
  /** already on the printed invoice: save the PDF from this page */
  onPrintPage?: boolean;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" onClick={() => setOpen(true)} title="Send by WhatsApp or email" aria-label={`Send ${invoiceNumber}`}
        className={label
          ? "inline-flex items-center gap-2 rounded-lg bg-leaf-700 px-4 py-2 text-sm font-medium text-white hover:bg-leaf-700/90"
          : "ml-1 inline-flex items-center rounded p-1 text-ink-muted hover:bg-surface-subtle hover:text-ink"}>
        <Send className="h-4 w-4" />{label && " Send"}
      </button>
      {open && <SendDialog invoiceId={invoiceId} invoiceNumber={invoiceNumber} onPrintPage={onPrintPage} onClose={() => setOpen(false)} />}
    </>
  );
}

function SendDialog({ invoiceId, invoiceNumber, onPrintPage, onClose }: { invoiceId: string; invoiceNumber: string; onPrintPage?: boolean; onClose: () => void }) {
  const [state, setState] = useState<"loading" | "ready" | "error">("loading");
  const [error, setError] = useState("");
  const [phones, setPhones] = useState<string[]>([]);
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [subject, setSubject] = useState("");
  const [body, setBody] = useState("");

  useEffect(() => {
    let live = true;
    getInvoiceSendInfo(invoiceId).then((r) => {
      if (!live) return;
      if (!r.info) { setError(r.error ?? "Could not load the invoice."); setState("error"); return; }
      const nums = mobileNumbers(r.info.phones);
      const m = invoiceMessage(r.info);
      setPhones(nums); setPhone(nums[0] ?? ""); setEmail(r.info.email ?? ""); setSubject(m.subject); setBody(m.body); setState("ready");
    }).catch(() => { if (live) { setError("Could not load the invoice. Check the connection and try again."); setState("error"); } });
    return () => { live = false; };
  }, [invoiceId]);
  useEffect(() => {
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") onClose(); };
    window.addEventListener("keydown", esc);
    return () => window.removeEventListener("keydown", esc);
  }, [onClose]);

  const badPhone = phone.trim() !== "" && !whatsappNumber(phone);
  const step = "text-xs font-semibold uppercase tracking-wide text-ink-muted";
  const btn = "btn btn-secondary inline-flex items-center gap-2 text-sm";
  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4 text-left font-sans print:hidden" onClick={onClose}>
      <div role="dialog" aria-modal="true" aria-label={`Send ${invoiceNumber}`} onClick={(e) => e.stopPropagation()}
        className="max-h-[92vh] w-full max-w-lg overflow-y-auto whitespace-normal rounded-xl bg-white shadow-xl">
        <div className="flex items-center justify-between border-b border-surface-border px-5 py-3">
          <p className="font-semibold text-ink">Send {invoiceNumber}</p>
          <button type="button" onClick={onClose} aria-label="Close"><X className="h-4 w-4" /></button>
        </div>
        {state === "loading" && <p className="p-5 text-sm text-ink-muted">Loading…</p>}
        {state === "error" && <p role="alert" className="m-5 rounded border border-red-200 bg-red-50 p-3 text-sm text-red-800">{error}</p>}
        {state === "ready" && (
          <div className="space-y-5 p-5">
            <section className="space-y-2">
              <p className={step}>1. Save the invoice as PDF</p>
              {onPrintPage
                ? <button type="button" onClick={() => window.print()} className={btn}><FileDown className="h-4 w-4" /> Save PDF</button>
                : <a href={`/sales/invoices/${invoiceId}/print?auto=1`} target="_blank" rel="noopener" className={btn}><FileDown className="h-4 w-4" /> Save PDF</a>}
              <p className="text-xs text-ink-muted">In the print window choose &quot;Save as PDF&quot;.</p>
            </section>

            <section className="space-y-2">
              <p className={step}>2. Check the message</p>
              <textarea aria-label="Message" value={body} onChange={(e) => setBody(e.target.value)} rows={11} className="input w-full text-sm" />
              <button type="button" className="inline-flex items-center gap-1 text-xs text-leaf-700 hover:underline"
                onClick={() => navigator.clipboard.writeText(body).then(() => toast.success("Message copied"), () => toast.error("Could not copy the message."))}>
                <Copy className="h-3 w-3" /> Copy message
              </button>
            </section>

            <section className="space-y-3">
              <p className={step}>3. Open, attach the PDF and press send</p>
              <div>
                <label className="form-label" htmlFor="send-phone">WhatsApp number</label>
                <div className="flex gap-2">
                  <input id="send-phone" value={phone} onChange={(e) => setPhone(e.target.value)} inputMode="tel" placeholder="10-digit mobile" className="input w-full" />
                  {badPhone
                    ? <span className={`${btn} cursor-not-allowed opacity-50`}><MessageCircle className="h-4 w-4" /> WhatsApp</span>
                    : <a href={whatsappLink(phone, body)} target="_blank" rel="noopener noreferrer" className="btn btn-primary inline-flex items-center gap-2 text-sm"><MessageCircle className="h-4 w-4" /> WhatsApp</a>}
                </div>
                {phones.length > 1 && (
                  <p className="mt-1 text-xs text-ink-muted">On file: {phones.map((p) => (
                    <button key={p} type="button" onClick={() => setPhone(p)} className="mr-2 text-leaf-700 hover:underline">{p}</button>))}</p>
                )}
                {badPhone && <p className="mt-1 text-xs text-red-600">This is not a 10-digit Indian mobile number.</p>}
                {phone.trim() === "" && <p className="mt-1 text-xs text-ink-muted">No mobile number: WhatsApp will ask you to choose a contact.</p>}
              </div>
              <div>
                <label className="form-label" htmlFor="send-email">Email address</label>
                <input id="send-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="customer@example.com" className="input w-full" />
                <div className="mt-2 flex flex-wrap gap-2">
                  <a href={gmailLink(email, subject, body)} target="_blank" rel="noopener noreferrer" className={btn}><Mail className="h-4 w-4" /> Gmail</a>
                  <a href={mailtoLink(email, subject, body)} className={btn}><Mail className="h-4 w-4" /> Other mail app</a>
                </div>
              </div>
            </section>
          </div>
        )}
      </div>
    </div>
  );
}
