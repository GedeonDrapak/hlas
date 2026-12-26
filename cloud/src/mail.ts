// Sending mail, and the licence e-mail after a purchase.

export interface MailEnv {
  EMAIL?: { send(message: { to: string; from: { email: string; name: string }; subject: string; text: string; html: string }): Promise<unknown> };
  EMAIL_FROM: string;
  RESEND_API_KEY?: string;
  RESEND_API_BASE?: string;
}

export const canMail = (env: MailEnv) => !!env.EMAIL_FROM && !!(env.RESEND_API_KEY || env.EMAIL);

/** Resend when its key is set. The Cloudflare binding reaches customers only on the Workers Paid plan.
 *  `once` names a mail that must not arrive twice when a send is repeated. */
export async function sendMail(env: MailEnv, to: string, mail: { subject: string; text: string; html: string }, once?: string): Promise<void> {
  if (!env.RESEND_API_KEY) {
    if (!env.EMAIL) throw new Error("no mail service");
    await env.EMAIL.send({ to, from: { email: env.EMAIL_FROM, name: "Hlas" }, ...mail });
    return;
  }
  const res = await fetch(`${env.RESEND_API_BASE || "https://api.resend.com"}/emails`, {
    method: "POST",
    headers: { Authorization: `Bearer ${env.RESEND_API_KEY}`, "Content-Type": "application/json", ...(once ? { "Idempotency-Key": once } : {}) },
    body: JSON.stringify({ from: `Hlas <${env.EMAIL_FROM}>`, to: [to], ...mail }),
    signal: AbortSignal.timeout(10_000),
  });
  if (res.ok) return;
  // The reason names the domain or the limit. An address in it stays out of the logs.
  const reason = await res.json<{ message?: string }>().catch(() => ({} as { message?: string }));
  throw new Error(`Resend ${res.status} ${(reason.message ?? "").replace(/\S+@\S+/g, "(address)").slice(0, 160)}`);
}

export type Lang = "cs" | "sk" | "en";
export const mailLang = (l?: string | null): Lang => (l === "cs" || l === "sk" ? l : "en");

const TEXT: Record<Lang, { subject: string; hello: string; key: string; open: string; how: string; lost: string; manage: string }> = {
  cs: {
    subject: "Hlas Cloud: tvůj licenční klíč",
    hello: "Díky za předplatné. Hlas Cloud je aktivní.",
    key: "Tvůj licenční klíč:",
    open: "Otevřít Hlas a aktivovat",
    how: "Nebo v Hlasu otevři Nastavení, vyber Hlas Cloud a vlož klíč. Platí až na pěti počítačích s Macem, Windows i Linuxem. Nikomu ho nedávej.",
    lost: "Ztracený klíč",
    manage: "Faktury a zrušení předplatného",
  },
  sk: {
    subject: "Hlas Cloud: tvoj licenčný kľúč",
    hello: "Ďakujeme za predplatné. Hlas Cloud je aktívny.",
    key: "Tvoj licenčný kľúč:",
    open: "Otvoriť Hlas a aktivovať",
    how: "Alebo v Hlase otvor Nastavenia, vyber Hlas Cloud a vlož kľúč. Platí až na piatich počítačoch s Macom, Windows aj Linuxom. Nikomu ho nedávaj.",
    lost: "Stratený kľúč",
    manage: "Faktúry a zrušenie predplatného",
  },
  en: {
    subject: "Hlas Cloud: your licence key",
    hello: "Thank you for subscribing. Hlas Cloud is active.",
    key: "Your licence key:",
    open: "Open Hlas and activate",
    how: "Or open Settings in Hlas, choose Hlas Cloud and paste the key. It works on up to five computers with Mac, Windows or Linux. Do not share it.",
    lost: "Lost key",
    manage: "Invoices and cancellation",
  },
};

const PORTAL = "https://billing.stripe.com/p/login/5kQ8wIdAe58W1YB1zI3Je00";

export function licenseMail(key: string, lang: Lang, publicUrl: string): { subject: string; text: string; html: string } {
  const t = TEXT[lang];
  // Mail apps drop hlas:// links. /open hands the key over in the browser; behind
  // the # it is never sent to a server.
  const link = `${publicUrl}/open#${key}`;
  const recover = `${publicUrl}/recover`;
  return {
    subject: t.subject,
    text: `${t.hello}\n\n${t.key}\n${key}\n\n${t.how}\n\n${t.lost}: ${recover}\n${t.manage}: ${PORTAL}\n\nhttps://hlas.dev`,
    html: `<div style="font-family:-apple-system,Segoe UI,sans-serif;font-size:16px;line-height:1.5;color:#1d1d1b">`
      + `<p>${t.hello}</p><p style="margin-bottom:4px">${t.key}</p>`
      + `<p style="margin-top:0;font-family:Menlo,Consolas,monospace;font-size:17px;font-weight:600">${key}</p>`
      + `<p><a href="${link}" style="display:inline-block;padding:12px 20px;background:#1d1d1b;color:#f4f3ef;border-radius:999px;text-decoration:none;font-weight:600">${t.open}</a></p>`
      + `<p>${t.how}</p>`
      + `<p style="font-size:14px"><a href="${recover}" style="color:#6b6b66">${t.lost}</a> &middot; <a href="${PORTAL}" style="color:#6b6b66">${t.manage}</a> &middot; <a href="https://hlas.dev" style="color:#6b6b66">hlas.dev</a></p></div>`,
  };
}
