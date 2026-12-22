// Content of the invitation email. Pure functions (no I/O) so they can be unit tested.

export interface InviteEmailInput {
  organisationName: string;
  roleName: string;
  link: string;
  expiresOn: string | null; // YYYY-MM-DD
  invitedBy?: string | null;
}

const ROLE_LABELS: Record<string, string> = {
  SUPER_ADMIN: "Super Admin",
  BRANCH_ADMIN: "Branch Admin",
  ACCOUNTANT: "Accountant",
  SALES_MANAGER: "Sales Manager",
  STOCK_MANAGER: "Stock Manager",
  FMS_COMPLIANCE: "FMS Compliance",
  VIEWER: "Viewer",
};

export function roleLabel(role: string): string {
  return ROLE_LABELS[role] ?? role.replace(/_/g, " ").toLowerCase().replace(/\b\w/g, (c) => c.toUpperCase());
}

export function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

/** The app's own origin, without a trailing slash: APP_URL when set, otherwise from the request headers. */
export function resolveAppUrl(appUrl: string | undefined, host: string | null, proto: string | null): string | null {
  const fromEnv = appUrl?.trim().replace(/\/+$/, "");
  if (fromEnv && /^https?:\/\/[^\s/]+$/.test(fromEnv)) return fromEnv;
  const h = host?.split(",")[0].trim();
  if (!h || !/^[a-z0-9.-]+(:\d+)?$/i.test(h)) return null;
  const p = proto?.split(",")[0].trim() === "http" || /^(localhost|127\.0\.0\.1)(:\d+)?$/.test(h) ? "http" : "https";
  return `${p}://${h}`;
}

export function buildInviteEmail(i: InviteEmailInput): { subject: string; text: string; html: string } {
  const org = i.organisationName.trim() || "your company";
  const role = roleLabel(i.roleName);
  const by = i.invitedBy?.trim();
  const subject = `You're invited to ${org} on FertiLedger ERP`;
  const expiry = i.expiresOn ? `This link works once and expires on ${i.expiresOn}.` : "This link works once.";

  const text = [
    "Hello,",
    "",
    by
      ? `${by} has invited you to join ${org} on FertiLedger ERP as ${role}.`
      : `You have been invited to join ${org} on FertiLedger ERP as ${role}.`,
    "",
    "Open this link to set your name and password:",
    i.link,
    "",
    expiry,
    "If you already have a FertiLedger ERP login, sign in first and then open the link.",
    "If you were not expecting this, ignore this email.",
  ].join("\n");

  const e = escapeHtml;
  const lead = by
    ? `<strong>${e(by)}</strong> has invited you to join <strong>${e(org)}</strong> on FertiLedger ERP as <strong>${e(role)}</strong>.`
    : `You have been invited to join <strong>${e(org)}</strong> on FertiLedger ERP as <strong>${e(role)}</strong>.`;
  const html = `<!DOCTYPE html><html><body style="margin:0;padding:24px;background:#f5f7f5;font-family:Arial,Helvetica,sans-serif;color:#1f2937">
<table role="presentation" width="100%" style="max-width:520px;margin:0 auto;background:#ffffff;border:1px solid #e5e7eb;border-radius:8px">
<tr><td style="padding:24px">
<p style="margin:0 0 4px;font-size:13px;color:#15803d;font-weight:bold">FertiLedger ERP</p>
<p style="margin:0 0 16px;font-size:15px;line-height:1.5">${lead}</p>
<p style="margin:0 0 20px"><a href="${e(i.link)}" style="display:inline-block;background:#15803d;color:#ffffff;text-decoration:none;padding:10px 18px;border-radius:6px;font-size:14px;font-weight:bold">Accept invitation</a></p>
<p style="margin:0 0 8px;font-size:12px;color:#6b7280">Or copy this link into your browser:<br><span style="word-break:break-all">${e(i.link)}</span></p>
<p style="margin:0 0 8px;font-size:12px;color:#6b7280">${e(expiry)} If you already have a FertiLedger ERP login, sign in first and then open the link.</p>
<p style="margin:0;font-size:12px;color:#6b7280">If you were not expecting this, ignore this email.</p>
</td></tr></table></body></html>`;

  return { subject, text, html };
}
