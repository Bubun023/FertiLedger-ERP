// SERVER ONLY (import it from server actions). The key is not NEXT_PUBLIC_, so Next.js never ships it to the browser.
// Sends email through Resend's HTTPS API (https://resend.com/docs/api-reference/emails/send-email).
// Configure on the server (Vercel > Settings > Environment Variables), never in the browser:
//   RESEND_API_KEY  the API key from Resend
//   EMAIL_FROM      a sender on a domain verified in Resend, e.g. "FertiLedger ERP <invites@yourcompany.in>"
//   APP_URL         optional, the public address of the app (used in links), e.g. https://erp.yourcompany.in

export interface OutgoingEmail {
  to: string;
  subject: string;
  text: string;
  html: string;
  replyTo?: string | null;
}

export function emailConfigured(): boolean {
  return Boolean(process.env.RESEND_API_KEY?.trim() && process.env.EMAIL_FROM?.trim());
}

/** Never throws: returns { sent: false, error } so a failed email never undoes the work that triggered it. */
export async function sendEmail(m: OutgoingEmail): Promise<{ sent: boolean; id?: string; error?: string }> {
  const key = process.env.RESEND_API_KEY?.trim();
  const from = process.env.EMAIL_FROM?.trim();
  if (!key || !from) return { sent: false, error: "Email is not set up (RESEND_API_KEY / EMAIL_FROM missing)." };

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
