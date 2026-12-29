// Hlas Cloud Worker.
//
// Stripe owns billing; this Worker only answers "may this license key
// dictate right now?" and forwards audio to Groq on our key.
//
//   GET  /buy?l=cs                    checkout page of the yearly subscription
//   POST /v1/buy                      the same for the apps; a trial key becomes the paid key
//   GET  /welcome?session_id=cs_...   post-checkout page with the license key
//   GET  /portal?session_id=cs_...    redirect to the Stripe customer portal
//   GET  /open#<key>                  opens Hlas from the licence e-mail
//   POST /stripe/webhook              keeps `customers.entitled` in sync
//   POST /v1/audio/transcriptions     OpenAI-compatible, Bearer license key
//   POST /v1/chat/completions         OpenAI-compatible (Smart text)
//   POST /v1/meetings                 a whole recording, with speakers
//   POST /v1/meetings/live/token      a short-lived Gemini Live token for a running meeting
//   POST /v1/meetings/live/done       the app closed that session, unused minutes come back
//   POST /v1/meetings/live            one phrase of a running meeting, when Gemini Live is not used
//   POST /v1/meetings/summary         a summary from the customer's own instructions
//   GET  /v1/account                  license status for the app
//   POST /v1/portal                   customer portal URL for the app
//   POST /v1/auth/email/start|verify  e-mail sign-in (needs EMAIL binding)
//   POST /v1/trial                    free trial key for one install, no card
//   POST /v1/event                    anonymous funnel counter (web + apps)
//   POST /v1/send-link                e-mails download links to a phone visitor's own address
//   GET  /recover                     lost-key page (e-mail code, needs EMAIL)
//   cron 00:15 UTC                    daily report and health check
//   cron hourly                       licence e-mails that failed

import { newLicenseKey, normalizeLicenseKey, open, seal, sha256Hex, sixDigitCode, verifyStripeSignature } from "./crypto";
import { MEETING_SUMMARY_PROMPT, SMART_TEXT_PROMPT, TRANSLATION_PROMPT, filterHallucination, isWav, vocabularyFromPrompt } from "./text";
import { GeminiError, geminiLiveToken, geminiTranscribe, geminiWrite, liveSetup } from "./gemini";
import { MAX_MEETING_BYTES, meetingOptions, ScribeError, startScribe } from "./meetings";
import { hoursPage, noticePage, openPage, recoverPage, welcomePage } from "./pages";
import { customerEmail, customerLang, getCheckoutSession, isEntitled, packSession, periodEnd, portalSession, StripeError, subscribeSession, subscriptions } from "./stripe";
import { canMail, licenseMail, mailLang, sendMail } from "./mail";

export interface Env {
  DB: D1Database;
  EMAIL?: { send(message: { to: string; from: { email: string; name: string }; subject: string; text: string; html: string }): Promise<unknown> };
  PUBLIC_URL: string;
  PORTAL_RETURN_URL: string;
  ENTITLEMENT_KEY: string;
  DAILY_AUDIO_SECONDS: string;
  TRANSCRIBE_MODEL: string;
  /** For dictation with Shift held. SMART_TEXT_MODEL is the fallback. */
  TRANSLATION_MODEL?: string;
  SMART_TEXT_MODEL: string;
  EMAIL_FROM: string;
  /** Resend sends the mail when this secret is set. */
  RESEND_API_KEY?: string;
  RESEND_API_BASE?: string;
  TRIAL_DAYS: string;
  TRIAL_DAILY_AUDIO_SECONDS: string;
  TRIAL_HOURLY_LIMIT?: string;
  SMART_DAILY_TOKENS?: string;
  TRIAL_SMART_DAILY_TOKENS?: string;
  // Workers Rate Limiting bindings, keyed per license (wrangler.jsonc "ratelimits").
  TRANSCRIBE_LIMITER?: RateLimit;
  SMART_LIMITER?: RateLimit;
  MEETING_LIMITER?: RateLimit;
  LIVE_LIMITER?: RateLimit;
  /** Live transcript and summaries of meetings, per customer per UTC day. */
  LIVE_DAILY_SECONDS?: string;
  /** Gemini Live: model, and hours included in a paid year and in a trial. */
  LIVE_MODEL?: string;
  LIVE_HOURS?: string;
  TRIAL_LIVE_HOURS?: string;
  TRIAL_LIVE_DAILY_SECONDS?: string;
  SUMMARY_MODEL?: string;
  SUMMARY_DAILY_TOKENS?: string;
  TRIAL_SUMMARY_DAILY_TOKENS?: string;
  BUY_LIMITER?: RateLimit;
  /** Yearly price in Stripe, and a hosted payment link used when Stripe refuses a new checkout. */
  PRICE_ID: string;
  PAYMENT_LINK: string;
  TRIAL_DAILY_LIMIT?: string;
  TRIAL_NETWORK_DAILY_LIMIT?: string;
  MAX_DEVICES: string;
  ALERT_DAILY_AUDIO_SECONDS: string;
  ALERT_WEBHOOK_URL?: string;
  STRIPE_SECRET_KEY: string;
  STRIPE_WEBHOOK_SECRET: string;
  GROQ_API_KEY: string;
  // "gemini" sends audio to Gemini Transcribe 1 and falls back to Groq when it
  // fails; anything else uses Groq only.
  TRANSCRIBE_PROVIDER?: string;
  GEMINI_API_KEY?: string;
  GEMINI_MODEL?: string;
  GEMINI_API_BASE?: string;
  GEMINI_INLINE_MAX?: string;
  LICENSE_ENC_KEY: string;
  // Test overrides only.
  STRIPE_API_BASE?: string;
  GROQ_API_BASE?: string;
  /** Meetings (ElevenLabs Scribe). Without the key the apps use the block path. */
  ELEVENLABS_API_KEY?: string;
  ELEVENLABS_API_BASE?: string;
  MEETING_MODEL?: string;
  /** Hours of meetings and imported files in a paid year, and one paid pack. */
  MEETING_HOURS?: string;
  PACK_HOURS?: string;
  PACK_CENTS?: string;
}

const now = () => Math.floor(Date.now() / 1000);
function platform(device: string): string {
  return /^(mac|win|linux|ios)-/.exec(device)?.[1] ?? "other";
}
const today = () => new Date().toISOString().slice(0, 10);
const isTrial = (customer: string) => customer.startsWith("trial_");

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

/** OpenAI-style error envelope so the apps' existing error mapping applies. */
function apiError(status: number, code: string, message: string): Response {
  return json({ error: { code, message } }, status);
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);
    const route = `${request.method} ${url.pathname}`;
    try {
      if (request.method === "OPTIONS") return cors(new Response(null, { status: 204 }));
      switch (route) {
        case "GET /": return json({ service: "hlas-cloud", ok: true });
        case "GET /hours": return hoursPage(Number(env.PACK_HOURS || 25), Number(env.PACK_CENTS || 1000) / 100);
        case "GET /recover": return recoverPage(canMail(env));
        case "POST /v1/trial": return await trial(request, env);
        case "POST /v1/event": return cors(await event(request, env));
        case "POST /v1/send-link": return cors(await sendLink(request, env));
        case "GET /robots.txt": return new Response("User-agent: *\nDisallow: /\n");
        case "GET /open": return openPage(mailLang(request.headers.get("Accept-Language")?.slice(0, 2).toLowerCase()));
        case "GET /buy": return Response.redirect(await buyUrl(request, env, url.searchParams.get("l")), 303);
        case "POST /v1/buy": return await buyFromApp(request, env);
        case "GET /welcome": return await welcome(request, url, env);
        case "GET /portal": return await portalFromSession(url, env);
        case "GET /account": return noticePage("Hotovo", "Můžeš zavřít tuto stránku a vrátit se do Hlasu.");
        case "POST /stripe/webhook": return await webhook(request, env);
        case "POST /v1/audio/transcriptions": return await transcribe(request, env, ctx);
        case "POST /v1/meetings": return await meeting(request, env, ctx);
        case "POST /v1/meetings/live/token": return await liveToken(request, env, ctx);
        case "POST /v1/meetings/live/done": return await liveDone(request, env, ctx);
        case "POST /v1/meetings/live": return await live(request, env, ctx);
        case "POST /v1/meetings/summary": return await summary(request, env, ctx);
        case "POST /v1/chat/completions": return await chat(request, env, ctx);
        case "GET /v1/account": return await account(request, env);
        case "POST /v1/meetings/pack": return await meetingPack(request, env);
        case "POST /v1/portal": return await portalForLicense(request, env);
        case "POST /v1/auth/email/start": return cors(await emailStart(request, env));
        case "POST /v1/auth/email/verify": return cors(await emailVerify(request, env));
      }
      return apiError(404, "not_found", "Not found");
    } catch (err) {
      console.error(route, err instanceof Error ? err.stack : err);
      if (err instanceof StripeError) return apiError(502, "stripe_error", "Billing service unavailable");
      return apiError(500, "internal_error", "Internal error");
    }
  },

  async scheduled(controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(releaseAbandoned(env));
    ctx.waitUntil(resendLicenses(env));
    if (controller.cron === DAILY) ctx.waitUntil(dailyReport(env));
  },
};

/** The daily cron in wrangler.jsonc. The other one runs every hour. */
const DAILY = "15 0 * * *";

/** The web pages on hlas.dev call /v1/event and /recover's API cross-origin. */
function cors(res: Response): Response {
  const out = new Response(res.body, res);
  out.headers.set("Access-Control-Allow-Origin", "*");
  out.headers.set("Access-Control-Allow-Methods", "POST, OPTIONS");
  out.headers.set("Access-Control-Allow-Headers", "Content-Type");
  return out;
}

// ---------------------------------------------------------------- customers

