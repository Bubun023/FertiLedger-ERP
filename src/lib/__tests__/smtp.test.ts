import { describe, expect, it } from "vitest";
import { addressOf, buildMimeMessage, dotStuff, encodeHeader } from "@/lib/smtp";

const b64 = (s: string) => Buffer.from(s, "utf8").toString("base64");

describe("smtp helpers", () => {
  it("takes the bare address out of a mailbox", () => {
    expect(addressOf("FertiLedger ERP <a@gmail.com>")).toBe("a@gmail.com");
    expect(addressOf(" b@x.in ")).toBe("b@x.in");
  });

  it("encodes non-ASCII headers and leaves ASCII alone", () => {
    expect(encodeHeader("Your invitation")).toBe("Your invitation");
    expect(encodeHeader("आमंत्रण")).toBe(`=?UTF-8?B?${b64("आमंत्रण")}?=`);
  });

  it("dot-stuffs lines that start with a dot", () => {
    expect(dotStuff(".a\r\nb\r\n.c")).toBe("..a\r\nb\r\n..c");
    expect(dotStuff("a.b")).toBe("a.b");
  });
});

describe("buildMimeMessage", () => {
  const msg = buildMimeMessage({
    from: "FertiLedger ERP <sender@gmail.com>", to: "Guest <guest@x.in>", subject: "Join FertiLedger",
    text: "Open the link", html: "<p>Open the link</p>", replyTo: "Admin <admin@x.in>",
    date: new Date("2026-12-24T10:00:00Z"), boundary: "B1",
  });

  it("has the headers a mail server expects, with CRLF line endings", () => {
    expect(msg).toContain('From: "FertiLedger ERP" <sender@gmail.com>\r\n');
    expect(msg).toContain("To: guest@x.in\r\n");
    expect(msg).toContain("Reply-To: admin@x.in\r\n");
    expect(msg).toContain("Subject: Join FertiLedger\r\n");
    expect(msg).toContain("Date: Thu, 24 Dec 2026 10:00:00 +0000\r\n");
    expect(msg).toMatch(/Message-ID: <[0-9a-f]{32}@gmail\.com>\r\n/);
    expect(msg).toContain('Content-Type: multipart/alternative; boundary="B1"');
    expect(msg.replace(/\r\n/g, "")).not.toContain("\n");
  });

  it("carries the text and HTML parts base64-encoded", () => {
    expect(msg).toContain(`--B1\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n${b64("Open the link")}\r\n`);
    expect(msg).toContain(b64("<p>Open the link</p>"));
    expect(msg.trimEnd().endsWith("--B1--")).toBe(true);
  });

  it("wraps long bodies at 76 characters", () => {
    const long = buildMimeMessage({ from: "a@b.c", to: "d@e.f", subject: "s", text: "x".repeat(500), html: "y", boundary: "B" });
    const body = long.split("Content-Transfer-Encoding: base64\r\n\r\n")[1].split("\r\n--B")[0];
    expect(body.split("\r\n").every((l) => l.length <= 76)).toBe(true);
  });

  it("refuses header injection", () => {
    expect(() => buildMimeMessage({ from: "a@b.c", to: "d@e.f\r\nBcc: x@y.z", subject: "s", text: "t", html: "h" })).toThrow(/line breaks/);
    expect(() => buildMimeMessage({ from: "a@b.c", to: "d@e.f", subject: "s\nBcc: x@y.z", text: "t", html: "h" })).toThrow(/line breaks/);
  });
});
