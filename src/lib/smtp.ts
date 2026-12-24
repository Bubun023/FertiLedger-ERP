// SERVER ONLY. A minimal SMTP client (implicit TLS, AUTH LOGIN) built on Node's own `tls` module, so no package is needed.
// Used to send invitation emails through Gmail (smtp.gmail.com:465) with a Google App Password.
import { connect, type TLSSocket } from "node:tls";
import { randomBytes } from "node:crypto";

export interface SmtpConfig {
  host: string;
  port: number;
  user: string;
  pass: string;
  timeoutMs?: number;
  ca?: string;           // extra trusted certificate (tests only)
}

export interface MimeMessage {
  from: string;          // "Name <addr>" or "addr"
  to: string;
  subject: string;
  text: string;
  html: string;
  replyTo?: string | null;
  date?: Date;
  boundary?: string;     // for tests
  messageIdDomain?: string;
}

/** Bare address out of "Name <addr>". */
export function addressOf(s: string): string {
  const m = s.match(/<([^>]+)>/);
  return (m ? m[1] : s).trim();
}

/** RFC 2047 encoded-word for non-ASCII header text; ASCII is returned unchanged. */
export function encodeHeader(s: string): string {
  // eslint-disable-next-line no-control-regex
  return /^[\x20-\x7e]*$/.test(s) ? s : `=?UTF-8?B?${Buffer.from(s, "utf8").toString("base64")}?=`;
}

/** "Name <addr>" with the display name encoded if needed. */
function encodeMailbox(s: string): string {
  const m = s.match(/^\s*"?([^"<]*?)"?\s*<([^>]+)>\s*$/);
  if (!m || !m[1]) return addressOf(s);
  const name = m[1].trim();
  // eslint-disable-next-line no-control-regex
  const shown = /^[\x20-\x7e]*$/.test(name) ? `"${name.replace(/"/g, "")}"` : encodeHeader(name);
  return `${shown} <${m[2].trim()}>`;
}

function base64Lines(s: string): string {
  return (Buffer.from(s, "utf8").toString("base64").match(/.{1,76}/g) ?? []).join("\r\n");
}

/** The full RFC 5322 message: multipart/alternative with a text and an HTML part, CRLF line endings. */
export function buildMimeMessage(m: MimeMessage): string {
  for (const v of [m.from, m.to, m.subject, m.replyTo ?? ""]) {
    if (/[\r\n]/.test(v)) throw new Error("Header values cannot contain line breaks");
  }
  const boundary = m.boundary ?? `fl_${randomBytes(12).toString("hex")}`;
  const domain = m.messageIdDomain ?? (addressOf(m.from).split("@")[1] || "localhost");
  const headers = [
    `From: ${encodeMailbox(m.from)}`,
    `To: ${addressOf(m.to)}`,
    ...(m.replyTo ? [`Reply-To: ${addressOf(m.replyTo)}`] : []),
    `Subject: ${encodeHeader(m.subject)}`,
    `Date: ${(m.date ?? new Date()).toUTCString().replace("GMT", "+0000")}`,
    `Message-ID: <${randomBytes(16).toString("hex")}@${domain}>`,
    "MIME-Version: 1.0",
    `Content-Type: multipart/alternative; boundary="${boundary}"`,
  ];
  return [
    ...headers,
    "",
    `--${boundary}`,
    "Content-Type: text/plain; charset=UTF-8",
    "Content-Transfer-Encoding: base64",
    "",
    base64Lines(m.text),
    `--${boundary}`,
    "Content-Type: text/html; charset=UTF-8",
    "Content-Transfer-Encoding: base64",
    "",
    base64Lines(m.html),
    `--${boundary}--`,
    "",
  ].join("\r\n");
}

/** SMTP transparency: a line starting with "." gets another "." (RFC 5321 4.5.2). */
export function dotStuff(data: string): string {
  return data.replace(/(^|\r\n)\./g, "$1..");
}

/** Reads complete SMTP replies (multi-line "250-..." until "250 ...") from the socket. */
class ReplyReader {
  private buf = "";
  private waiting: ((r: { code: number; text: string } | Error) => void) | null = null;
  private failed: Error | null = null;

  constructor(sock: TLSSocket) {
    sock.setEncoding("utf8");
    sock.on("data", (d: string) => { this.buf += d; this.flush(); });
    const fail = (e: Error) => { this.failed = e; if (this.waiting) { const w = this.waiting; this.waiting = null; w(e); } };
    sock.on("error", fail);
    sock.on("close", () => fail(new Error("Connection closed by the mail server")));
  }

  private take(): { code: number; text: string } | null {
    const lines = this.buf.split("\r\n");
    for (let i = 0; i < lines.length - 1; i++) {
      if (/^\d{3} /.test(lines[i]) || /^\d{3}$/.test(lines[i])) {
        const reply = lines.slice(0, i + 1);
        this.buf = lines.slice(i + 1).join("\r\n");
        return { code: Number(lines[i].slice(0, 3)), text: reply.map((l) => l.slice(4)).join(" ") };
      }
    }
    return null;
  }

  private flush() {
    if (!this.waiting) return;
    const r = this.take();
    if (r) { const w = this.waiting; this.waiting = null; w(r); }
  }

  next(): Promise<{ code: number; text: string }> {
    return new Promise((resolve, reject) => {
      const r = this.take();
      if (r) return resolve(r);
      if (this.failed) return reject(this.failed);
      this.waiting = (x) => (x instanceof Error ? reject(x) : resolve(x));
    });
  }
}

/** Sends one message. Throws with the server's reply on any failure. */
export async function smtpSend(cfg: SmtpConfig, msg: MimeMessage): Promise<void> {
  const data = buildMimeMessage(msg);
  const sock = connect({ host: cfg.host, port: cfg.port, servername: cfg.host, ...(cfg.ca ? { ca: cfg.ca } : {}) });
  sock.setTimeout(cfg.timeoutMs ?? 15_000, () => sock.destroy(new Error("The mail server did not answer in time")));
  const reader = new ReplyReader(sock);
  const expect = async (ok: number[], what: string) => {
    const r = await reader.next();
    if (!ok.includes(r.code)) throw new Error(`${what} refused (${r.code}): ${r.text}`);
    return r;
  };
  const send = (line: string) => sock.write(line + "\r\n");

  try {
    await new Promise<void>((resolve, reject) => { sock.once("secureConnect", resolve); sock.once("error", reject); });
    await expect([220], "Connection");
    send(`EHLO ${addressOf(msg.from).split("@")[1] || "localhost"}`);
    await expect([250], "EHLO");
    send("AUTH LOGIN");
    await expect([334], "Login");
    send(Buffer.from(cfg.user, "utf8").toString("base64"));
    await expect([334], "Login");
    send(Buffer.from(cfg.pass, "utf8").toString("base64"));
    await expect([235], "Login (check the account and its App Password)");
    send(`MAIL FROM:<${addressOf(msg.from)}>`);
    await expect([250], "Sender");
    send(`RCPT TO:<${addressOf(msg.to)}>`);
    await expect([250, 251], "Recipient");
    send("DATA");
    await expect([354], "Message");
    sock.write(dotStuff(data).replace(/\r\n$/, "") + "\r\n.\r\n");
    await expect([250], "Message");
    send("QUIT");
  } finally {
    sock.end();
  }
}