async function syncCustomer(env: Env, customer: string, email?: string | null): Promise<boolean> {
  const [feature, subs, mail] = await Promise.all([
    isEntitled(env, customer),
    subscriptions(env, customer),
    email === undefined ? customerEmail(env, customer) : Promise.resolve(email),
  ]);
  // The entitlement can follow the payment by a few seconds. A paid
  // subscription counts at once, so the key works on the welcome page.
  const paid = subs.find((s) => s.status === "active" || s.status === "trialing");
  const entitled = feature || !!paid;
  const end = periodEnd(subs);
  if (!entitled && !subs.length) {
    // Someone else's customer in the same Stripe account: keep no record of them.
    const known = await env.DB.prepare("SELECT 1 FROM customers WHERE stripe_customer_id = ?").bind(customer).first();
    if (!known) return false;
  }
  await env.DB.prepare(
    `INSERT INTO customers (stripe_customer_id, email, entitled, period_end, updated_at)
     VALUES (?1, ?2, ?3, ?4, ?5)
     ON CONFLICT(stripe_customer_id) DO UPDATE SET
       email = COALESCE(?2, email), entitled = ?3, period_end = ?4, updated_at = ?5`,
  ).bind(customer, mail?.toLowerCase() ?? null, entitled ? 1 : 0, end, now()).run();
  if (entitled) {
    if (paid?.metadata?.trial) await claimTrial(env, customer, paid.metadata.trial);
    await sendLicense(env, customer, paid?.metadata?.lang);
  }
  return entitled;
}

/** The key the buyer already uses in the app becomes the paid key, so there is nothing to paste. */
async function claimTrial(env: Env, customer: string, trial: string): Promise<void> {
  if (!/^trial_[0-9a-f]{24}$/.test(trial)) return;
  const moved = await env.DB.prepare("UPDATE licenses SET stripe_customer_id = ? WHERE stripe_customer_id = ? AND revoked_at IS NULL")
    .bind(customer, trial).run();
  if (moved.meta.changes) await count(env, "trial-converted");
}

/** The licence key by e-mail, once per customer. The hourly cron tries a failed mail again. */
async function sendLicense(env: Env, customer: string, lang?: string): Promise<void> {
  if (!canMail(env)) return;
  try {
    const row = await env.DB.prepare("SELECT email FROM customers WHERE stripe_customer_id = ?").bind(customer).first<{ email: string | null }>();
    if (!row?.email) return;
    const fresh = await env.DB.prepare("INSERT OR IGNORE INTO mails_sent (customer, kind, sent_at) VALUES (?, 'license', ?)").bind(customer, now()).run();
    if (!fresh.meta.changes) return;
    try {
      await sendMail(env, row.email, licenseMail(await licenseFor(env, customer), mailLang(lang ?? await customerLang(env, customer)), env.PUBLIC_URL), `license-${customer}`);
      await count(env, "license-mail");
    } catch (e) {
      await env.DB.prepare("DELETE FROM mails_sent WHERE customer = ? AND kind = 'license'").bind(customer).run();
      throw e;
    }
  } catch (e) {
    console.error("license mail", e instanceof Error ? e.message : e);
    await alert(env, "license-mail", `a licence e-mail could not be sent, trying again every hour. The buyer has the key on the welcome page. Reason: ${e instanceof Error ? e.message.slice(0, 200) : "unknown"}`);
  }
}

/** Paying customers whose licence e-mail has not gone out yet. */
async function resendLicenses(env: Env): Promise<void> {
  if (!canMail(env)) return;
  const { results } = await env.DB.prepare(`SELECT stripe_customer_id AS id FROM customers c WHERE entitled = 1 AND email IS NOT NULL
    AND stripe_customer_id NOT LIKE 'trial_%' AND NOT EXISTS (SELECT 1 FROM mails_sent WHERE customer = c.stripe_customer_id AND kind = 'license')
    LIMIT 20`).all<{ id: string }>();
  // Reads the subscription again: the language, and whether it still runs.
  for (const { id } of results) await syncCustomer(env, id).catch((e) => console.error("resend license", e instanceof Error ? e.message : e));
}

/** The customer's license key, created on first use. */
async function licenseFor(env: Env, customer: string): Promise<string> {
  const row = await env.DB.prepare(
    "SELECT key_enc FROM licenses WHERE stripe_customer_id = ? AND revoked_at IS NULL ORDER BY created_at LIMIT 1",
  ).bind(customer).first<{ key_enc: string }>();
  if (row) return open(row.key_enc, env.LICENSE_ENC_KEY);
  const key = newLicenseKey();
  await env.DB.prepare(
    "INSERT INTO licenses (key_hash, stripe_customer_id, key_enc, created_at) VALUES (?, ?, ?, ?)",
  ).bind(await sha256Hex(key), customer, await seal(key, env.LICENSE_ENC_KEY), now()).run();
  return key;
}

interface Licensee { stripe_customer_id: string; email: string | null; entitled: number; period_end: number | null; key_hash: string }

async function licensee(request: Request, env: Env): Promise<Licensee | null> {
  const auth = request.headers.get("Authorization") ?? "";
  const key = normalizeLicenseKey(auth.replace(/^Bearer\s+/i, ""));
  if (!key) return null;
  return env.DB.prepare(
    `SELECT c.stripe_customer_id, c.email, c.entitled, c.period_end, l.key_hash
       FROM licenses l JOIN customers c ON c.stripe_customer_id = l.stripe_customer_id
      WHERE l.key_hash = ? AND l.revoked_at IS NULL`,
  ).bind(await sha256Hex(key)).first<Licensee>();
}

/** 401 for an unknown key, 402 for a lapsed subscription (the apps explain both). */
async function requireActive(request: Request, env: Env): Promise<Licensee | Response> {
  const who = await licensee(request, env);
  if (!who) return apiError(401, "invalid_license", "Unknown Hlas Cloud license key");
  if (isTrial(who.stripe_customer_id) && (who.period_end ?? 0) < now()) {
    return apiError(402, "trial_ended", "Hlas Cloud trial has ended");
  }
  if (!who.entitled) return apiError(402, "subscription_inactive", "Hlas Cloud subscription is not active");
  const device = request.headers.get("X-Hlas-Device");
  if (device && !(await deviceAllowed(env, who.key_hash, device))) {
    return apiError(403, "too_many_devices", "This Hlas Cloud license is in use on too many computers");
  }
  return who;
}

/** At most MAX_DEVICES installs per license within 30 days. Old app versions send no header. */
async function deviceAllowed(env: Env, keyHash: string, device: string): Promise<boolean> {
  const deviceHash = await sha256Hex(`device:${device.slice(0, 200)}`);
  const known = await env.DB.prepare("SELECT 1 FROM license_devices WHERE key_hash = ? AND device_hash = ?")
    .bind(keyHash, deviceHash).first();
  if (!known) {
    const active = await env.DB.prepare("SELECT COUNT(*) AS n FROM license_devices WHERE key_hash = ? AND last_seen > ?")
      .bind(keyHash, now() - 30 * 86400).first<{ n: number }>();
    if ((active?.n ?? 0) >= Number(env.MAX_DEVICES || 5)) return false;
  }
  await env.DB.prepare(
    `INSERT INTO license_devices (key_hash, device_hash, last_seen) VALUES (?1, ?2, ?3)
     ON CONFLICT(key_hash, device_hash) DO UPDATE SET last_seen = ?3`,
  ).bind(keyHash, deviceHash, now()).run();
  return true;
}

// ---------------------------------------------------------------- checkout

/** A new checkout page, or the hosted payment link when Stripe or the limit says no: a buyer never meets an error. */
async function buyUrl(request: Request, env: Env, language: string | null | undefined, who?: Licensee | null): Promise<string> {
  const trial = who && isTrial(who.stripe_customer_id) ? who.stripe_customer_id : "";
  const customer = who && !trial ? who.stripe_customer_id : "";
  // The site names the language. Otherwise the browser, or the country for the apps.
  const country = String((request as { cf?: { country?: string } }).cf?.country ?? "");
  const guess = request.headers.get("Accept-Language")?.slice(0, 2).toLowerCase() || { CZ: "cs", SK: "sk" }[country] || "en";
  const lang = [language ?? "", guess].find((l) => /^[a-z]{2}$/.test(l)) ?? "en";
  await count(env, trial ? "buy-trial" : "buy").catch(() => {});
  try {
    const ok = !env.BUY_LIMITER || (await env.BUY_LIMITER.limit({ key: request.headers.get("CF-Connecting-IP") ?? "none" })).success;
    if (ok) return await subscribeSession(env, { price: env.PRICE_ID, lang, trial, customer, source: request.method === "POST" ? "app" : "web", publicUrl: env.PUBLIC_URL });
  } catch (e) {
    console.error("checkout", e instanceof Error ? e.message : e);
    await alert(env, "checkout", "Stripe refused a new checkout page. Buyers get the payment link instead.").catch(() => {});
  }
  return env.PAYMENT_LINK;
}

async function buyFromApp(request: Request, env: Env): Promise<Response> {
  const body = await request.json<{ l?: string }>().catch(() => ({} as { l?: string }));
  const who = await licensee(request, env);
  // Someone who already pays needs the portal, not a second subscription.
  if (who && !isTrial(who.stripe_customer_id) && who.entitled) {
    return json({ url: await portalSession(env, who.stripe_customer_id, env.PORTAL_RETURN_URL) });
  }
  return json({ url: await buyUrl(request, env, body?.l, who) });
}

async function sessionFromQuery(url: URL, env: Env) {
  const id = url.searchParams.get("session_id") ?? "";
  if (!/^cs_(live|test)_[A-Za-z0-9]+$/.test(id)) return null;
  const session = await getCheckoutSession(env, id).catch((e) => {
    if (e instanceof StripeError && e.status === 404) return null;
    throw e;
  });
  if (!session || session.status !== "complete" || !session.customer) return null;
  if (session.metadata?.app !== "hlas") return null;
  return session;
}

