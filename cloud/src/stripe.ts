// Minimal Stripe REST client: only the calls Hlas Cloud needs.

export interface StripeEnv {
  STRIPE_SECRET_KEY: string;
  STRIPE_API_BASE?: string;
  ENTITLEMENT_KEY: string;
}

export class StripeError extends Error {
  constructor(readonly status: number, message: string) { super(message); }
}

async function call<T>(env: StripeEnv, method: "GET" | "POST", path: string,
                       params: Record<string, string> = {}): Promise<T> {
  const base = env.STRIPE_API_BASE || "https://api.stripe.com";
  const query = new URLSearchParams(params).toString();
  const url = method === "GET" && query ? `${base}${path}?${query}` : `${base}${path}`;
  const res = await fetch(url, {
    method,
    headers: {
      Authorization: `Bearer ${env.STRIPE_SECRET_KEY}`,
      ...(method === "POST" ? { "Content-Type": "application/x-www-form-urlencoded" } : {}),
    },
    body: method === "POST" ? query : undefined,
  });
  const body = await res.json<any>();
  if (!res.ok) throw new StripeError(res.status, body?.error?.message ?? `Stripe ${res.status}`);
  return body as T;
}

export interface CheckoutSession {
  id: string;
  status: string | null;
  mode: string;
  customer: string | null;
  customer_details: { email: string | null } | null;
  metadata: Record<string, string> | null;
}

export function getCheckoutSession(env: StripeEnv, id: string) {
  return call<CheckoutSession>(env, "GET", `/v1/checkout/sessions/${encodeURIComponent(id)}`);
}

/** True when the customer currently holds the Hlas Cloud entitlement. */
export async function isEntitled(env: StripeEnv, customer: string): Promise<boolean> {
  const list = await call<{ data: { lookup_key: string }[] }>(env, "GET", "/v1/entitlements/active_entitlements",
    { customer, limit: "100" });
  return list.data.some((e) => e.lookup_key === env.ENTITLEMENT_KEY);
}

export interface Subscription {
  id: string;
  customer: string;
  status: string;
  metadata?: Record<string, string>;
  current_period_end?: number;
  items?: { data: { current_period_end?: number }[] };
}

/** The customer's Hlas subscriptions. The Stripe account also sells other
 *  products, so subscriptions marked for another app are left out. */
export async function subscriptions(env: StripeEnv, customer: string): Promise<Subscription[]> {
  const subs = await call<{ data: Subscription[] }>(env, "GET", "/v1/subscriptions",
    { customer, status: "all", limit: "100" });
  return subs.data.filter((s) => s.metadata?.app === "hlas");
}

/** Latest period end across subscriptions, if any. */
export function periodEnd(subs: Subscription[]): number | null {
  const ends = subs
    .filter((s) => ["active", "trialing", "past_due"].includes(s.status))
    .map((s) => s.items?.data?.[0]?.current_period_end ?? s.current_period_end ?? 0);
  return ends.length ? Math.max(...ends) : null;
}

export async function customerEmail(env: StripeEnv, customer: string): Promise<string | null> {
  const c = await call<{ email: string | null; deleted?: boolean }>(env, "GET", `/v1/customers/${encodeURIComponent(customer)}`);
  return c.deleted ? null : c.email;
}

/** Two-letter language the customer used at the checkout, for purchases that carry none. */
export async function customerLang(env: StripeEnv, customer: string): Promise<string | undefined> {
  const c = await call<{ preferred_locales?: string[] }>(env, "GET", `/v1/customers/${encodeURIComponent(customer)}`);
  return c.preferred_locales?.[0]?.slice(0, 2).toLowerCase();
}

export async function portalSession(env: StripeEnv, customer: string, returnUrl: string): Promise<string> {
  const s = await call<{ url: string }>(env, "POST", "/v1/billing_portal/sessions",
    { customer, return_url: returnUrl });
  return s.url;
}

// Languages of the hosted checkout page; the rest follow the browser.
const CHECKOUT_LOCALES = new Set(("bg cs da de el en es et fi fr hr hu id it ja ko lt lv ms nb nl pl pt ro ru sk sl sv th tr vi zh").split(" "));

