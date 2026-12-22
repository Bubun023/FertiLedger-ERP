import { describe, expect, it } from "vitest";
import { buildInviteEmail, escapeHtml, resolveAppUrl, roleLabel } from "../invite-email";

describe("invite email", () => {
  const base = { organisationName: "Kisan Agro", roleName: "ACCOUNTANT", link: "https://erp.example.in/invite/abc123", expiresOn: "2026-12-29" };

  it("names the company, role, link and expiry in both versions", () => {
    const m = buildInviteEmail({ ...base, invitedBy: "Ravi Das" });
    expect(m.subject).toBe("You're invited to Kisan Agro on FertiLedger ERP");
    expect(m.text).toContain("Ravi Das has invited you to join Kisan Agro on FertiLedger ERP as Accountant.");
    expect(m.text).toContain(base.link);
    expect(m.text).toContain("expires on 2026-12-29");
    expect(m.html).toContain(`href="${base.link}"`);
    expect(m.html).toContain("<strong>Accountant</strong>");
  });

  it("reads naturally without an inviter name", () => {
    const m = buildInviteEmail({ ...base, invitedBy: null });
    expect(m.text).toContain("You have been invited to join Kisan Agro on FertiLedger ERP as Accountant.");
    expect(m.html).toContain("You have been invited to join");
  });

  it("escapes names so they cannot inject HTML", () => {
    const m = buildInviteEmail({ ...base, organisationName: `<script>x</script> & "Co"`, invitedBy: "<b>Eve</b>" });
    expect(m.html).not.toContain("<script>");
    expect(m.html).not.toContain("<b>Eve</b>");
    expect(m.html).toContain("&lt;script&gt;x&lt;/script&gt; &amp; &quot;Co&quot;");
    expect(escapeHtml(`'`)).toBe("&#39;");
  });

  it("falls back when the company has no name", () => {
    expect(buildInviteEmail({ ...base, organisationName: "  " }).subject).toBe("You're invited to your company on FertiLedger ERP");
  });

  it("labels roles", () => {
    expect(roleLabel("FMS_COMPLIANCE")).toBe("FMS Compliance");
    expect(roleLabel("SOME_NEW_ROLE")).toBe("Some New Role");
  });
});

describe("resolveAppUrl", () => {
  it("prefers APP_URL and trims the slash", () => {
    expect(resolveAppUrl("https://erp.example.in/", "evil.test", "https")).toBe("https://erp.example.in");
  });
  it("ignores a malformed APP_URL and uses the request host", () => {
    expect(resolveAppUrl("erp.example.in", "fertiledger.vercel.app", "https")).toBe("https://fertiledger.vercel.app");
  });
  it("uses http for localhost and the first forwarded value", () => {
    expect(resolveAppUrl(undefined, "localhost:3000", null)).toBe("http://localhost:3000");
    expect(resolveAppUrl(undefined, "a.example.in, b.example.in", "https, http")).toBe("https://a.example.in");
  });
  it("refuses a host that is not a plain host name", () => {
    expect(resolveAppUrl(undefined, "evil.test/path?x=", "https")).toBeNull();
    expect(resolveAppUrl(undefined, null, null)).toBeNull();
  });
});