async function welcome(request: Request, url: URL, env: Env): Promise<Response> {
  const session = await sessionFromQuery(url, env);
  if (!session) return noticePage("Platbu jsme nenašli / Payment not found", "Odkaz je neplatný nebo platba ještě neproběhla. Zkus stránku za chvíli obnovit. / The link is not valid or the payment is still on its way. Reload the page in a moment.", 404);
  const customer = session.customer!;
  await syncCustomer(env, customer, session.customer_details?.email ?? null);
  const key = await licenseFor(env, customer);
  await count(env, "welcome");
  const lang = mailLang(session.metadata?.lang ?? request.headers.get("Accept-Language")?.slice(0, 2).toLowerCase());
  return welcomePage(key, session.customer_details?.email ?? null, `/portal?session_id=${encodeURIComponent(session.id)}`, lang, !!session.metadata?.trial);
}

async function portalFromSession(url: URL, env: Env): Promise<Response> {
  const session = await sessionFromQuery(url, env);
  if (!session) return noticePage("Odkaz vypršel", "Spravuj předplatné přes aplikaci Hlas nebo přihlášení do zákaznického portálu.", 404);
  return Response.redirect(await portalSession(env, session.customer!, env.PORTAL_RETURN_URL), 303);
}

// ---------------------------------------------------------------- webhook

async function webhook(request: Request, env: Env): Promise<Response> {
  const payload = await request.text();
  if (!(await verifyStripeSignature(payload, request.headers.get("Stripe-Signature"), env.STRIPE_WEBHOOK_SECRET))) {
    return apiError(400, "bad_signature", "Invalid signature");
  }
  const event = JSON.parse(payload) as { id: string; type: string; data: { object: any } };
  const seen = await env.DB.prepare("INSERT OR IGNORE INTO webhook_events (id, received_at) VALUES (?, ?)")
    .bind(event.id, now()).run();
  if (!seen.meta.changes) return json({ received: true, duplicate: true });

  const obj = event.data.object;
  try {
    switch (event.type) {
      case "checkout.session.completed":
        if (obj.metadata?.app === "hlas" && obj.customer && obj.mode === "payment") {
          if (obj.payment_status === "paid") await creditPack(env, obj);
        } else if (obj.metadata?.app === "hlas" && obj.customer) {
          await syncCustomer(env, obj.customer, obj.customer_details?.email ?? null);
          await count(env, "purchase");
          await alert(env, `purchase:${obj.id}`, `new yearly subscription (${obj.metadata.source ?? "web"}${obj.metadata.trial ? ", after a trial" : ""}).`);
        }
        break;
      case "checkout.session.async_payment_succeeded":
        if (obj.metadata?.app === "hlas" && obj.customer && obj.mode === "payment") await creditPack(env, obj);
        break;
      case "customer.subscription.created":
      case "customer.subscription.updated":
      case "customer.subscription.deleted":
      case "customer.subscription.paused":
      case "customer.subscription.resumed":
      case "entitlements.active_entitlement_summary.updated":
        // Always re-read from Stripe: events can arrive out of order.
        if (obj.customer) await syncCustomer(env, obj.customer);
        if (event.type === "customer.subscription.deleted") await count(env, "cancel");
        break;
      case "customer.updated":
        await env.DB.prepare("UPDATE customers SET email = ?, updated_at = ? WHERE stripe_customer_id = ?")
          .bind(obj.email?.toLowerCase() ?? null, now(), obj.id).run();
        break;
    }
  } catch (err) {
    // Let Stripe retry: forget the event id so the retry is processed.
    await env.DB.prepare("DELETE FROM webhook_events WHERE id = ?").bind(event.id).run();
    throw err;
  }
  return json({ received: true });
}

async function creditPack(env: Env, session: { id: string; customer: string; metadata: Record<string, string> }): Promise<void> {
  const seconds = Math.round(Number(session.metadata.pack_hours) * 3600);
  if (!(seconds > 0 && seconds <= 3_600_000)) return;
  // One transaction: the pack row and its credit land together or not at all.
  await env.DB.batch([
    env.DB.prepare(`INSERT INTO meeting_hours(customer,period_end,extra) SELECT ?1,0,?2
      WHERE NOT EXISTS (SELECT 1 FROM meeting_packs WHERE session_id=?3)
      ON CONFLICT(customer) DO UPDATE SET extra=extra+?2`).bind(session.customer, seconds, session.id),
    env.DB.prepare("INSERT OR IGNORE INTO meeting_packs VALUES(?,?,?,?)").bind(session.id, session.customer, seconds, now()),
  ]);
  await count(env, "meeting-pack");
}

// ---------------------------------------------------------------- proxy

/** Audio length from the upload size: Hlas sends 16 kHz mono 16-bit WAV. */
function audioSeconds(file: File): number {
  return Math.max(1, (file.size - 44) / 32_000);
}

/** The apps cap a recording at 10 minutes: 19.2 MB of 16 kHz mono WAV. */
const MAX_UPLOAD_BYTES = 20 * 1024 * 1024;

/** Per-license burst limit; a person dictates a few times a minute at most. */
async function burstLimited(limiter: RateLimit | undefined, who: Licensee): Promise<Response | null> {
  if (!limiter) return null;
  const { success } = await limiter.limit({ key: who.key_hash });
  return success ? null : apiError(429, "rate_limited", "Too many requests, slow down for a moment");
}

function viaGemini(env: Env, ctx: ExecutionContext, file: File, language: string, prompt: string): Promise<string> {
  return file.arrayBuffer().then((audio) => geminiTranscribe({
    apiKey: env.GEMINI_API_KEY!, model: env.GEMINI_MODEL || "gemini-transcribe-1", base: env.GEMINI_API_BASE,
    language: language || undefined, vocabulary: vocabularyFromPrompt(prompt),
    inlineMax: Number(env.GEMINI_INLINE_MAX) || undefined,
    onDeleteFailure: () => alert(env, "gemini-cleanup", "Temporary file deletion failed. Check Gemini Files."),
  }, new Uint8Array(audio), (p) => ctx.waitUntil(p)));
}

/** The answer, or the HTTP status Groq refused with. */
async function viaGroq(env: Env, file: File, language: string, prompt: string): Promise<{ text?: string; duration?: number } | number> {
  const upstream = new FormData();
  upstream.set("file", file, "audio.wav");
  upstream.set("model", env.TRANSCRIBE_MODEL);
  // verbose_json carries the duration Groq bills, which fair use counts.
  upstream.set("response_format", "verbose_json");
  upstream.set("temperature", "0");
  if (language) upstream.set("language", language);
  if (prompt) upstream.set("prompt", prompt);
  const res = await fetch(`${env.GROQ_API_BASE || "https://api.groq.com/openai"}/v1/audio/transcriptions`, {
    method: "POST",
    headers: { Authorization: `Bearer ${env.GROQ_API_KEY}` },
    body: upstream,
  });
  if (res.ok) return res.json<{ text?: string; duration?: number }>();
  console.error("groq transcription", res.status);
  return res.status;
}

const formText = (form: FormData, name: string, max: number) => {
  const value = form.get(name);
  return typeof value === "string" ? value.slice(0, max) : "";
};

async function transcribe(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await requireActive(request, env);
  if (who instanceof Response) return who;

  const burst = await burstLimited(env.TRANSCRIBE_LIMITER, who);
  if (burst) return burst;

  const form = await request.formData();
  const file = form.get("file");
  if (!(file instanceof File)) return apiError(400, "missing_file", "Multipart field 'file' is required");
  if (file.size > MAX_UPLOAD_BYTES) return apiError(413, "too_large", "Recording is longer than 10 minutes");
  // Only WAV, whose size gives the exact length for the fair-use check below.
  // Compressed audio would pass that check far below its real length.
  if (!(await isWav(file))) return apiError(415, "unsupported_audio", "Send 16 kHz mono WAV");

  const estimate = audioSeconds(file);
  const customer = who.stripe_customer_id;
  const trial = isTrial(customer);
  const day = today();
  const cap = Number(trial ? env.TRIAL_DAILY_AUDIO_SECONDS || 1800 : env.DAILY_AUDIO_SECONDS);
  // Reserve atomically before an upstream call, including concurrent requests.
  const daily = await env.DB.prepare(`INSERT INTO usage (stripe_customer_id, day, audio_seconds, requests)
    SELECT ?1,?2,?3,0 WHERE ?3 <= ?4
    ON CONFLICT(stripe_customer_id,day) DO UPDATE SET audio_seconds=audio_seconds+?3
    WHERE audio_seconds+?3 <= ?4`).bind(customer, day, estimate, cap).run();
  if (!daily.meta.changes) return apiError(429, "fair_use_limit", "Daily Hlas Cloud limit reached, resets at midnight UTC");
  let completed = false;
  try {
    const language = formText(form, "language", 16), prompt = formText(form, "prompt", 2000);

    let raw: string | null = null;
    let seconds = estimate;
    let provider = "groq";
    if (env.TRANSCRIBE_PROVIDER === "gemini" && env.GEMINI_API_KEY) {
      try {
        raw = await viaGemini(env, ctx, file, language, prompt);
        provider = "gemini";
      } catch (e) {
        // Dictation must keep working: Groq takes over and the switch is counted.
        console.error("gemini transcription", e instanceof GeminiError ? e.status : "network");
        ctx.waitUntil(count(env, "gemini-fallback"));
      }
    }
    if (raw === null) {
      const res = await viaGroq(env, file, language, prompt);
      if (typeof res === "number") return apiError(res === 429 ? 503 : 502, "upstream_error", "Transcription service unavailable");
      if (Number(res.duration) > 0) seconds = Number(res.duration);
      raw = res.text ?? "";
    }
    const text = filterHallucination(raw.trim());
    // The customer has a transcript now. Bookkeeping must not turn it into an error.
    completed = true;
    ctx.waitUntil(record(env, customer, day, provider, trial, seconds));
    ctx.waitUntil(count(env, `transcribe-${provider}`));
    ctx.waitUntil(count(env, (text ? "result-" : "empty-") + platform(request.headers.get("X-Hlas-Device") ?? "")));
    ctx.waitUntil(usageAlert(env));
    return json({ text });
  } finally {
    if (!completed) {
      await env.DB.prepare("UPDATE usage SET audio_seconds=max(0,audio_seconds-?) WHERE stripe_customer_id=? AND day=?").bind(estimate, customer, day).run();
    }
  }
}

