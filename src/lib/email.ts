// SERVER ONLY (import it from server actions). No variable here is NEXT_PUBLIC_, so Next.js never ships them to the browser.
// Configure on the server (Vercel > Settings > Environment Variables), never in the browser. Either:
//   Gmail (used when both are set):
//     GMAIL_USER          the Gmail address that sends, e.g. yourcompany@gmail.com
//     GMAIL_APP_PASSWORD  a Google App Password for that account (needs 2-Step Verification), NOT the normal password
//     EMAIL_FROM_NAME     optional sender name shown to the recipient (default "FertiLedger ERP")
//   or Resend's HTTPS API (https://resend.com/docs/api-reference/emails/send-email):
//     RESEND_API_KEY      the API key from Resend
//     EMAIL_FROM          a sender on a domain verified in Resend, e.g. "FertiLedger ERP <invites@yourcompany.in>"
//   APP_URL               optional, the public address of the app (used in links), e.g. https://erp.yourcompany.in
import { smtpSend } from "./smtp";

export interface OutgoingEmail {
  to: string;
  subject: string;
  text: string;
  html: string;
  replyTo?: string | null;
}

function gmailConfig(): { user: string; pass: string } | null {
  const user = process.env.GMAIL_USER?.trim();
  const pass = process.env.GMAIL_APP_PASSWORD?.replace(/\s+/g, "");   // Google shows it in groups of four
  return user && pass ? { user, pass } : null;
}

export function emailConfigured(): boolean {
  return Boolean(gmailConfig() || (process.env.RESEND_API_KEY?.trim() && process.env.EMAIL_FROM?.trim()));
}

/** Never throws: returns { sent: false, error } so a failed email never undoes the work that triggered it. */
export async function sendEmail(m: OutgoingEmail): Promise<{ sent: boolean; id?: string; error?: string }> {
  const gmail = gmailConfig();
  if (gmail) {
    const name = (process.env.EMAIL_FROM_NAME?.trim() || "FertiLedger ERP").replace(/[\r\n"<>]/g, "");
    try {
      await smtpSend({ host: "smtp.gmail.com", port: 465, user: gmail.user, pass: gmail.pass },
        { from: `${name} <${gmail.user}>`, to: m.to, subject: m.subject, text: m.text, html: m.html, replyTo: m.replyTo });
      return { sent: true };
    } catch (err) {
      return { sent: false, error: `Email could not be sent through Gmail: ${err instanceof Error ? err.message : String(err)}` };
    }
  }

  const key = process.env.RESEND_API_KEY?.trim();
  const from = process.env.EMAIL_FROM?.trim();
  if (!key || !from) return { sent: false, error: "Email is not set up (GMAIL_USER / GMAIL_APP_PASSWORD, or RESEND_API_KEY / EMAIL_FROM, missing)." };

  try {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from,
        to: [m.to],
        subject: m.subject,
        text: m.text,
        html: m.html,
        ...(m.replyTo ? { reply_to: m.replyTo } : {}),
      }),
      signal: AbortSignal.timeout(10_000),
      cache: "no-store",
    });
    const body = (await res.json().catch(() => ({}))) as { id?: string; message?: string; name?: string };
    if (!res.ok) return { sent: false, error: `Email service refused (${res.status}): ${body.message ?? body.name ?? "unknown error"}` };
    return { sent: true, id: body.id };
  } catch (err) {
    return { sent: false, error: `Email could not be sent: ${err instanceof Error ? err.message : String(err)}` };
  }
}