// Languages hlas.dev has besides Czech, which is at the root.
const SITE = new Set([...CHECKOUT_LOCALES, "ar", "bn", "ca", "fa", "he", "hi", "sr", "uk"]);

const CHECKOUT_TEXT: Record<string, { subscription: string; submit: string }> = {
  cs: { subscription: "Hlas Cloud, roční předplatné", submit: "Platíš jednou za celý rok, ne každý měsíc. Licenční klíč uvidíš hned po platbě a pošleme ti ho i e-mailem. Za rok se předplatné obnoví, zrušit ho můžeš kdykoli." },
  sk: { subscription: "Hlas Cloud, ročné predplatné", submit: "Platíš raz za celý rok, nie každý mesiac. Licenčný kľúč uvidíš hneď po platbe a pošleme ti ho aj e-mailom. O rok sa predplatné obnoví, zrušiť ho môžeš kedykoľvek." },
  en: { subscription: "Hlas Cloud, yearly subscription", submit: "You pay once for the whole year, not every month. You see your licence key right after the payment and we e-mail it to you as well. The subscription renews after a year and you can cancel anytime." },
};

/** Checkout page for the yearly subscription. `trial` is the trial customer whose key becomes the paid one,
 *  `customer` someone who subscribed before and keeps their account and key. */
export async function subscribeSession(env: StripeEnv, opts: { price: string; lang: string; trial: string; customer: string; source: string; publicUrl: string }): Promise<string> {
  const text = CHECKOUT_TEXT[opts.lang] ?? CHECKOUT_TEXT.en;
  const own = { app: "hlas", plan: "cloud-yearly", lang: opts.lang, source: opts.source, ...(opts.trial ? { trial: opts.trial } : {}) };
  const s = await call<{ url: string }>(env, "POST", "/v1/checkout/sessions", {
    mode: "subscription",
    ...(opts.customer ? { customer: opts.customer, "customer_update[address]": "auto", "customer_update[name]": "auto" } : {}),
    "line_items[0][price]": opts.price,
    "line_items[0][quantity]": "1",
    locale: CHECKOUT_LOCALES.has(opts.lang) ? opts.lang : "auto",
    success_url: `${opts.publicUrl}/welcome?session_id={CHECKOUT_SESSION_ID}`,
    cancel_url: `https://hlas.dev/${opts.lang === "cs" ? "" : `${SITE.has(opts.lang) ? opts.lang : "en"}/`}#pricing`,
    "automatic_tax[enabled]": "true",
    billing_address_collection: "required",
    "tax_id_collection[enabled]": "true",
    allow_promotion_codes: "true",
    "custom_text[submit][message]": text.submit,
    "subscription_data[description]": text.subscription,
    ...Object.fromEntries(Object.entries(own).flatMap(([k, v]) => [[`metadata[${k}]`, v], [`subscription_data[metadata][${k}]`, v]])),
  });
  return s.url;
}

/** Checkout page for a pack of meeting hours, billed to the same customer with VAT and an invoice. */
export async function packSession(env: StripeEnv, customer: string, opts: { cents: number; hours: number; returnUrl: string }): Promise<string> {
  const s = await call<{ url: string }>(env, "POST", "/v1/checkout/sessions", {
    // Cards and wallets confirm at once. A bank transfer would pay days later.
    "payment_method_types[0]": "card",
    mode: "payment", customer, success_url: opts.returnUrl, cancel_url: opts.returnUrl,
    "line_items[0][quantity]": "1",
    "line_items[0][price_data][currency]": "eur",
    "line_items[0][price_data][unit_amount]": String(opts.cents),
    "line_items[0][price_data][tax_behavior]": "exclusive",
    "line_items[0][price_data][product_data][name]": `Hlas Cloud: ${opts.hours} h schůzek navíc / extra meeting hours`,
    "automatic_tax[enabled]": "true",
    "customer_update[address]": "auto",
    "customer_update[name]": "auto",
    "tax_id_collection[enabled]": "true",
    "invoice_creation[enabled]": "true",
    "metadata[app]": "hlas", "metadata[pack_hours]": String(opts.hours),
  });
  return s.url;
}