async function record(env: Env, customer: string, day: string, provider: string, trial: boolean, seconds: number): Promise<void> {
  await env.DB.prepare(`INSERT INTO usage (stripe_customer_id, day, audio_seconds, requests) VALUES(?,?,0,1)
    ON CONFLICT(stripe_customer_id,day) DO UPDATE SET requests=requests+1`).bind(customer, day).run()
    .catch((e) => console.error("usage count", e instanceof Error ? e.message : e));
  await recordProvider(env, day, provider, trial, seconds);
}

async function recordProvider(env: Env, day: string, provider: string, trial: boolean, seconds: number): Promise<void> {
  await env.DB.prepare(`INSERT INTO provider_usage VALUES(?,?,?,?,1)
    ON CONFLICT(day,provider,tier) DO UPDATE SET seconds=seconds+excluded.seconds, requests=requests+1`)
    .bind(day, provider, trial ? "trial" : "paid", seconds).run()
    .catch((e) => console.error("provider usage", e instanceof Error ? e.message : e));
}

/**
 * A whole recording in one request. Options are in X-Hlas-Options, the audio
 * file is the raw body. The answer starts once the upload has been passed on
 * and carries spaces until Scribe is done, so no proxy closes a quiet
 * connection. A late failure is therefore an `error` object with status 200.
 */
async function meeting(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await requireActive(request, env);
  if (who instanceof Response) return who;
  if (!env.ELEVENLABS_API_KEY) return apiError(503, "meetings_unavailable", "Meeting transcription is not available");
  const bytes = Number(request.headers.get("Content-Length"));
  if (!request.body || !Number.isSafeInteger(bytes) || bytes < 1000) return apiError(400, "missing_file", "Send the recording as the request body");
  if (bytes > MAX_MEETING_BYTES) return apiError(413, "too_large", "Recording is larger than 95 MB");
  const mime = request.headers.get("Content-Type") ?? "";
  if (!/^(audio|video)\/[a-z0-9.+-]+$/i.test(mime)) return apiError(415, "unsupported_audio", "Send an audio file");

  const burst = await burstLimited(env.MEETING_LIMITER, who);
  if (burst) return burst;
  const options = meetingOptions(request.headers.get("X-Hlas-Options"), bytes, mime);
  const customer = who.stripe_customer_id;
  const trial = isTrial(customer);
  const day = today();
  const job = crypto.randomUUID();

  // A trial spends its daily minutes. A subscription has hours for whole
  // recordings, because hours of meetings a week would cost more than it
  // brings in; its daily dictation allowance stays untouched.
  const refused = await (async () => {
    await releaseAbandoned(env);
    if (trial) {
      const cap = Number(env.TRIAL_DAILY_AUDIO_SECONDS || 1800);
      const daily = await env.DB.prepare(`INSERT INTO usage (stripe_customer_id, day, audio_seconds, requests)
        SELECT ?1,?2,?3,0 WHERE ?3 <= ?4
        ON CONFLICT(stripe_customer_id,day) DO UPDATE SET audio_seconds=audio_seconds+?3
        WHERE audio_seconds+?3 <= ?4`).bind(customer, day, options.seconds, cap).run();
      if (!daily.meta.changes) return apiError(429, "fair_use_limit", "Daily Hlas Cloud limit reached, resets at midnight UTC");
    } else if (!await reserveMeeting(env, customer, who.period_end ?? 0, options.seconds)) {
      return apiError(429, "meeting_limit", "Meeting hours for this year are used up");
    }
    await env.DB.prepare("INSERT INTO meeting_jobs VALUES(?,?,?,?,?)").bind(job, customer, trial ? day : null, options.seconds, now()).run();
    return null;
  })().catch((e) => {
    console.error("meeting hours", e instanceof Error ? e.message : e);
    return apiError(503, "meetings_unavailable", "Meeting transcription is not available");
  });
  if (refused) return refused;
  const settle = (actual: number) => settleMeeting(env, { id: job, customer, day: trial ? day : null, seconds: options.seconds }, actual)
    .catch((e) => console.error("settle meeting", e instanceof Error ? e.message : e));

  const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
  const out = writable.getWriter();
  const enc = new TextEncoder();
  const started = startScribe({
    apiKey: env.ELEVENLABS_API_KEY, base: env.ELEVENLABS_API_BASE, model: env.MEETING_MODEL || "scribe_v3",
    bytes, mime, options,
  }, request.body, (p) => ctx.waitUntil(p));
  // Registered before the upload is awaited: a client that disconnects in the
  // middle still gets its hours back.
  ctx.waitUntil((async () => {
    let answer: unknown;
    let beat: ReturnType<typeof setInterval> | undefined;
    try {
      const { result } = await started;
      beat = setInterval(() => { out.write(enc.encode(" ")).catch(() => {}); }, 5000);
      const m = await result;
      const seconds = m.duration || options.seconds;
      await settle(seconds);
      await record(env, customer, day, "scribe", trial, seconds);
      ctx.waitUntil(count(env, "transcribe-scribe"));
      ctx.waitUntil(usageAlert(env));
      answer = m;
    } catch (e) {
      const status = e instanceof ScribeError ? e.status : 0;
      console.error("scribe meeting", status || "network");
      await settle(0);
      ctx.waitUntil(count(env, "scribe-error"));
      if (status === 401 || status === 402 || status === 429) ctx.waitUntil(alert(env, "scribe", `ElevenLabs answered ${status}. Meetings use the block path.`));
      answer = { error: { code: "upstream_error", message: "Meeting transcription unavailable" } };
    } finally { if (beat !== undefined) clearInterval(beat); }
    await out.write(enc.encode(JSON.stringify(answer))).catch(() => {});
    await out.close().catch(() => {});
  })());
  await started.catch(() => {});
  return new Response(readable, { headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
}

interface MeetingJob { id: string; customer: string; day: string | null; seconds: number }

/** Replaces the reservation with the real length, once: the job row is the receipt. `day` is set for trials. */
async function settleMeeting(env: Env, job: MeetingJob, actual: number): Promise<void> {
  const open = "EXISTS (SELECT 1 FROM meeting_jobs WHERE id=?)";
  const change = actual - job.seconds;
  await env.DB.batch([
    job.day
      ? env.DB.prepare(`UPDATE usage SET audio_seconds=max(0,audio_seconds+?) WHERE stripe_customer_id=? AND day=? AND ${open}`).bind(change, job.customer, job.day, job.id)
      : env.DB.prepare(`UPDATE meeting_hours SET used=max(0,used+?) WHERE customer=? AND ${open}`).bind(change, job.customer, job.id),
    env.DB.prepare("DELETE FROM meeting_jobs WHERE id=?").bind(job.id),
  ]);
}

/**
 * Cloudflare stops a request 30 s after its client disconnects, so a closed
 * laptop can leave a reservation behind. No recording takes an hour.
 */
async function releaseAbandoned(env: Env): Promise<void> {
  const { results } = await env.DB.prepare("SELECT id,customer,day,seconds FROM meeting_jobs WHERE created_at < ? LIMIT 50")
    .bind(now() - 3600).all<MeetingJob>();
  for (const job of results) await settleMeeting(env, job, 0);
}

const meetingSeconds = (env: Env) => Number(env.MEETING_HOURS || 30) * 3600;

/** Atomic, also for two recordings at once. A new billing year starts a new count and keeps unused bought time. */
async function reserveMeeting(env: Env, customer: string, period: number, seconds: number): Promise<boolean> {
  const included = meetingSeconds(env);
  const [, , reserved] = await env.DB.batch([
    env.DB.prepare("INSERT OR IGNORE INTO meeting_hours(customer,period_end) VALUES(?,?)").bind(customer, period),
    env.DB.prepare("UPDATE meeting_hours SET extra=max(0,extra-max(0,used-?1)), used=0, period_end=?2 WHERE customer=?3 AND period_end<?2")
      .bind(included, period, customer),
    env.DB.prepare("UPDATE meeting_hours SET used=used+?1 WHERE customer=?2 AND used+?1 <= ?3+extra").bind(seconds, customer, included),
  ]);
  return !!reserved.meta.changes;
}

async function meetingPack(request: Request, env: Env): Promise<Response> {
  const who = await licensee(request, env);
  if (!who) return apiError(401, "invalid_license", "Unknown Hlas Cloud license key");
  if (isTrial(who.stripe_customer_id) || !who.entitled) return apiError(404, "no_subscription", "Meeting hours need an active subscription");
  if (!env.ELEVENLABS_API_KEY) return apiError(503, "pack_unavailable", "Meeting hours cannot be bought right now");
  try {
    return json({ url: await packSession(env, who.stripe_customer_id, {
      cents: Number(env.PACK_CENTS || 1000), hours: Number(env.PACK_HOURS || 25), returnUrl: env.PORTAL_RETURN_URL }) });
  } catch (e) {
    console.error("meeting pack", e instanceof StripeError ? e.status : "network");
    return apiError(503, "pack_unavailable", "Meeting hours cannot be bought right now");
  }
}

/** The apps cut a running meeting into phrases of at most 25 s. */
const MAX_LIVE_BYTES = 60 * 32_000;
/** Groq bills every request as at least this long. */
const GROQ_MIN_SECONDS = 10;

/** Books an amount for today, or answers false when it would pass the cap. A negative amount gives it back. */
async function bookExtra(env: Env, customer: string, column: "live_seconds" | "summary_tokens", amount: number, cap = Infinity): Promise<boolean> {
  const done = await env.DB.prepare(`INSERT INTO meeting_extras (customer, day, ${column}) SELECT ?1, ?2, max(0, ?3) WHERE ?3 <= ?4
    ON CONFLICT(customer, day) DO UPDATE SET ${column} = max(0, ${column} + ?3) WHERE ${column} + ?3 <= ?4`)
    .bind(customer, today(), amount, Math.min(cap, 1e12)).run();
  return !!done.meta.changes;
}

/** One live session. The app asks for the next token when it ends. */
const LIVE_SESSION_SECONDS = 600;
/** The least one session counts, so opening and closing them is never free. */
const LIVE_MIN_SECONDS = 120;

/**
 * A token for ten minutes of Gemini Live, words while people speak. The app
 * streams to Google with it, the audio does not pass through this Worker.
 * The hours are booked when the token is made, because the Worker does not
 * see how much of it is used; /v1/meetings/live/done gives the rest back.
 * 409 tells the app to use /v1/meetings/live
 * instead: the hours are used up, or Gemini Live is off.
 */
async function liveToken(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await requireActive(request, env);
  if (who instanceof Response) return who;
  if (await burstLimited(env.LIVE_LIMITER, who)) return apiError(503, "rate_limited", "Too many requests, slow down for a moment");
  if (!env.LIVE_MODEL || !env.GEMINI_API_KEY) return apiError(409, "live_unavailable", "Use the phrase route");
  const body = await request.json<{ languages?: unknown; vocabulary?: unknown }>().catch(() => null);
  const strings = (value: unknown, max: number, ok: (s: string) => boolean) =>
    Array.isArray(value) ? value.filter((v): v is string => typeof v === "string" && ok(v)).slice(0, max) : [];
  const languages = strings(body?.languages, 8, (s) => /^[a-z]{2,3}(-[A-Z]{2})?$/.test(s));
  const vocabulary = strings(body?.vocabulary, 200, (s) => s.trim().length > 0 && s.length <= 60);

  const customer = who.stripe_customer_id, trial = isTrial(customer);
  const included = liveIncluded(env, customer);
  if (!await bookLive(env, customer, who.period_end ?? 0, LIVE_SESSION_SECONDS, included)) {
    ctx.waitUntil(count(env, "live-hours-used"));
    return apiError(409, "live_hours_used", "Live transcript hours are used up, use the phrase route");
  }
  const setup = liveSetup(env.LIVE_MODEL, languages, vocabulary);
  try {
    const token = await geminiLiveToken({ apiKey: env.GEMINI_API_KEY, base: env.GEMINI_API_BASE, seconds: LIVE_SESSION_SECONDS + 30, setup });
    ctx.waitUntil(recordProvider(env, today(), "gemini-stream", trial, LIVE_SESSION_SECONDS));
    ctx.waitUntil(count(env, "live-session"));
    const session = crypto.randomUUID();
    await env.DB.prepare("UPDATE live_hours SET open_id=?, open_at=? WHERE customer=?").bind(session, now(), customer).run();
    return json({ token, setup, session, seconds: LIVE_SESSION_SECONDS });
  } catch (e) {
    console.error("gemini live token", e instanceof GeminiError ? e.message : "network");
    await env.DB.prepare("UPDATE live_hours SET used=max(0,used-?) WHERE customer=?").bind(LIVE_SESSION_SECONDS, customer).run();
    ctx.waitUntil(count(env, "live-token-error"));
    return apiError(409, "live_unavailable", "Use the phrase route");
  }
}

/**
 * The app closed its session. What counts is the time since the token was
 * made, by this clock, never a number from the app. Once per session. The
 * token itself lives on, so what comes back in a year is limited to the hours
 * included: closing early and streaming on at most doubles them.
 */
async function liveDone(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await licensee(request, env);
  if (!who) return apiError(401, "invalid_license", "Unknown Hlas Cloud license key");
  const body = await request.json<{ session?: unknown }>().catch(() => null);
  if (typeof body?.session !== "string") return apiError(400, "bad_request", "session is required");
  const customer = who.stripe_customer_id;
  const row = await env.DB.prepare("SELECT open_at, returned FROM live_hours WHERE customer=? AND open_id=?")
    .bind(customer, body.session).first<{ open_at: number; returned: number }>();
  if (row) {
    const unused = Math.max(0, Math.min(LIVE_SESSION_SECONDS - Math.max(LIVE_MIN_SECONDS, now() - row.open_at), liveIncluded(env, customer) - row.returned));
    const done = await env.DB.prepare("UPDATE live_hours SET used=max(0,used-?1), returned=returned+?1, open_id=NULL WHERE customer=?2 AND open_id=?3")
      .bind(unused, customer, body.session).run();
    if (done.meta.changes && unused) {
      ctx.waitUntil(env.DB.prepare("UPDATE provider_usage SET seconds=max(0,seconds-?) WHERE day=? AND provider='gemini-stream' AND tier=?")
        .bind(unused, today(), isTrial(customer) ? "trial" : "paid").run()
        .catch((e) => console.error("provider usage", e instanceof Error ? e.message : e)));
    }
  }
  return json({ ok: true });
}

function liveIncluded(env: Env, customer: string): number {
  return Number(isTrial(customer) ? env.TRIAL_LIVE_HOURS || 2 : env.LIVE_HOURS || 30) * 3600;
}

/** Atomic. A new billing year starts a new count. */
async function bookLive(env: Env, customer: string, period: number, seconds: number, included: number): Promise<boolean> {
  const [, , booked] = await env.DB.batch([
    env.DB.prepare("INSERT OR IGNORE INTO live_hours(customer,period_end) VALUES(?,?)").bind(customer, period),
    env.DB.prepare("UPDATE live_hours SET used=0, returned=0, period_end=?1 WHERE customer=?2 AND period_end<?1").bind(period, customer),
    env.DB.prepare("UPDATE live_hours SET used=used+?1 WHERE customer=?2 AND used+?1 <= ?3").bind(seconds, customer, included),
  ]);
  return !!booked.meta.changes;
}

/**
 * One phrase of a meeting that is still being recorded, for customers past
 * their Gemini Live hours and for connections where it does not work. The text
 * is a preview: after the stop the whole recording goes to /v1/meetings. So
 * this uses the fast, cheap model first and Gemini when it fails, and has its
 * own daily allowance next to dictation and meeting hours.
 */
async function live(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await requireActive(request, env);
  if (who instanceof Response) return who;
  // 503, not 429: the apps end the live transcript for the meeting on a used-up allowance.
  if (await burstLimited(env.LIVE_LIMITER, who)) return apiError(503, "rate_limited", "Too many requests, slow down for a moment");
  const form = await request.formData();
  const file = form.get("file");
  if (!(file instanceof File)) return apiError(400, "missing_file", "Multipart field 'file' is required");
  if (file.size > MAX_LIVE_BYTES) return apiError(413, "too_large", "A live phrase is at most a minute");
  if (!(await isWav(file))) return apiError(415, "unsupported_audio", "Send 16 kHz mono WAV");

  const customer = who.stripe_customer_id, trial = isTrial(customer);
  const seconds = audioSeconds(file);
  const cap = Number(trial ? env.TRIAL_LIVE_DAILY_SECONDS || 3600 : env.LIVE_DAILY_SECONDS || 14_400);
  if (!await bookExtra(env, customer, "live_seconds", seconds, cap)) {
    return apiError(429, "fair_use_limit", "Daily live transcript limit reached, resets at midnight UTC");
  }
  const language = formText(form, "language", 16), prompt = formText(form, "prompt", 2000);
  let provider = "groq-live";
  let raw: string | null = null;
  const groq = await viaGroq(env, file, language, prompt).catch(() => 0);
  if (typeof groq !== "number") raw = groq.text ?? "";
  else if (env.GEMINI_API_KEY) {
    provider = "gemini-live";
    raw = await viaGemini(env, ctx, file, language, prompt).catch((e) => {
      console.error("gemini live", e instanceof GeminiError ? e.status : "network");
      return null;
    });
  }
  if (raw === null) {
    await bookExtra(env, customer, "live_seconds", -seconds);
    ctx.waitUntil(count(env, "live-error"));
    return apiError(503, "upstream_error", "Transcription service unavailable");
  }
  ctx.waitUntil(recordProvider(env, today(), provider, trial, provider === "groq-live" ? Math.max(GROQ_MIN_SECONDS, seconds) : seconds));
  ctx.waitUntil(count(env, provider));
  return json({ text: filterHallucination(raw.trim()) });
}

/** About 100,000 tokens of Czech, as in the apps (MeetingSummaryRules.longest). */
const MAX_SUMMARY_CHARS = 300_000;
const SUMMARY_MAX_TOKENS = 8000;

/**
 * A meeting summary from the customer's own instructions. The fixed frame
 * keeps the model on the transcript, and tokens are capped per day, so the
 * endpoint is of little use as a general model.
 */
async function summary(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await requireActive(request, env);
  if (who instanceof Response) return who;
  const burst = await burstLimited(env.SMART_LIMITER, who);
  if (burst) return burst;
  if (Number(request.headers.get("Content-Length")) > 4 * MAX_SUMMARY_CHARS + 50_000) return apiError(413, "too_large", "Transcript is too long");
  const body = await request.json<{ transcript?: unknown; instructions?: unknown }>().catch(() => null);
  const transcript = body?.transcript, instructions = body?.instructions;
  if (typeof transcript !== "string" || !transcript.trim() || typeof instructions !== "string" || !instructions.trim()) {
    return apiError(400, "bad_request", "A transcript and instructions are required");
  }
  if (transcript.length > MAX_SUMMARY_CHARS) return apiError(413, "too_large", "Transcript is too long");

  const system = `${MEETING_SUMMARY_PROMPT}\n\nInstructions from the user:\n${instructions.trim().slice(0, 4000)}`;
  const customer = who.stripe_customer_id;
  const cap = Number(isTrial(customer) ? env.TRIAL_SUMMARY_DAILY_TOKENS || 120_000 : env.SUMMARY_DAILY_TOKENS || 500_000);
  // Three characters a token is more than Czech needs. Settled below.
  const reserved = Math.ceil((system.length + transcript.length) / 3) + 1000;
  if (!await bookExtra(env, customer, "summary_tokens", reserved, cap)) {
    return apiError(429, "fair_use_limit", "Daily summary limit reached, resets at midnight UTC");
  }
  const answer = await writeSummary(env, system, transcript, reserved);
  if (answer.text === null) {
    // Tokens a provider billed for a lost answer count too, or asking for
    // endless notes would be free.
    await bookExtra(env, customer, "summary_tokens", (answer.tokens || (answer.cut ? reserved : 0)) - reserved);
    ctx.waitUntil(count(env, answer.cut ? "summary-cut" : "summary-error"));
    if (!answer.cut) return apiError(503, "upstream_error", "Summary service unavailable");
    return json({ choices: [{ message: { role: "assistant", content: "" }, finish_reason: "length" }], usage: { total_tokens: answer.tokens } });
  }
  ctx.waitUntil((async () => {
    await bookExtra(env, customer, "summary_tokens", (answer.tokens || reserved) - reserved);
    await env.DB.prepare("UPDATE meeting_extras SET summaries=summaries+1 WHERE customer=? AND day=?").bind(customer, today()).run();
    await count(env, `summary-${answer.provider}`);
  })().catch((e) => console.error("summary usage", e instanceof Error ? e.message : e)));
  return json({ choices: [{ message: { role: "assistant", content: answer.text }, finish_reason: "stop" }], usage: { total_tokens: answer.tokens } });
}

interface SummaryAnswer { text: string | null; tokens: number; provider: string; cut?: boolean }

/** `estimate` is booked for a request that timed out: the provider may still bill it. */
async function writeSummary(env: Env, system: string, text: string, estimate: number): Promise<SummaryAnswer> {
  let spent = 0;
  if (env.GEMINI_API_KEY) {
    try {
      const out = await geminiWrite({ apiKey: env.GEMINI_API_KEY, model: env.SUMMARY_MODEL || "gemini-helium", base: env.GEMINI_API_BASE, system, text, maxTokens: SUMMARY_MAX_TOKENS });
      return { ...out, provider: "gemini" };
    } catch (e) {
      if (e instanceof GeminiError) {
        spent = e.tokens;
        // Longer than the limit there means longer here too.
        if (e.cut) return { text: null, tokens: spent, provider: "gemini", cut: true };
      } else if (e instanceof Error && e.name === "TimeoutError") spent = estimate;
      console.error("gemini summary", e instanceof GeminiError ? `${e.status} ${e.message}` : "network");
    }
  }
  const res = await fetch(`${env.GROQ_API_BASE || "https://api.groq.com/openai"}/v1/chat/completions`, {
    method: "POST", signal: AbortSignal.timeout(40_000),
    headers: { Authorization: `Bearer ${env.GROQ_API_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify({ model: env.SMART_TEXT_MODEL, temperature: 0, reasoning_effort: "low", max_completion_tokens: SUMMARY_MAX_TOKENS,
      messages: [{ role: "system", content: system }, { role: "user", content: text }] }),
  }).catch((e) => {
    if (e instanceof Error && e.name === "TimeoutError") spent += estimate;
    return null;
  });
  if (!res?.ok) { console.error("groq summary", res?.status ?? "network"); return { text: null, tokens: spent, provider: "groq" }; }
  const reply = await res.json<{ choices?: { message?: { content?: string }; finish_reason?: string }[]; usage?: { total_tokens?: number } }>().catch(() => null);
  const choice = reply?.choices?.[0];
  spent += Number(reply?.usage?.total_tokens) || 0;
  if (choice?.finish_reason !== "stop" || !choice.message?.content?.trim()) {
    return { text: null, tokens: spent, provider: "groq", cut: choice?.finish_reason === "length" };
  }
  return { text: choice.message.content.trim(), tokens: spent, provider: "groq" };
}

/** About ten minutes of dictation; Smart text never needs more. */
const MAX_SMART_TEXT_CHARS = 20_000;

/**
 * Smart text only: the server sends its own prompt (the one the apps use,
 * from the shared rules) with the dictated text as the single user message,
 * so the endpoint can't be used as a general model. Requests and tokens are
 * capped per license per UTC day, plus a per-minute burst limit.
 */
async function chat(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const who = await requireActive(request, env);
  if (who instanceof Response) return who;
  const burst = await burstLimited(env.SMART_LIMITER, who);
  if (burst) return burst;
  const body = await request.json<{ messages?: unknown; style?: unknown; translate?: unknown }>().catch(() => null);
  const messages = Array.isArray(body?.messages) ? body!.messages as { role?: unknown; content?: unknown }[] : null;
  const text = messages?.filter((m) => m?.role === "user").at(-1)?.content;
  if (typeof text !== "string" || !text.trim()) return apiError(400, "bad_request", "A user message with the dictated text is required");
  if (text.length > MAX_SMART_TEXT_CHARS) return apiError(413, "too_large", "Text is too long for Smart text");

  const cap = Number(isTrial(who.stripe_customer_id) ? env.TRIAL_SMART_DAILY_TOKENS || 50_000 : env.SMART_DAILY_TOKENS || 400_000);
  const used = await env.DB.prepare("SELECT tokens FROM smart_usage WHERE stripe_customer_id = ? AND day = ?")
    .bind(who.stripe_customer_id, today()).first<{ tokens: number }>();
  if ((used?.tokens ?? 0) >= cap) {
    return apiError(429, "fair_use_limit", "Daily Hlas Cloud fair-use limit reached, resets at midnight UTC");
  }

  // Only accept a closed set of layout hints. Never forward a client prompt.
  const layout = body?.style === "chat" ? "Keep conversational messages compact, without adding formalities."
    : body?.style === "email" ? "Separate the greeting, body and sign-off into paragraphs only when spoken."
    : body?.style === "notes" ? "Use plain Markdown bullets for explicit lists. Keep prose as prose." : "";
  // A language code, never the client's own words, so the prompt stays ours.
  const target = body?.translate === undefined ? null : languageName(body.translate);
  if (target === "") return apiError(400, "bad_request", "translate must be a language code");
  const base = target ? TRANSLATION_PROMPT.replaceAll("{language}", target) : SMART_TEXT_PROMPT;
  const system = layout ? base + "\n" + layout : base;
  // Same bound the apps use: the edit is never much longer than the text.
  const maxTokens = Math.min(16_000, Math.max(1024, new TextEncoder().encode(text).length));
  const book = (tokens: number) => ctx.waitUntil(env.DB.prepare(
    `INSERT INTO smart_usage (stripe_customer_id, day, tokens, requests) VALUES (?1, ?2, ?3, 1)
     ON CONFLICT(stripe_customer_id, day) DO UPDATE SET tokens = tokens + ?3, requests = requests + 1`,
  ).bind(who.stripe_customer_id, today(), tokens).run());
  // Gemini gets idioms right where the faster model does not (compared on
  // Czech in December 2026). It takes a second longer, so Groq steps in soon.
  if (target && env.GEMINI_API_KEY) {
    try {
      const out = await geminiWrite({ apiKey: env.GEMINI_API_KEY, model: env.TRANSLATION_MODEL || "gemini-helium", base: env.GEMINI_API_BASE,
        system, text, maxTokens, thinking: "minimal", timeout: Math.min(14_000, 8000 + 2 * text.length) }); // the app waits 25 s in all
      book(out.tokens);
      return json({ choices: [{ message: { role: "assistant", content: out.text }, finish_reason: "stop" }], usage: { total_tokens: out.tokens } });
    } catch (e) {
      if (e instanceof GeminiError && e.tokens) book(e.tokens);
      console.error("gemini translation", e instanceof GeminiError ? `${e.status} ${e.message}` : "network");
    }
  }
  const upstream = {
    model: env.SMART_TEXT_MODEL,
    messages: [{ role: "system", content: system }, { role: "user", content: text }],
    temperature: 0,
    reasoning_effort: "low",
    max_completion_tokens: maxTokens,
  };
  const res = await fetch(`${env.GROQ_API_BASE || "https://api.groq.com/openai"}/v1/chat/completions`, {
    method: "POST",
    headers: { Authorization: `Bearer ${env.GROQ_API_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify(upstream),
  });
  if (!res.ok) {
    console.error("groq chat", res.status);
    return apiError(res.status === 429 ? 503 : 502, "upstream_error", "Smart text service unavailable");
  }
  const reply = await res.json<{ usage?: { total_tokens?: number } }>();
  // Without usage, count the prompt and the text as tokens (about 3 characters each).
  const tokens = Number(reply.usage?.total_tokens) || Math.ceil((system.length + 2 * text.length) / 3);
  book(tokens);
  return json(reply);
}

/** "cs" to "Czech". Empty when the code is not a known language. */
function languageName(code: unknown): string {
  if (typeof code !== "string" || !/^[a-z]{2,3}$/.test(code)) return "";
  const name = new Intl.DisplayNames(["en"], { type: "language" }).of(code);
  return name && name !== code ? name : "";
}

// ---------------------------------------------------------------- app account

async function account(request: Request, env: Env): Promise<Response> {
  const who = await licensee(request, env);
  if (!who) return apiError(401, "invalid_license", "Unknown Hlas Cloud license key");
  const trial = isTrial(who.stripe_customer_id);
  const active = !!who.entitled && !(trial && (who.period_end ?? 0) < now());
  if (trial) return json({ email: who.email, active, period_end: who.period_end, trial: true });
  const row = await env.DB.prepare("SELECT period_end, used, extra FROM meeting_hours WHERE customer=?")
    .bind(who.stripe_customer_id).first<{ period_end: number; used: number; extra: number }>().catch(() => null);
  const included = meetingSeconds(env);
  const used = row && row.period_end >= (who.period_end ?? 0) ? row.used : 0;
  const extra = row ? (used ? row.extra : Math.max(0, row.extra - Math.max(0, row.used - included))) : 0;
  return json({ email: who.email, active, period_end: who.period_end, meeting_seconds_left: Math.max(0, Math.round(included + extra - used)) });
}

async function portalForLicense(request: Request, env: Env): Promise<Response> {
  const who = await licensee(request, env);
  if (!who) return apiError(401, "invalid_license", "Unknown Hlas Cloud license key");
  if (isTrial(who.stripe_customer_id)) return apiError(404, "no_subscription", "A trial has no subscription to manage");
  return json({ url: await portalSession(env, who.stripe_customer_id, env.PORTAL_RETURN_URL) });
}

// ---------------------------------------------------------------- e-mail sign-in

async function emailStart(request: Request, env: Env): Promise<Response> {
  if (!canMail(env)) return apiError(503, "email_signin_unavailable", "E-mail sign-in is not available yet");
  const { email } = await request.json<{ email?: string }>().catch(() => ({ email: undefined }));
  const address = (email ?? "").trim().toLowerCase();
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(address)) return apiError(400, "bad_email", "Invalid e-mail");

  // Same answer whether or not the address has a subscription.
  const known = await env.DB.prepare(
    "SELECT 1 FROM customers c JOIN licenses l ON l.stripe_customer_id = c.stripe_customer_id WHERE c.email = ? AND l.revoked_at IS NULL LIMIT 1",
  ).bind(address).first();
  const pending = await env.DB.prepare("SELECT expires_at FROM login_codes WHERE email = ?").bind(address).first<{ expires_at: number }>();
  if (known && !(pending && pending.expires_at - now() > 9 * 60)) {
    const code = sixDigitCode();
    await env.DB.prepare(
      `INSERT INTO login_codes (email, code_hash, expires_at, attempts) VALUES (?1, ?2, ?3, 0)
       ON CONFLICT(email) DO UPDATE SET code_hash = ?2, expires_at = ?3, attempts = 0`,
    ).bind(address, await sha256Hex(`${address}:${code}`), now() + 600).run();
    const delivered = await sendMail(env, address, {
      subject: `Kód pro přihlášení do Hlasu: ${code}`,
      text: `Tvůj kód pro přihlášení do Hlas Cloud je ${code}. Platí 10 minut.\n\nYour Hlas Cloud sign-in code is ${code}. It expires in 10 minutes.`,
      html: `<p>Tvůj kód pro přihlášení do Hlas Cloud:</p><p style="font-size:28px;font-weight:700;letter-spacing:4px">${code}</p><p>Platí 10 minut. / Expires in 10 minutes.</p>`,
    }).then(() => true, (e) => { console.error("sign-in mail", e instanceof Error ? e.message : e); return false; });
    if (!delivered) return apiError(503, "email_signin_unavailable", "E-mail sign-in is not available right now");
  }
  return json({ sent: true });
}

async function emailVerify(request: Request, env: Env): Promise<Response> {
  const body = await request.json<{ email?: string; code?: string }>().catch(() => ({} as { email?: string; code?: string }));
  const address = (body.email ?? "").trim().toLowerCase();
  const code = (body.code ?? "").replace(/\D/g, "");
  const row = await env.DB.prepare("SELECT code_hash, expires_at, attempts FROM login_codes WHERE email = ?")
    .bind(address).first<{ code_hash: string; expires_at: number; attempts: number }>();
  if (!row || row.expires_at < now() || row.attempts >= 5) return apiError(400, "code_expired", "Code expired, request a new one");
  if ((await sha256Hex(`${address}:${code}`)) !== row.code_hash) {
    await env.DB.prepare("UPDATE login_codes SET attempts = attempts + 1 WHERE email = ?").bind(address).run();
    return apiError(400, "code_invalid", "Wrong code");
  }
  await env.DB.prepare("DELETE FROM login_codes WHERE email = ?").bind(address).run();
  const customer = await env.DB.prepare("SELECT stripe_customer_id FROM customers WHERE email = ? ORDER BY entitled DESC, updated_at DESC LIMIT 1")
    .bind(address).first<{ stripe_customer_id: string }>();
  if (!customer) return apiError(400, "code_expired", "Code expired, request a new one");
  return json({ key: await licenseFor(env, customer.stripe_customer_id) });
}

// ---------------------------------------------------------------- trial

/**
 * One free trial per install. The app sends a random install id it keeps;
 * asking again from the same install returns the same key (expired or not).
 * New trials are capped per IP, per network (ASN) and globally against
 * scripted farming.
 */
async function trial(request: Request, env: Env): Promise<Response> {
  const body = await request.json<{ device?: string }>().catch(() => ({} as { device?: string }));
  const device = (body.device ?? request.headers.get("X-Hlas-Device") ?? "").trim();
  if (device.length < 16 || device.length > 200) return apiError(400, "bad_device", "Install id required");
  const deviceHash = await sha256Hex(`device:${device}`);

  const existing = await env.DB.prepare("SELECT customer_id FROM trials WHERE device_hash = ?")
    .bind(deviceHash).first<{ customer_id: string }>();
  if (existing) return json(await trialAnswer(env, existing.customer_id));

  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  const ipHash = ip ? await sha256Hex(`ip:${today()}:${ip}:${env.LICENSE_ENC_KEY.slice(0, 8)}`) : null;
  const asn = Number((request as { cf?: { asn?: number } }).cf?.asn) || null;
  const limited = () => apiError(429, "trial_rate_limited", "Too many new trials right now, try again later");
  if (ipHash) {
    const recent = await env.DB.prepare("SELECT COUNT(*) AS n FROM trials WHERE ip_hash = ? AND created_at > ?")
      .bind(ipHash, now() - 86400).first<{ n: number }>();
    if ((recent?.n ?? 0) >= 3) return apiError(429, "trial_rate_limited", "Too many trials from this network today");
  }
  // Rotating IPs get past the per-IP limit (26 Nov 2026: 38 trials from 29 IPs
  // in one hour), so new trials are also capped per network and globally.
  // Real sign-ups are a few a week; hitting a cap sends an alert.
  const caps = await env.DB.prepare(
    `SELECT
       SUM(created_at > ?1) AS hour,
       COUNT(*) AS day,
       SUM(asn IS NOT NULL AND asn = ?2) AS net
     FROM trials WHERE created_at > ?3`,
  ).bind(now() - 3600, asn, now() - 86400).first<{ hour: number | null; day: number; net: number | null }>();
  const over =
    (caps?.hour ?? 0) >= Number(env.TRIAL_HOURLY_LIMIT || 8) ? "hour"
    : (caps?.day ?? 0) >= Number(env.TRIAL_DAILY_LIMIT || 25) ? "day"
    : asn && (caps?.net ?? 0) >= Number(env.TRIAL_NETWORK_DAILY_LIMIT || 4) ? "network"
    : null;
  if (over) {
    await count(env, "trial-blocked");
    await alert(env, "trial-cap", `new trials blocked by the ${over} cap (AS${asn ?? "?"}). Possible scripted sign-ups.`);
    return limited();
  }

  const customer = "trial_" + (await sha256Hex(crypto.randomUUID())).slice(0, 24);
  const end = now() + Number(env.TRIAL_DAYS || 5) * 86400;
  await env.DB.batch([
    env.DB.prepare("INSERT INTO customers (stripe_customer_id, email, entitled, period_end, updated_at) VALUES (?, NULL, 1, ?, ?)")
      .bind(customer, end, now()),
    env.DB.prepare("INSERT INTO trials (device_hash, customer_id, ip_hash, asn, created_at) VALUES (?, ?, ?, ?, ?)")
      .bind(deviceHash, customer, ipHash, asn, now()),
  ]);
  await count(env, "trial");
  await count(env, "trial-" + platform(device));
  return json(await trialAnswer(env, customer));
}

async function trialAnswer(env: Env, customer: string) {
  const row = await env.DB.prepare("SELECT period_end FROM customers WHERE stripe_customer_id = ?")
    .bind(customer).first<{ period_end: number }>();
  const end = row?.period_end ?? 0;
  return { key: await licenseFor(env, customer), trial_end: end, active: end > now() };
}

// ---------------------------------------------------------------- send link

const LINK_MAIL: Record<string, { subject: string; intro: string; mac: string; win: string; outro: string }> = {
  cs: {
    subject: "Hlas: odkaz ke stažení na počítač",
    intro: "Posíláme odkaz na Hlas z hlas.dev. Otevři tento e-mail na počítači a stáhni si ho:",
    mac: "Mac (Apple Silicon, macOS 15+)", win: "Windows 10 a 11 (beta)",
    outro: "Na Macu podrž Fn, na Windows pravý Ctrl. Na Linuxu nastav zkratku pro hlas --toggle. Text přistane tam, kde máš kurzor. Tvoji adresu jsme nikam neuložili.",
  },
  sk: {
    subject: "Hlas: odkaz na stiahnutie do počítača",
    intro: "Posielame odkaz na Hlas z hlas.dev. Otvor tento e-mail v počítači a stiahni si ho:",
    mac: "Mac (Apple Silicon, macOS 15+)", win: "Windows 10 a 11 (beta)",
    outro: "Na Macu podrž Fn, vo Windows pravý Ctrl. Na Linuxe nastav skratku pre hlas --toggle. Text pristane tam, kde máš kurzor. Tvoju adresu sme nikam neuložili.",
  },
  en: {
    subject: "Hlas: download link for your computer",
    intro: "Here is your Hlas download link from hlas.dev. Open this e-mail on your computer to download it:",
    mac: "Mac (Apple Silicon, macOS 15+)", win: "Windows 10 and 11 (beta)",
    outro: "Hold Fn on Mac or Right Ctrl on Windows. Set a shortcut for hlas --toggle on Linux. The text lands where your cursor is. We did not store your address.",
  },
};

/**
 * A phone visitor can't install Hlas, so the site offers to e-mail the links
 * to their own address. The address is used once and never stored; only a
 * salted IP hash is kept to limit sends (3 per IP and 150 in total a day).
 */
async function sendLink(request: Request, env: Env): Promise<Response> {
  if (!canMail(env)) return apiError(503, "email_unavailable", "E-mail is not available");
  const body = await request.json<{ email?: string; l?: string }>().catch(() => ({} as { email?: string; l?: string }));
  const address = (body.email ?? "").trim().toLowerCase();
  if (address.length > 254 || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(address)) return apiError(400, "bad_email", "Invalid e-mail");
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  const ipHash = await sha256Hex(`link:${today()}:${ip}:${env.LICENSE_ENC_KEY.slice(0, 8)}`);
  const sent = await env.DB.prepare(
    "SELECT SUM(ip_hash = ?1) AS mine, COUNT(*) AS total FROM link_sends WHERE created_at > ?2",
  ).bind(ipHash, now() - 86400).first<{ mine: number | null; total: number }>();
  if ((sent?.mine ?? 0) >= 3 || (sent?.total ?? 0) >= 150) return apiError(429, "rate_limited", "Too many e-mails, try again tomorrow");
  const m = LINK_MAIL[body.l ?? ""] ?? LINK_MAIL.en;
  const mac = "https://hlas.dev/download/Hlas-mac-arm64.dmg";
  const win = "https://hlas.dev/download/Hlas-windows-x64-setup.exe";
  const linux = "https://hlas.dev/download/Hlas-linux-x64.deb";
  const delivered = await sendMail(env, address, {
    subject: m.subject,
    text: `${m.intro}\n\n${m.mac}: ${mac}\n${m.win}: ${win}\nLinux (.deb): ${linux}\n\n${m.outro}\n\nhttps://hlas.dev`,
    html: `<div style="font-family:-apple-system,Segoe UI,sans-serif;font-size:16px;line-height:1.5;color:#1d1d1b">`
      + `<p>${m.intro}</p>`
      + `<p><a href="${mac}" style="display:inline-block;padding:12px 20px;background:#1d1d1b;color:#f4f3ef;border-radius:999px;text-decoration:none;font-weight:600">${m.mac}</a></p>`
      + `<p><a href="${win}" style="color:#1d1d1b">${m.win}</a> <a href="${linux}">Linux (.deb)</a></p>`
      + `<p style="color:#6b6b66;font-size:14px">${m.outro}</p><p><a href="https://hlas.dev" style="color:#6b6b66">hlas.dev</a></p></div>`,
  }).then(() => true, (e) => { console.error("send-link mail", e instanceof Error ? e.message : e); return false; });
  if (!delivered) return apiError(503, "email_unavailable", "E-mail is not available right now");
  await env.DB.prepare("INSERT INTO link_sends (ip_hash, created_at) VALUES (?, ?)").bind(ipHash, now()).run();
  await count(env, "send-link-sent");
  return json({ sent: true });
}

// ---------------------------------------------------------------- funnel

const EVENTS = new Set([
  "first-paste-mac", "demo-words", "download-mac", "download-win", "download-linux", "checkout", "trial-click", "manage",
  "app-trial-start", "app-buy-click", "app-activated", "send-link",
]);

async function count(env: Env, name: string): Promise<void> {
  await env.DB.prepare(
    `INSERT INTO events (day, name, count) VALUES (?, ?, 1)
     ON CONFLICT(day, name) DO UPDATE SET count = count + 1`,
  ).bind(today(), name).run();
}

/** Anonymous counter: name and page language only, nothing about the visitor is stored. */
async function event(request: Request, env: Env): Promise<Response> {
  const body = await request.text().then((t) => { try { return JSON.parse(t); } catch { return {}; } }) as { e?: string; l?: string };
  if (!body.e || !EVENTS.has(body.e)) return new Response(null, { status: 204 });
  const lang = /^[a-z]{2}$/.test(body.l ?? "") ? `:${body.l}` : "";
  await count(env, body.e);
  if (lang) await count(env, body.e + lang);
  return new Response(null, { status: 204 });
}

// ---------------------------------------------------------------- monitoring

async function alert(env: Env, kind: string, text: string): Promise<void> {
  const fresh = await env.DB.prepare("INSERT OR IGNORE INTO alerts_sent (day, kind) VALUES (?, ?)").bind(today(), kind).run();
  if (!fresh.meta.changes) return;
  console.warn("alert", kind, text);
  if (env.ALERT_WEBHOOK_URL) {
    await fetch(env.ALERT_WEBHOOK_URL, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ text: `Hlas Cloud: ${text}` }),
    }).catch((e) => console.error("alert webhook", e));
  }
}

// Estimated USD from provider-specific usage, not the configured primary.
async function cost(env: Env, day: string) {
  const row = await env.DB.prepare(`SELECT SUM(seconds * CASE provider WHEN 'gemini' THEN 0.245 WHEN 'gemini-live' THEN 0.245 WHEN 'gemini-stream' THEN 0.49 WHEN 'scribe' THEN 0.25 ELSE 0.04 END)/3600 AS usd
    FROM provider_usage WHERE day=?`).bind(day).first<{ usd:number | null }>().catch(() => null);
  return (row?.usd ?? 0).toFixed(2);
}

async function usageAlert(env: Env): Promise<void> {
  const row = await env.DB.prepare("SELECT SUM(audio_seconds) AS s FROM usage WHERE day = ?").bind(today()).first<{ s: number | null }>();
  const total = row?.s ?? 0;
  if (total > Number(env.ALERT_DAILY_AUDIO_SECONDS || 36000)) {
    await alert(env, "usage", `today ${(total / 3600).toFixed(1)} h of audio, about $${await cost(env, today())} upstream.`);
  }
}

async function dailyReport(env: Env): Promise<void> {
  const day = new Date(Date.now() - 86400_000).toISOString().slice(0, 10);
  const usage = await env.DB.prepare(
    "SELECT COUNT(*) AS users, SUM(audio_seconds) AS s, SUM(requests) AS r FROM usage WHERE day = ? AND requests > 0",
  ).bind(day).first<{ users: number; s: number | null; r: number | null }>();
  const smart = await env.DB.prepare("SELECT SUM(tokens) AS t, SUM(requests) AS r FROM smart_usage WHERE day = ?")
    .bind(day).first<{ t: number | null; r: number | null }>();
  const extras = await env.DB.prepare("SELECT SUM(live_seconds) AS s, SUM(summaries) AS n, SUM(summary_tokens) AS t FROM meeting_extras WHERE day = ?")
    .bind(day).first<{ s: number | null; n: number | null; t: number | null }>().catch(() => null);
  const subs = await env.DB.prepare(
    "SELECT SUM(entitled) AS paid FROM customers WHERE stripe_customer_id NOT LIKE 'trial_%'",
  ).first<{ paid: number | null }>();
  const events = await env.DB.prepare("SELECT name, count FROM events WHERE day = ? AND name NOT LIKE '%:%' ORDER BY name")
    .bind(day).all<{ name: string; count: number }>();
  const funnel = events.results.map((e) => `${e.name} ${e.count}`).join(", ") || "no events";
  const seconds = usage?.s ?? 0;
  const text = `${day}: ${subs?.paid ?? 0} paying, ${usage?.users ?? 0} dictating, ${usage?.r ?? 0} requests, `
    + `${(seconds / 3600).toFixed(1)} h audio (~$${await cost(env, day)}), `
    + `Smart text ${smart?.r ?? 0} requests / ${Math.round((smart?.t ?? 0) / 1000)}k tokens, `
    + `live meetings ${((extras?.s ?? 0) / 3600).toFixed(1)} h, ${extras?.n ?? 0} summaries / ${Math.round((extras?.t ?? 0) / 1000)}k tokens. Funnel: ${funnel}.`;
  console.log("daily report", text);
  if (env.ALERT_WEBHOOK_URL) {
    await fetch(env.ALERT_WEBHOOK_URL, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ text: `Hlas Cloud ${text}` }),
    }).catch((e) => console.error("report webhook", e));
  }
  if (env.TRANSCRIBE_PROVIDER === "gemini") {
    const res = env.GEMINI_API_KEY && await fetch(`${env.GEMINI_API_BASE || "https://generativelanguage.googleapis.com"}/v1beta/models/${env.GEMINI_MODEL || "gemini-transcribe-1"}`, {
      headers: { "x-goog-api-key": env.GEMINI_API_KEY }, signal: AbortSignal.timeout(8000)
    }).catch(() => null);
    if (!res || !res.ok) await alert(env, "gemini", "Gemini model check failed. Verify access and backup traffic.");
  }
  // Health check: Groq must accept our key.
  if (env.GROQ_API_KEY) {
    const res = await fetch(`${env.GROQ_API_BASE || "https://api.groq.com/openai"}/v1/models`, {
      headers: { Authorization: `Bearer ${env.GROQ_API_KEY}` },
    }).catch(() => null);
    if (!res?.ok) await alert(env, "groq", `Groq health check failed (${res?.status ?? "network"}). Check backup transcription and Smart text.`);
  }
}
