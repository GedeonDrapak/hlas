// Static site generator for hlas.dev.
// Renders one native homepage per language from _src/locales/<code>.json,
// plus the Czech and English content pages, sitemap.xml, robots.txt and llms.txt.
// Run: node web/_src/build.mjs   (no dependencies)
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { contentPages } from './pages.mjs';
import { createHash } from 'node:crypto';

const SRC = dirname(fileURLToPath(import.meta.url));
const OUT = join(SRC, '..');
const SITE = 'https://hlas.dev';
const hashOf = (f) => createHash('sha256').update(readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', f))).digest('hex').slice(0, 8);
const CSSV = hashOf('styles.css');
const JSV = hashOf('app.js');
const ORBV = hashOf('orb.js');
const TRV = hashOf('track.js');
const CMPV = hashOf('compare.js');

// Analytics and ad pixels (see track.js). Empty ID = that tag is not loaded.
// Cloudflare Web Analytics is cookieless and runs without a consent banner;
// the others load only after the visitor allows them.
const TRACKING = {
  cf: '586b59f2a7b045148c0891288b0a3b46', // Cloudflare Web Analytics, site hlas.dev
  ga4: 'G-QQKYKWLJBP', // Google Analytics 4 measurement ID, G-XXXXXXXXXX
  gads: '', // Google Ads tag, AW-XXXXXXXXXX
  gadsLabels: {}, // Google Ads conversion labels by data-ev name, e.g. { checkout: 'AbC-123' }
  meta: '886821251143864', // Meta pixel (dataset) ID
};
const CONSENT_TAGS = !!(TRACKING.ga4 || TRACKING.gads || TRACKING.meta);
const CONSENT_TEXT = {
  cs: { msg: 'Abychom věděli, které reklamy fungují, rádi bychom použili Google Analytics a reklamní pixely. Souhlasíš?', yes: 'Povolit', no: 'Odmítnout', more: 'Soukromí' },
  sk: { msg: 'Aby sme vedeli, ktoré reklamy fungujú, radi by sme použili Google Analytics a reklamné pixely. Súhlasíš?', yes: 'Povoliť', no: 'Odmietnuť', more: 'Súkromie' },
  en: { msg: 'To see which ads work, we would like to use Google Analytics and ad pixels. Is that OK?', yes: 'Allow', no: 'Decline', more: 'Privacy' },
};
// Hlas Cloud for meetings in every language, consent banner and send-link form in the 37 that are not here.
const UI = JSON.parse(readFileSync(join(SRC, 'ui-strings.json'), 'utf8'));
for (const [c, u] of Object.entries(UI)) if (u.consent) CONSENT_TEXT[c] = u.consent;
const UPDATED = '2026-12-23';
const VERSION = '0.8.2';
const DMG = 'https://hlas.dev/download/Hlas-mac-arm64.dmg';
const EXE = 'https://hlas.dev/download/Hlas-windows-x64-setup.exe';
// Linux packages (built by CI). tools/site-downloads.sh copies them into
// web/download/ and then runs this build, so a package that is there is served
// by hlas.dev. One that is not (over the static asset limit, not on the release
// yet, or a build without the downloads) links to the latest GitHub release.
const linuxDownload = (file) => existsSync(join(OUT, 'download', file))
  ? `${SITE}/download/${file}`
  : `https://github.com/GedeonDrapak/hlas/releases/latest/download/${file}`;
const DEB = linuxDownload('Hlas-linux-x64.deb');
const APPIMAGE = linuxDownload('Hlas-linux-x64.AppImage');
// Our server opens a Stripe checkout page in the visitor's language (cloud/src/index.ts, buyUrl).
const CHECKOUT = (code) => `https://api.hlas.dev/buy?l=${code}`;
const EVENTS = 'https://api.hlas.dev/v1/event';
const SEND_LINK = 'https://api.hlas.dev/v1/send-link';
// Phone visitors can't install Hlas: offer to e-mail the links to their computer.
// Czech, Slovak and English live here, the other languages in ui-strings.json.
const SENDLINK = {
  cs: { title: 'Jsi na telefonu? Hlas je pro Mac, Windows a Linux.', label: 'Tvůj e-mail', ph: 'jmeno@email.cz', btn: 'Poslat odkaz na počítač', ok: 'Hotovo. Otevři e-mail na počítači.', err: 'Nepovedlo se, zkus to znovu.', note: 'Adresu použijeme jen pro tento jeden e-mail a neukládáme ji.' },
  sk: { title: 'Si na telefóne? Hlas je pre Mac, Windows a Linux.', label: 'Tvoj e-mail', ph: 'meno@email.sk', btn: 'Poslať odkaz do počítača', ok: 'Hotovo. Otvor e-mail v počítači.', err: 'Nepodarilo sa, skús to znova.', note: 'Adresu použijeme len na tento jeden e-mail a neukladáme ju.' },
  en: { title: 'On your phone? Hlas is for Mac, Windows and Linux.', label: 'Your e-mail', ph: 'you@example.com', btn: 'Send the link to my computer', ok: 'Done. Open the e-mail on your computer.', err: 'That did not work, please try again.', note: 'We use your address for this one e-mail only and do not store it.' },
};
for (const [c, u] of Object.entries(UI)) if (u.sendlink) SENDLINK[c] = u.sendlink;
const PORTAL = 'https://billing.stripe.com/p/login/5kQ8wIdAe58W1YB1zI3Je00';
const GITHUB = 'https://github.com/GedeonDrapak/hlas';

// code, hreflang, text direction. Czech lives at the root, every other language in /<code>/.
export const LANGS = [
  ['cs', 'cs', 'ltr'], ['en', 'en', 'ltr'], ['sk', 'sk', 'ltr'], ['pl', 'pl', 'ltr'], ['hu', 'hu', 'ltr'],
  ['de', 'de', 'ltr'], ['fr', 'fr', 'ltr'], ['es', 'es', 'ltr'], ['pt', 'pt', 'ltr'], ['it', 'it', 'ltr'],
  ['nl', 'nl', 'ltr'], ['ro', 'ro', 'ltr'], ['uk', 'uk', 'ltr'], ['ru', 'ru', 'ltr'], ['bg', 'bg', 'ltr'],
  ['sr', 'sr-Latn', 'ltr'], ['hr', 'hr', 'ltr'], ['sl', 'sl', 'ltr'], ['el', 'el', 'ltr'], ['tr', 'tr', 'ltr'],
  ['sv', 'sv', 'ltr'], ['da', 'da', 'ltr'], ['nb', 'nb', 'ltr'], ['fi', 'fi', 'ltr'], ['lt', 'lt', 'ltr'],
  ['lv', 'lv', 'ltr'], ['et', 'et', 'ltr'], ['ca', 'ca', 'ltr'], ['ja', 'ja', 'ltr'], ['ko', 'ko', 'ltr'],
  ['zh', 'zh-Hans', 'ltr'], ['hi', 'hi', 'ltr'], ['bn', 'bn', 'ltr'], ['th', 'th', 'ltr'], ['vi', 'vi', 'ltr'],
  ['id', 'id', 'ltr'], ['ms', 'ms', 'ltr'], ['ar', 'ar', 'rtl'], ['he', 'he', 'rtl'], ['fa', 'fa', 'rtl'],
];
export const homePath = (code) => (code === 'cs' ? '/' : `/${code}/`);
const ogLocale = { cs: 'cs_CZ', en: 'en_US', sk: 'sk_SK', pl: 'pl_PL', hu: 'hu_HU', de: 'de_DE', fr: 'fr_FR', es: 'es_ES', pt: 'pt_BR', it: 'it_IT', nl: 'nl_NL', ro: 'ro_RO', uk: 'uk_UA', ru: 'ru_RU', bg: 'bg_BG', sr: 'sr_RS', hr: 'hr_HR', sl: 'sl_SI', el: 'el_GR', tr: 'tr_TR', sv: 'sv_SE', da: 'da_DK', nb: 'nb_NO', fi: 'fi_FI', lt: 'lt_LT', lv: 'lv_LV', et: 'et_EE', ca: 'ca_ES', ja: 'ja_JP', ko: 'ko_KR', zh: 'zh_CN', hi: 'hi_IN', bn: 'bn_BD', th: 'th_TH', vi: 'vi_VN', id: 'id_ID', ms: 'ms_MY', ar: 'ar_AR', he: 'he_IL', fa: 'fa_IR' };
// Scripts Satoshi does not cover get the system font stack.
const systemFont = new Set(['uk', 'ru', 'bg', 'el', 'ja', 'ko', 'zh', 'hi', 'bn', 'th', 'ar', 'he', 'fa', 'vi']);

// Quotation marks around the spoken symbol. Languages not listed use the English pair.
const QUOTES = Object.fromEntries(Object.entries({
  '\u201e\u201c': 'cs sk de sl bg lt et', '\u201e\u201d': 'pl hu ro hr sr', '\u201d\u201d': 'sv fi',
  '\u00ab\u00bb': 'fr es ca it el uk ru nb fa', '\u300c\u300d': 'ja',
}).flatMap(([q, codes]) => codes.split(' ').map((c) => [c, [...q]])));

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const strip = (s) => String(s).replace(/<[^>]+>/g, '');
const json = (o) => JSON.stringify(o).replace(/</g, '\\u003c');
const sendLinkForm = (code) => {
  const l = SENDLINK[code] || SENDLINK.en;
  return `<form class="sendlink" id="sendlink" hidden novalidate>
      <p class="sendlink-title">${esc(l.title)}</p>
      <div class="sendlink-row"><label class="sr" for="sendlink-email">${esc(l.label)}</label><input id="sendlink-email" type="email" inputmode="email" autocomplete="email" required placeholder="${esc(l.ph)}"><button class="btn btn-brand" type="submit">${esc(l.btn)}</button></div>
      <p class="sendlink-msg" role="status" aria-live="polite"></p>
      <p class="sendlink-note">${esc(l.note)}</p>
    </form>`;
};

export function loadLocales() {
  const out = {};
  for (const [code] of LANGS) {
    const p = join(SRC, 'locales', `${code}.json`);
    if (!existsSync(p)) continue;
    try { out[code] = JSON.parse(readFileSync(p, 'utf8')); } catch (e) { console.warn(`skip ${code}: ${e.message}`); }
  }
  return out;
}

// The Hlas mark: one path, the same geometry as Resources/Brand/hlas-icon.svg and Sources/Hlas/HlasMark.swift.
const MARK_D = 'M478 328C435 328 401 362 401 405V850C401 893 435 927 478 927C521 927 556 893 556 850V711C556 673 580 643 616 643H660C692 643 715 667 715 699V738C715 776 745 806 783 806C821 806 851 776 851 738V523C851 485 821 455 783 455C745 455 715 485 715 523V557C715 588 692 611 661 611H612C580 611 556 586 556 554V405C556 362 521 328 478 328Z';
const logo = (n = 22) => `<svg width="${n}" height="${n}" viewBox="326 328 600 599" aria-hidden="true"><path fill="#00E67A" d="${MARK_D}"/></svg>`;
const apple = `<svg width="17" height="17" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M16.4 12.6c0-2.3 1.9-3.4 2-3.5-1.1-1.6-2.8-1.8-3.4-1.8-1.4-.1-2.8.9-3.5.9s-1.8-.8-3-.8c-1.5 0-3 .9-3.8 2.3-1.6 2.8-.4 7 1.2 9.3.8 1.1 1.7 2.4 2.9 2.3 1.2 0 1.6-.7 3-.7s1.8.7 3 .7 2-1.1 2.8-2.3c.9-1.3 1.2-2.5 1.3-2.6-.1 0-2.5-1-2.5-3.8zM14.1 5.8c.6-.8 1.1-1.9 1-3-1 0-2.1.6-2.8 1.4-.6.7-1.2 1.8-1 2.9 1.1.1 2.2-.5 2.8-1.3z"/></svg>`;
const tux = `<svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 2c-2.2 0-3.7 1.9-3.7 4.6 0 1.2.3 2.2.1 3.1-.4 1.6-2.9 3.9-3.6 6.4-.4 1.4 0 2.4.8 2.8.6.3 1.1.1 1.6.5.7.6.6 1.9 2 2.4 1.1.4 2.1-.3 2.8-.3h.6c.7 0 1.7.7 2.8.3 1.4-.5 1.3-1.8 2-2.4.5-.4 1-.2 1.6-.5.8-.4 1.2-1.4.8-2.8-.7-2.5-3.2-4.8-3.6-6.4-.2-.9.1-1.9.1-3.1C15.7 3.9 14.2 2 12 2zm-1.6 4.1c.5 0 .8.5.8 1.1s-.4 1.1-.8 1.1-.8-.5-.8-1.1.3-1.1.8-1.1zm3.2 0c.5 0 .8.5.8 1.1s-.4 1.1-.8 1.1-.8-.5-.8-1.1.3-1.1.8-1.1zM12 9.2c.9 0 2 .6 2 1.1s-1.1 1.2-2 1.2-2-.7-2-1.2 1.1-1.1 2-1.1z"/></svg>`;
const win = `<svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M3 5.5l7.5-1v7.2H3zM11.5 4.3L21 3v8.7h-9.5zM3 12.7h7.5v7.2L3 18.8zM11.5 12.7H21V21l-9.5-1.3z"/></svg>`;

// Links in the footer and the language menu. Content pages only exist in cs and en.
export function siteLinks(code) {
  const cs = code === 'cs';
  return {
    compare: cs ? '/srovnani/' : '/en/compare/',
    privacy: cs ? '/soukromi/' : '/en/privacy/',
    faq: cs ? '/faq/' : '/en/faq/',
    about: cs ? '/o-nas/' : '/en/about/',
    press: cs ? '/press/' : '/en/press/',
    changelog: '/changelog/',
    languages: '/en/small-languages-dictation/',
  };
}

// Site name "Hlas" above the result in Google comes from this.
// One identity graph across the Eden Makers sites: the org and person ids are
// the same on edenmakers.ai and gedeondrapak.com, so every page carries a
// minimal node for each and the graph resolves on that page alone.
export const APP_ID = 'https://hlas.dev/#app';
const ORG_REF = { '@id': 'https://edenmakers.ai/#organization' };
const PERSON_REF = { '@id': 'https://gedeondrapak.com/#person' };
const ORG_LD = { '@context': 'https://schema.org', '@type': 'Organization', ...ORG_REF, name: 'Eden Makers', legalName: 'Eden makers s.r.o.', url: 'https://edenmakers.ai' };
const PERSON_LD = {
  '@context': 'https://schema.org', '@type': 'Person', ...PERSON_REF, name: 'Gedeon Drapák', url: 'https://gedeondrapak.com',
  sameAs: ['https://www.linkedin.com/in/gedeondrapak/', 'https://www.youtube.com/@gedy-genai', 'https://www.instagram.com/gedeon.drapak/', 'https://x.com/Gedeon_Drapak', 'https://www.imdb.com/name/nm17958734/'],
};
const WEBSITE_LD = { '@context': 'https://schema.org', '@type': 'WebSite', '@id': 'https://hlas.dev/#website', name: 'Hlas', alternateName: 'hlas.dev', url: 'https://hlas.dev/', publisher: ORG_REF };

// Hero headline: "|" starts a new line, words are pre-split for the reveal
// animation, and the last word gets a hand-drawn voice-wave underline.
const SCRIBBLE = (() => {
  const pts = [];
  for (let x = 0; x <= 200; x += 2) {
    const env = Math.pow(Math.sin((Math.PI * x) / 200), 0.6);
    const jitter = 0.65 + 0.35 * Math.sin(x * 0.13) * Math.sin(x * 0.051);
    pts.push(`${x},${(10 + Math.sin(x * 0.42) * 7 * env * jitter).toFixed(2)}`);
  }
  return `<svg class="scribble" viewBox="0 0 200 20" preserveAspectRatio="none" aria-hidden="true"><path d="M${pts.join(' L')}" pathLength="1"/></svg>`;
})();
// "|" starts a new line, *word* (may span spaces, may touch other letters as in
// Thai or Japanese) gets the scribble. Each space-separated token animates in.
// Every line is its own block, so a sentence never spills one word into the next line.
const lines = (h) => (h.includes('<br>') ? h.split('<br>').map((x) => `<span class="ln">${x.trim()}</span>`).join(' ') : h);
function headline(text) {
  let i = 0;
  return text.split('|').map((line) => `<span class="ln">${(line.trim().match(/[^\s*]*\*[^*]+\*\S*|\S+/g) || []).map((tok) => {
    const m = tok.match(/^([^*]*)\*([^*]+)\*(.*)$/);
    const inner = m ? `${esc(m[1])}<span class="mark">${esc(m[2])}${SCRIBBLE}</span>${esc(m[3])}` : esc(tok);
    return `<span class="w" style="--i:${i++}">${inner}</span>`;
  }).join(' ')}</span>`).join(' ');
}

export function head({ code, hreflang, dir, title, description, path, alternates, ogTitle, ogDescription, jsonld = [] }) {
  const alt = (alternates || []).map(([h, p]) => `<link rel="alternate" hreflang="${h}" href="${SITE}${p}">`).join('\n');
  return `<!doctype html>
<html lang="${hreflang}" dir="${dir}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<link rel="canonical" href="${SITE}${path}">
${alt}
<meta property="og:type" content="website">
<meta property="og:site_name" content="Hlas">
<meta property="og:url" content="${SITE}${path}">
<meta property="og:title" content="${esc(ogTitle || title)}">
<meta property="og:description" content="${esc(ogDescription || description)}">
<meta property="og:image" content="${SITE}/assets/${code === 'cs' || code === 'sk' ? 'og-cs.jpg' : 'og.jpg'}">
<meta property="og:image:alt" content="Hlas">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:locale" content="${ogLocale[code] || 'en_US'}">
<meta name="twitter:card" content="summary_large_image">
<meta name="theme-color" content="#121212">
<link rel="icon" href="/favicon.ico" sizes="48x48">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<link rel="preload" as="font" type="font/otf" href="/assets/fonts/Satoshi-Medium.otf" crossorigin>
<link rel="stylesheet" href="/styles.css?v=${CSSV}">
${[WEBSITE_LD, ORG_LD, PERSON_LD, ...jsonld].map((o) => `<script type="application/ld+json">${json(o)}</script>`).join('\n')}
<script>window.HLAS_TRACK=${json({ ...TRACKING, lang: code, privacy: siteLinks(code).privacy, text: CONSENT_TEXT[code] || CONSENT_TEXT.en })}</script>
<script src="/track.js?v=${TRV}" defer></script>
</head>
<body class="${systemFont.has(code) ? 'sysfont' : ''}">`;
}

export function langMenu(code, locales, label) {
  const items = LANGS.filter(([c]) => locales[c]).map(([c, h]) =>
    `<a href="${homePath(c)}" hreflang="${h}" lang="${h}"${c === code ? ' aria-current="page"' : ''}>${esc(locales[c].langName)}</a>`).join('');
  return `<details class="langmenu"><summary aria-label="${esc(label)}">${code.toUpperCase()}</summary><div class="langmenu-list">${items}</div></details>`;
}

export function footer(t, code) {
  const L = siteLinks(code);
  const f = t.footer;
  return `<footer class="wrap footer">
  <span class="brand">${logo(18)}<span>HLAS</span></span>
  <span class="made">${esc(f.made)} <a href="https://gedeondrapak.com">Gedeon Drapák</a> ${esc(f.and)} <a href="https://edenmakers.ai">Edenmakers</a> · <a href="https://edengen.ai">Eden Gen</a> · <a href="https://vsechnoai.cz">Všechno AI</a></span>
  <nav class="foot-links"><a href="${L.compare}">${esc(f.compare)}</a><a href="${L.faq}">${esc(f.faq)}</a><a href="${L.privacy}">${esc(f.privacy)}</a><a href="${L.about}">${esc(f.about)}</a><a href="${L.press}">${esc(f.press)}</a><a href="${L.changelog}">${esc(f.changelog)}</a><a href="${L.languages}">${esc(f.languages)}</a><a href="${GITHUB}">GitHub</a>${CONSENT_TAGS ? '<a href="#" onclick="hlasConsent();return false">Cookies</a>' : ''}</nav>
  <p class="legal">${esc(f.trust.replace(/\d+\.\d+\.\d+/, VERSION))} Eden Makers s.r.o. · IČO 24518344 · DIČ CZ24518344 · Plzeňská 3352/156, 150 00 Praha</p>
</footer>`;
}

function softwareLd(t, code) {
  return {
    '@context': 'https://schema.org',
    '@type': 'SoftwareApplication',
    '@id': APP_ID,
    name: 'Hlas',
    applicationCategory: 'UtilitiesApplication',
    operatingSystem: 'macOS 15 or later (Apple Silicon), Windows 10, Windows 11, Linux',
    softwareVersion: VERSION,
    dateModified: UPDATED,
    description: t.meta.description,
    inLanguage: code,
    url: `${SITE}${homePath(code)}`,
    downloadUrl: DMG,
    fileSize: '20MB',
    offers: [
      { '@type': 'Offer', name: 'Hlas', price: '0', priceCurrency: 'EUR' },
      { '@type': 'Offer', name: 'Hlas Cloud', price: '35', priceCurrency: 'EUR', description: 'Yearly subscription, price without VAT' },
    ],
    publisher: ORG_REF,
    author: PERSON_REF,
  };
}
const faqLd = (items) => ({ '@context': 'https://schema.org', '@type': 'FAQPage', mainEntity: items.map((i) => ({ '@type': 'Question', name: strip(i.q), acceptedAnswer: { '@type': 'Answer', text: strip(i.a) } })) });

/** The same benchmark clip without and with the vocabulary, plus the score of the whole set.
 *  Czech: docs/benchmarks/gemini-cs.md (clip s06). English: gemini-en.md (clip e01). */
const VOCAB_DEMO = {
  cs: {
    eyebrow: 'Vlastní slovník', h2: 'Nauč Hlas svoje názvy.', p: 'Stejná nahrávka, jednou bez slovníku a jednou s ním.',
    say: ['Ten záběr v ', ' vypadá dobře, ale pohyb kamery je moc rychlý.'], bad: 'jídelně', good: 'Seedance',
    toggle: 'Se slovníkem', score: 'názvů a pojmů správně', ms: 534, msLabel: 'medián odezvy',
    note: 'Gemini Transcribe 1, 21 syntetických českých diktátů, 6-16 s. Odezva měřená přímo u Gemini bez slovníku. Rychlost v aplikaci se liší.',
    link: 'Výsledky a metodika', href: `${GITHUB}/blob/master/docs/benchmarks/gemini-cs.md`,
  },
  en: {
    eyebrow: 'Your own vocabulary', h2: 'Teach Hlas your names.', p: 'The same recording, first without your vocabulary, then with it.',
    say: ['The shot from ', ' looks great, but the camera moves too fast.'], bad: 'sea dance', good: 'Seedance',
    toggle: 'With vocabulary', score: 'names and terms correct', ms: 654, msLabel: 'median response',
    note: 'Gemini Transcribe 1, 12 synthetic English dictations, 5-9 s. Response measured directly with Gemini without vocabulary. In-app times vary.',
    link: 'Results and methodology', href: `${GITHUB}/blob/master/docs/benchmarks/gemini-en.md`,
  },
};

/** Static waveform bars. The seed keeps every build identical. */
function waveBars(n, seed) {
  let x = seed;
  const rnd = () => (x = (x * 16807) % 2147483647) / 2147483647;
  return Array.from({ length: n }, (_, i) => {
    const phrase = 0.35 + 0.65 * Math.abs(Math.sin(i * 0.21 + seed) * Math.cos(i * 0.067));
    return `<i style="--h:${Math.round(12 + 88 * phrase * (0.45 + 0.55 * rnd()))}%"></i>`;
  }).join('');
}

function vocabDemo(v) {
  const dots = Array.from({ length: 20 }, (_, i) => `<i style="--i:${i}"${i < 15 ? ' class="hit"' : ''}></i>`).join('');
  return `<section class="sec" id="vocabulary" aria-labelledby="vocab-title">
  <div class="wrap">
    <p class="eyebrow reveal">${esc(v.eyebrow)}</p>
    <h2 class="reveal" id="vocab-title">${esc(v.h2)}</h2>
    <p class="sec-lead reveal">${esc(v.p)}</p>
    <div class="stage stage-vocab reveal" id="vocabStage">
      <div class="vs-wave" aria-hidden="true">${waveBars(56, 11)}</div>
      <p class="vs-say">${esc(v.say[0])}<mark><span class="bad">${esc(v.bad)}</span><span class="good" aria-hidden="true">${esc(v.good)}</span></mark>${esc(v.say[1])}</p>
      <button type="button" class="vs-toggle" aria-pressed="false" id="wordToggle" data-ev="demo-words"><span></span>${esc(v.toggle)}</button>
      <div class="vs-numbers">
        <div><b><span id="score">15</span>/20</b><span>${esc(v.score)}</span><div class="vs-dots" aria-hidden="true">${dots}</div></div>
        <div><b>${v.ms} ms</b><span>${esc(v.msLabel)}</span></div>
      </div>
    </div>
    <p class="stage-note reveal">${esc(v.note)} <a href="${v.href}">${esc(v.link)}</a></p>
  </div>
</section>`;
}

/** Meetings: the scene from the 0.8 promo film as live HTML. A call runs in Meet, Zoom and
 *  Teams, the tiles open into a transcript by speaker, the sentences land in the notes.
 *  app.js (meetScene) drives it; without it the finished note shows. The people are AI generated,
 *  sources in the promo project. Notes are sentences from the transcript, so all share the strings. */
const CALL_APPS = [
  ['Google Meet', 'M5.53 2.13 0 7.75h5.53zm.398 0v5.62h7.608v3.65l5.47-4.45c-.014-1.22.031-2.25-.025-3.46-.148-1.09-1.287-1.47-2.236-1.36zM23.1 4.32c-.802.295-1.358.995-2.047 1.49-2.506 2.05-4.982 4.12-7.468 6.19 3.025 2.59 6.04 5.18 9.065 7.76 1.218.671 1.428-.814 1.328-1.64v-13a.828.828 0 0 0-.877-.825zM.038 8.15v7.7h5.53v-7.7zm13.577 8.1H6.008v5.62c3.864-.006 7.737.011 11.58-.009 1.02-.07 1.618-1.12 1.468-2.07v-2.51l-5.47-4.68v3.65zm-13.577 0c.02 1.44-.041 2.88.033 4.31.162.948 1.158 1.43 2.047 1.31h3.464v-5.62z'],
  ['Zoom', ''], // the Zoom mark is the word itself, so it gets a camera
  ['Microsoft Teams', 'M20.625 8.127q-.55 0-1.025-.205-.475-.205-.832-.563-.358-.357-.563-.832Q18 6.053 18 5.502q0-.54.205-1.02t.563-.837q.357-.358.832-.563.474-.205 1.025-.205.54 0 1.02.205t.837.563q.358.357.563.837.205.48.205 1.02 0 .55-.205 1.025-.205.475-.563.832-.357.358-.837.563-.48.205-1.02.205zm0-3.75q-.469 0-.797.328-.328.328-.328.797 0 .469.328.797.328.328.797.328.469 0 .797-.328.328-.328.328-.797 0-.469-.328-.797-.328-.328-.797-.328zM24 10.002v5.578q0 .774-.293 1.46-.293.685-.803 1.194-.51.51-1.195.803-.686.293-1.459.293-.445 0-.908-.105-.463-.106-.85-.329-.293.95-.855 1.729-.563.78-1.319 1.336-.756.557-1.67.861-.914.305-1.898.305-1.148 0-2.162-.398-1.014-.399-1.805-1.102-.79-.703-1.312-1.664t-.674-2.086h-5.8q-.411 0-.704-.293T0 16.881V6.873q0-.41.293-.703t.703-.293h8.59q-.34-.715-.34-1.5 0-.727.275-1.365.276-.639.75-1.114.475-.474 1.114-.75.638-.275 1.365-.275t1.365.275q.639.276 1.114.75.474.475.75 1.114.275.638.275 1.365t-.275 1.365q-.276.639-.75 1.113-.475.475-1.114.75-.638.276-1.365.276-.188 0-.375-.024-.188-.023-.375-.058v1.078h10.875q.469 0 .797.328.328.328.328.797zM12.75 2.373q-.41 0-.78.158-.368.158-.638.434-.27.275-.428.639-.158.363-.158.773 0 .41.158.78.159.368.428.638.27.27.639.428.369.158.779.158.41 0 .773-.158.364-.159.64-.428.274-.27.433-.639.158-.369.158-.779 0-.41-.158-.773-.159-.364-.434-.64-.275-.275-.639-.433-.363-.158-.773-.158zM6.937 9.814h2.25V7.94H2.814v1.875h2.25v6h1.875zm10.313 7.313v-6.75H12v6.504q0 .41-.293.703t-.703.293H8.309q.152.809.556 1.5.405.691.985 1.19.58.497 1.318.779.738.281 1.582.281.926 0 1.746-.352.82-.351 1.436-.966.615-.616.966-1.43.352-.815.352-1.752zm5.25-1.547v-5.203h-3.75v6.855q.305.305.691.452.387.146.809.146.469 0 .879-.176.41-.175.715-.48.304-.305.48-.715t.176-.879Z'],
];
const CALL_PEOPLE = ['Emma', 'Tom', 'Nina'];
const ICON = {
  mic: '<path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"/><path d="M19 10v2a7 7 0 0 1-14 0v-2M12 19v3"/>',
  video: '<path d="m16 13 5.200 3.500a.5.5 0 0 0 .8-.4V7.900a.5.5 0 0 0-.8-.4L16 10.500"/><rect x="2" y="6" width="14" height="12" rx="2"/>',
  share: '<path d="M13 3H4a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-3M8 21h8M12 17v4M17 8l5-5M17 3h5v5"/>',
  chat: '<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>',
  users: '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.870M16 3.130a4 4 0 0 1 0 7.750"/>',
  phone: '<path d="M22 16.920v3a2 2 0 0 1-2.180 2 19.790 19.790 0 0 1-8.630-3.070 19.500 19.500 0 0 1-6-6A19.790 19.790 0 0 1 2.120 4.180 2 2 0 0 1 4.110 2h3a2 2 0 0 1 2 1.720c.127.960.361 1.903.7 2.810a2 2 0 0 1-.45 2.110L8.090 9.910a16 16 0 0 0 6 6l1.270-1.270a2 2 0 0 1 2.110-.45c.907.339 1.850.573 2.810.7A2 2 0 0 1 22 16.920z"/>',
};
const icon = (n) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${ICON[n]}</svg>`;

function meetings(m, press, cm, trial) {
  const lines = [...m.card.d, ...m.card.t];
  const icons = [
    '<rect x="5" y="11" width="14" height="10" rx="3"/><path d="M8 11V8a4 4 0 018 0v3"/>',
    '<circle cx="12" cy="12" r="9"/><path d="M8.500 12.300l2.400 2.400 4.700-5"/>',
    '<path d="M4 12h2M9 7v10M13 4v16M17 8v8M21 11v2"/>',
  ];
  const tick = '<svg viewBox="0 0 24 24"><circle class="r" cx="12" cy="12" r="9.400"/><circle class="f" cx="12" cy="12" r="10.200"/><path d="M7.600 12.300l3.100 3 5.900-6.300"/></svg>';
  const bar = (n, names, end) => `<div class="mc-bar b${n}">${names.map((x) => `<i>${icon(x)}</i>`).join('')}<i class="end">${icon(end)}</i></div>`;
  return `<section class="sec" id="meetings" aria-labelledby="meet-title">
  <div class="wrap">
    <p class="eyebrow reveal">${esc(m.eyebrow)}</p>
    <h2 class="reveal" id="meet-title">${esc(m.h2)}</h2>
    <p class="sec-lead reveal">${esc(m.p)}</p>
    <div class="stage stage-call reveal" id="meetStage" lang="${esc(m.lang)}" aria-hidden="true" data-phase="7">
      <div class="mc">
        <div class="mc-apps">${CALL_APPS.map(([n, d], i) => `<span class="a${i}">${d ? `<svg viewBox="0 0 24 24" fill="currentColor"><path d="${d}"/></svg>` : icon('video')}${n}</span>`).join('')}</div>
        <div class="mc-win">${bar(0, ['mic', 'video', 'share', 'chat'], 'phone')}${bar(1, ['mic', 'video', 'users', 'chat', 'share'], 'phone')}${bar(2, ['users', 'chat', 'video', 'mic', 'share'], 'phone')}</div>
        <div class="mc-notes">
          <b>${esc(m.card.title)}</b>
          <h3>${esc(m.card.decisions)}</h3><ul>${m.card.d.map((x) => `<li>${esc(x)}</li>`).join('')}</ul>
          <h3>${esc(m.card.tasks)}</h3><ul>${m.card.t.map((x, i) => `<li class="t t${i}">${tick}<span><em>${esc(x)}</em></span></li>`).join('')}</ul>
        </div>
        ${lines.slice(0, 3).map((x, i) => `<div class="mb mb${i}"><div class="mw">${waveBars(34, 5 + i * 3)}</div><div class="mv"><video muted loop playsinline preload="none" poster="/assets/call/${CALL_PEOPLE[i].toLowerCase()}.webp" data-src="/assets/call/${CALL_PEOPLE[i].toLowerCase()}.mp4"></video><span>${CALL_PEOPLE[i]}</span></div><p class="mt"><small>${CALL_PEOPLE[i]}</small>${esc(x)}</p></div>`).join('\n        ')}
        ${lines.slice(0, 3).map((x, i) => `<p class="mc-cap c${i}"><span>${esc(x)}</span></p>`).join('')}
        <div class="mc-rec"><i></i><time>0:01</time><u></u></div>
      </div>
    </div>
    <ul class="stage-points">${m.points.map((x, i) => `<li class="reveal"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${icons[i]}</svg>${esc(x)}</li>`).join('')}</ul>
    <div class="cloud-meet reveal">
      <div><p class="cm-name">${logo(18)}Hlas Cloud</p><h3>${esc(cm.title)}</h3><p>${esc(cm.body)}</p>
        <div class="cm-cta"><a class="btn btn-brand" href="#pricing">${esc(cm.cta)}</a><small>${esc(trial)}</small></div></div>
      <div class="cm-stat"><b dir="ltr">43 min<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.200" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 12h16M14 6l6 6-6 6"/></svg><em>21 s</em></b><span>${esc(cm.stat)}</span></div>
    </div>
    <p class="stage-note reveal">${esc(m.note)} ${press ? `<a href="${press}">${esc(m.more)}</a>` : ''}</p>
  </div>
</section>`;
}

function freeProviders(code) {
  const hints = {
    cs: ['Bez předplatného Hlasu. Poskytovatel může účtovat použití API.', 'V aplikaci vyber Hlas Free, klikni na název služby a vlož její API klíč.', 'jen na Macu'],
    en: ['No Hlas subscription. Your provider may charge for API usage.', 'Choose Hlas Free, select the provider and paste its API key in the app.', 'Mac only'],
    sk: ['Bez predplatného Hlasu. Poskytovateľ môže účtovať použitie API.', 'V aplikácii vyber Hlas Free, klikni na názov služby a vlož jej API kľúč.', 'iba na Macu']
  }[code];
  if (!hints) return ''; // the plan lists the services as text
  const providers = [['Gemini', 'Gemini Transcribe 1'], ['ElevenLabs', 'Scribe v3'], ['Groq', 'Whisper Large v3 Turbo'], ['OpenAI', 'gpt-transcribe'], ['Soniox', 'stt-async-v5'], ['Fish Audio', 'transcribe-1-pro']];
  return `<div class="free-engines">
    <div role="group" aria-label="Hlas Free API">${providers.map(([name,model], i) =>
      `<button type="button" aria-pressed="false" data-provider="${esc(model)}">${esc(name)}${i > 3 ? `<small title="${esc(hints[2])}">Mac</small>` : ''}</button>`).join('')}</div>
    <p aria-live="polite" data-default="${esc(hints[0])}" data-how="${esc(hints[1])}">${esc(hints[0])}</p>
  </div>`;
}

function home(t, code, hreflang, dir, locales) {
  const L = siteLinks(code);
  const alternates = LANGS.filter(([c]) => locales[c]).map(([c, h]) => [h, homePath(c)]).concat([['x-default', '/en/']]);
  const f = t.features, p = t.perf, pr = t.pricing;
  const n = (v) => String(v).replace('.', t.dec);
  const vocabLi = f.vocab.items.map(([w, h]) => `<li><b>${esc(w)}</b><small>${esc(h)}</small></li>`).join('');
  const cloud = [['6%', '8%', '34px', 0, 'Dobrý den'], ['54%', '4%', '22px', 3, 'こんにちは'], ['2%', '36%', '26px', 2, 'привіт'], ['52%', '32%', '30px', 0, 'Ahoj'], ['10%', '62%', '28px', 1, 'Cześć'], ['56%', '62%', '22px', 4, '안녕하세요'], ['4%', '86%', '20px', 4, 'Hola'], ['44%', '86%', '24px', 2, 'Servus']];
  // Put the visitor's own greeting first in the cloud.
  const hello = { pl: 'Cześć', hu: 'Szia', de: 'Hallo', fr: 'Bonjour', es: 'Hola', pt: 'Olá', it: 'Ciao', nl: 'Hallo', ro: 'Salut', uk: 'Привіт', ru: 'Привет', bg: 'Здравей', sr: 'Zdravo', hr: 'Bok', sl: 'Živjo', el: 'Γεια σου', tr: 'Merhaba', sv: 'Hej', da: 'Hej', nb: 'Hei', fi: 'Moi', lt: 'Labas', lv: 'Sveiki', et: 'Tere', ca: 'Hola', ja: 'こんにちは', ko: '안녕하세요', zh: '你好', hi: 'नमस्ते', bn: 'নমস্কার', th: 'สวัสดี', vi: 'Xin chào', id: 'Halo', ms: 'Hai', ar: 'مرحبا', he: 'שלום', fa: 'سلام', sk: 'Ahoj', en: 'Hello', cs: 'Dobrý den' }[code];
  cloud[0][4] = hello;
  if (code !== 'cs') cloud[3][4] = 'Dobrý den';
  const marqA = ['Čeština', 'Slovenčina', 'English', 'Deutsch', 'Polski', 'Українська', 'Français', 'Español', 'Italiano', 'Magyar', 'Nederlands', 'Português'];
  const marqB = ['Svenska', 'Română', 'Hrvatski', 'Slovenščina', 'Български', 'Ελληνικά', 'Türkçe', '日本語', '한국어', 'Tiếng Việt', 'Dansk', 'Suomi'];
  const hi = (arr) => [...arr, ...arr].map((s) => `<span${s === t.langName || s === 'Čeština' ? ' class="hi"' : ''}>${esc(s)}</span>`).join('');
  const checks = (arr) => arr.map((s) => `<li>${esc(s)}</li>`).join('');
  const ld = [softwareLd(t, code), faqLd(t.faq.items)];
  const otherLangs = Object.fromEntries(LANGS.filter(([c]) => locales[c]).map(([c, h]) => [c, { path: homePath(c), name: locales[c].langName, suggest: locales[c].suggest }]));
  const client = { code, dec: t.dec, idle: t.demo.idle, busy: t.demo.busy, scenes: t.demo.scenes, vocab: f.vocab.cycle, morph: p.sym.morph, q: QUOTES[code] || ['\u201c', '\u201d'], checkout: CHECKOUT(code), events: EVENTS, sendLink: SEND_LINK, sl: SENDLINK[code] || SENDLINK.en, langs: otherLangs };

  return `${head({ code, hreflang, dir, title: t.meta.title, description: t.meta.description, path: homePath(code), alternates, ogTitle: t.meta.ogTitle, ogDescription: t.meta.ogDescription, jsonld: ld })}
<link rel="preload" as="image" href="/assets/hero.webp" fetchpriority="high">
<a class="skip" href="#top">Hlas</a>
<header class="nav" id="nav">
  <a class="brand" href="${homePath(code)}" aria-label="Hlas">${logo()}<span>HLAS</span></a>
  <nav class="nav-links">
    <a href="#features">${esc(t.nav.features)}</a>
    <a href="#light">${esc(t.nav.performance)}</a>
    <a href="#languages">${esc(t.nav.languages)}</a>
    <a href="#pricing">${esc(t.nav.pricing)}</a>
  </nav>
  ${langMenu(code, locales, t.nav.language)}
  <a class="btn btn-light btn-sm" href="#download">${esc(t.nav.download)}</a>
</header>
<div class="suggest" id="suggest" hidden></div>

<main id="top">
<section class="hero">
  <div class="hero-bg" id="heroBg"></div>
  <div class="hero-fade"></div>
  <div class="wrap hero-inner">
    <a class="badge reveal" href="#pricing"><span class="badge-dot"></span><span>Hlas Cloud · ${esc(pr.cloud.trial.split(' · ')[0])}</span><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M9 6l6 6-6 6"/></svg></a>
    <h1 class="split">${headline(t.hero.h1)}</h1>
    <p class="hero-sub reveal">${t.hero.sub}</p>
    <div class="cta-row reveal" id="download">
      <a class="btn btn-light" href="${DMG}" data-ev="download-mac">${apple}<span>${esc(t.hero.dlMac)}</span></a>
      <a class="btn btn-glass" href="${EXE}" data-ev="download-win">${win}<span>${esc(t.hero.dlWin)}</span></a>
      <a class="btn btn-glass" href="${DEB}" data-ev="download-linux">${tux}<span>${esc(t.hero.dlLinux)}</span></a>
    </div>
    ${sendLinkForm(code)}
    <div class="hero-modes reveal">
      <a href="#pricing"><b>Hlas Free<em>0 €</em></b><span>${esc(t.hero.privacy)}</span><i><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.200" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="7.500" cy="15.500" r="5"/><path d="M11 12l9.500-9.500M16 7l3.500 3.500"/></svg>${esc(UI[code].ownKey)}</i></a>
      <a class="cloud" href="#pricing"><b>${logo(15)}Hlas Cloud<em>35 € <small>${esc(pr.cloud.per)}</small></em></b><span>${esc(UI[code].cloudHero)}</span><i><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.200" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.500l4.500 4.500L19 7.500"/></svg>${esc(pr.cloud.trial.split(' · ')[0])}</i></a>
    </div>
    <p class="hero-note reveal">${esc(t.hero.note)}</p>

    <div class="demo reveal" id="demo" aria-hidden="true">
      <div class="win">
        <div class="win-bar">
          <span class="tl"></span><span class="tl"></span><span class="tl"></span>
          <div class="tabs" id="tabs"><button class="tab on" data-i="0" tabindex="-1">Slack</button><button class="tab" data-i="1" tabindex="-1">Mail</button><button class="tab" data-i="2" tabindex="-1">${esc(t.demo.tabNotes)}</button></div>
        </div>
        <div class="vglow" id="vglow" aria-hidden="true"><i></i><i></i><i></i></div><div class="win-body"><div class="ctx" id="ctx"></div><div class="composer"><span id="typed"></span><span class="caret"></span></div></div>
      </div>
      <div class="dock">
        <button class="key" id="fnKey" type="button" tabindex="-1"><span>fn</span><svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c3 3.5 3 14.5 0 18M12 3c-3 3.5-3 14.5 0 18"/></svg></button>
        <div class="pill" id="pill"><span class="rec"></span><canvas class="orb" id="orb" aria-hidden="true"></canvas><canvas id="wave" width="360" height="68"></canvas><span class="pill-label" id="pillLabel">${esc(t.demo.idle)}</span></div>
      </div>
    </div>
  </div>
</section>

<section class="stats wrap">
  <div class="stat reveal"><b><span class="count" data-to="20">20</span> MB</b><span>${esc(t.stats.app)}</span></div>
  <div class="stat reveal"><b><span class="count" data-to="80">80</span> MB</b><span>${esc(t.stats.ram)}</span></div>
  <div class="stat reveal"><b><span class="count" data-to="1.7" data-dec="1">${n('1.7')}</span> s</b><span>${esc(t.stats.speed)}</span></div>
  <div class="stat reveal"><b><span class="count" data-to="60">60</span>+</b><span>${esc(t.stats.langs)}</span></div>
</section>

<section class="sec" id="features">
  <div class="wrap">
    <p class="eyebrow reveal">${esc(f.eyebrow)}</p>
    <h2 class="reveal">${lines(f.h2)}</h2>
    <div class="tall-grid">
      <article class="tall reveal" style="--img:url(/assets/card-mountain.webp);--tint:#8fe3ff">
        <div class="tall-art"><div class="toggle-card" id="wifi"><span>Wi-Fi</span><i class="sw"><i></i></i></div><div class="local-chip"><span class="badge-dot"></span><span>${esc(f.offline.chip)}</span></div></div>
        <h3>${esc(f.offline.h3)}</h3><p>${esc(f.offline.p)}</p><p class="strong">${esc(f.offline.strong)}</p>
      </article>
      <article class="tall reveal" style="--img:url(/assets/card-forest.webp);--tint:#4dffb0">
        <div class="tall-art"><div class="vocab"><div class="vocab-in"><span id="vocabTyped"></span><span class="caret"></span><em>${esc(f.vocab.add)}</em></div><ul id="vocabList">${vocabLi}</ul></div></div>
        <h3>${esc(f.vocab.h3)}</h3><p>${esc(f.vocab.p)}</p><p class="strong">${esc(f.vocab.strong)}</p>
      </article>
      <article class="tall reveal" style="--img:url(/assets/card-dunes.webp);--tint:#ffb86b">
        <div class="tall-art"><div class="smart" id="smart"><div class="smart-raw">${esc(f.smart.raw)}</div><div class="smart-out"><b>${esc(f.smart.title)}</b>${f.smart.out.map((s) => `<span>${esc(s)}</span>`).join('')}</div></div></div>
        <h3>${esc(f.smart.h3)}</h3><p>${esc(f.smart.p)}</p><p class="strong">${esc(f.smart.strong)}</p>
      </article>
      <article class="tall reveal" style="--img:url(/assets/card-sea.webp);--tint:#7ab8ff">
        <div class="tall-art"><div class="langcloud" id="langcloud">${cloud.map(([x, y, s, b, w]) => `<span style="--x:${x};--y:${y};--s:${s};--b:${b}px">${esc(w)}</span>`).join('')}</div></div>
        <h3>${esc(f.langs.h3)}</h3><p>${esc(f.langs.p)}</p><p class="strong">${esc(f.langs.strong)}</p>
      </article>
    </div>
    <div class="mini-grid">
      ${t.mini.map((m, i) => `<div class="mini reveal">${['<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="5" y="3" width="14" height="18" rx="3"/><path d="M9 8h6M9 12h6M9 16h3"/></svg>', '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M9 11V5.5a1.5 1.5 0 013 0V11m0-1.5a1.5 1.5 0 013 0V11m0-.5a1.5 1.5 0 013 0V15a6 6 0 01-6 6h-1a6 6 0 01-5-2.7L3.5 14a1.5 1.5 0 012.5-1.6L9 15"/></svg>', '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="6" width="18" height="12" rx="3"/><path d="M7 10h1M11 10h1M15 10h2M8 14h8"/></svg>', '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>'][i]}<h4>${esc(m.h4)}</h4><p>${esc(m.p)}</p></div>`).join('\n      ')}
    </div>
  </div>
</section>

<section class="sec" id="light">
  <div class="wrap">
    <p class="eyebrow reveal">${esc(p.eyebrow)}</p>
    <h2 class="reveal">${lines(p.h2)}</h2>
    <div class="bento">
      <div class="cell c-ram spot reveal" id="ram">
        <div class="cell-head"><h3>${esc(p.ram.h3)}</h3><p>${esc(p.ram.p)}</p></div>
        <div class="bars">
          <div class="bar-row"><span class="bar-name">Hlas</span><div class="bar"><i class="me" style="--w:8%"></i></div><b>~80 MB</b></div>
          <div class="bar-row"><span class="bar-name">Hlas + Cloud</span><div class="bar"><i class="me" style="--w:8%"></i></div><b>~80 MB</b></div>
          <div class="bar-row"><span class="bar-name">Hlas + Whisper</span><div class="bar"><i style="--w:100%"></i></div><b>~1 GB</b></div>
        </div>
        <p class="foot">${esc(p.ram.foot)}</p>
      </div>
      <div class="cell c-size spot reveal"><h3>${esc(p.size.h3)}</h3><div class="size-viz"><div class="size-big"><i></i><span>574 MB</span></div><div class="size-me"><i></i><span>20 MB</span></div></div><p>${esc(p.size.p)}</p></div>
      <div class="cell c-speed spot reveal" id="speed"><h3>${esc(p.speed.h3)}</h3><div class="race"><div class="race-row"><span>${esc(p.speed.speak)}</span><div class="track"><i class="t-speak"></i></div><b>11 s</b></div><div class="race-row"><span>${esc(p.speed.writes)}</span><div class="track"><i class="t-hlas"></i></div><b>${n('1.7')} s</b></div></div><p>${esc(p.speed.p)}</p></div>
      <div class="cell c-fill spot reveal"><h3>${esc(p.fill.h3)}</h3><p class="filler" id="filler">${p.fill.html}</p><p>${esc(p.fill.p)}</p></div>
      <div class="cell c-sym spot reveal"><h3>${esc(p.sym.h3)}</h3><div class="morph" id="morph"><span class="m-say"></span><svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M5 12h14M13 6l6 6-6 6"/></svg><span class="m-get"></span></div><p>${esc(p.sym.p)}</p></div>
      <div class="cell c-priv spot reveal"><h3>${esc(p.priv.h3)}</h3><ul class="checks">${checks(p.priv.items)}</ul></div>
      <div class="cell c-apps spot reveal"><h3>${esc(p.apps.h3)}</h3><div class="marq"><div class="marq-in">${['Slack', 'Gmail', 'Notion', 'Cursor', 'WhatsApp', 'Figma', 'Word', 'ChatGPT', 'Claude', 'Obsidian', 'Linear', 'Messenger'].concat(['Slack', 'Gmail', 'Notion', 'Cursor', 'WhatsApp', 'Figma', 'Word', 'ChatGPT', 'Claude', 'Obsidian', 'Linear', 'Messenger']).map((a) => `<span>${a}</span>`).join('')}</div></div><p>${esc(p.apps.p)}</p></div>
    </div>
  </div>
</section>

<section class="sec" id="price-compare">
  <div class="wrap">
    <p class="eyebrow reveal">${esc(pr.yearly.title)}</p>
    <h2 class="reveal">${esc(pr.yearly.big)}</h2>
    <div class="yearly reveal" id="yearly">
      <div class="bar-row"><span class="bar-name">Hlas Free</span><div class="bar"><i class="me" style="--w:1.2%"></i></div><b>0 €</b><em></em></div>
      <div class="bar-row"><span class="bar-name">Hlas Cloud</span><div class="bar"><i class="me" style="--w:26.9%"></i></div><b>35 €</b><em></em></div>
      <div class="bar-row"><span class="bar-name">Superwhisper</span><div class="bar"><i style="--w:59%"></i></div><b>${n('76.90')} €</b><em>-54 %</em></div>
      <div class="bar-row"><span class="bar-name">Wispr Flow</span><div class="bar"><i style="--w:100%"></i></div><b>${n('130.29')} €</b><em>-73 %</em></div>
      <div class="bar-row"><span class="bar-name">Willow</span><div class="bar"><i style="--w:100%"></i></div><b>${n('130.29')} €</b><em>-73 %</em></div>
      <p class="foot">${esc(pr.yearly.foot)} <a href="${L.compare}">${esc(pr.compareLink)}</a></p>
    </div>
  </div>
</section>

<section class="sec langs" id="languages">
  <div class="wrap"><p class="eyebrow reveal">${esc(t.langs.eyebrow)}</p><h2 class="reveal">${lines(t.langs.h2)}</h2></div>
  <div class="lang-marq" aria-hidden="true"><div class="lm lm-a">${hi(marqA)}</div><div class="lm lm-b">${hi(marqB)}</div></div>
  <div class="wrap lang-points">${t.langs.points.map((x) => `<div class="lp reveal"><b>${esc(x.b)}</b><h4>${esc(x.h4)}</h4><p>${esc(x.p)}</p></div>`).join('')}</div>
  ${t.langs.note ? `<p class="wrap lang-note reveal">${esc(t.langs.note)} <a href="${GITHUB}/issues">GitHub</a></p>` : ''}
</section>

${meetings(t.meet, code === 'cs' ? '/press/hlas-0-8/' : '/en/press/hlas-0-8/', UI[code].cloudMeet, pr.cloud.trial)}

${VOCAB_DEMO[code] ? vocabDemo(VOCAB_DEMO[code]) : ''}

<section class="sec" id="pricing">
  <div class="wrap">
    <p class="eyebrow reveal">${esc(pr.eyebrow)}</p>
    <h2 class="reveal">${lines(pr.h2)}</h2>
    <div class="plans">
      <div class="plan spot reveal">
        <p class="plan-name">${esc(pr.free.name)}</p>
        <p class="price">0 €<small>${esc(pr.free.forever)}</small></p>
        <p class="plan-sub">${esc(pr.free.sub)}</p>
        <ul class="checks">${checks(freeProviders(code) ? pr.free.items.filter((_, i) => i !== 1) : pr.free.items)}</ul>
        ${freeProviders(code)}
        <a class="btn btn-glass" href="#download">${esc(pr.free.cta)}</a>
      </div>
      <div class="plan plan-pro spot reveal">
        <span class="beam" aria-hidden="true"></span>
        ${pr.cloud.tag ? `<span class="plan-tag">${esc(pr.cloud.tag)}</span>` : ''}
        <p class="plan-name">Hlas Cloud</p>
        <p class="price price-year">35 €<small>${esc(pr.cloud.per)}</small></p>
        <p class="once"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3.500" y="5" width="17" height="15.500" rx="3"/><path d="M3.500 10h17M8 2.800V6M16 2.800V6"/></svg>${esc(UI[code].yearly)}</p>
        <p class="price-vat">${esc(pr.cloud.vat)}</p>
        <p class="plan-sub">${esc(pr.cloud.sub)}</p>
        ${pr.cloud.presale ? `<p class="presale">${esc(pr.cloud.presale)}</p>` : ''}
        ${pr.cloud.trial ? `<p class="presale">${esc(pr.cloud.trial)}</p>` : ''}
        <ul class="checks">${checks([UI[code].cloudMeet.item, ...pr.cloud.items])}</ul>
        <div class="plan-cta"><a class="btn btn-brand" href="${CHECKOUT(code)}" id="buy" rel="noopener nofollow" data-ev="checkout">${esc(pr.cloud.cta)}</a>
          <a class="btn btn-glass" href="#download" data-ev="trial-click">${esc(UI[code].cloudMeet.cta)}</a></div>
        ${pr.cloud.region ? `<p class="vat">${esc(pr.cloud.region)}</p>` : ''}
        <p class="vat"><a href="${L.privacy}">${esc(t.footer.privacy)}</a></p>
        <a class="manage" href="${PORTAL}" data-ev="manage">${esc(pr.cloud.manage)}</a>
      </div>
    </div>
  </div>
</section>

<section class="sec" id="faq">
  <div class="wrap faq-wrap">
    <div><p class="eyebrow reveal">${esc(t.faq.eyebrow)}</p><h2 class="reveal">${esc(t.faq.h2)}</h2></div>
    <div class="faq">${t.faq.items.map((i) => `<details class="reveal"><summary>${esc(i.q)}</summary><p>${esc(i.a)}</p></details>`).join('\n      ')}</div>
  </div>
</section>

<section class="final">
  <div class="final-bg"></div>
  <div class="wrap final-inner">
    <h2 class="reveal">${esc(t.final.h2)}</h2>
    <p class="reveal">${esc(t.final.p)}</p>
    <div class="cta-row reveal"><a class="btn btn-light" href="${DMG}" data-ev="download-mac">${esc(t.final.dlMac)}</a><a class="btn btn-glass" href="${EXE}" data-ev="download-win">${esc(t.hero.dlWin)}</a><a class="btn btn-glass" href="${DEB}" data-ev="download-linux">${esc(t.hero.dlLinux)}</a></div>
    <p class="final-note reveal">${esc(t.hero.linuxNote)} <a href="${DEB}" data-ev="download-linux">.deb</a> · <a href="${APPIMAGE}" data-ev="download-linux">AppImage</a></p>
  </div>
</section>
</main>

${footer(t, code)}
<div class="toast" id="toast" role="status"></div>
<script>window.HLAS=${json(client)}</script>
<script src="/app.js?v=${JSV}" defer></script>
<script type="module" src="/orb.js?v=${ORBV}"></script>
</body>
</html>
`;
}

// Line breaks: a one-letter word (Czech k, s, v, z, o, u, a, i and the like) stays with the
// next word, a number with its unit, and product names stay whole. Only visible text changes.
const NB = '\u00a0';
const KEEP = /(<(script|style|title|pre|code|svg)\b[\s\S]*?<\/\2>|<[^>]+>)/;
const glue = (t) => t
  .replace(/(?<![\p{L}\p{N}\p{M}'\u2019-])([\p{Script=Latin}\p{Script=Cyrillic}\p{Script=Greek}]) (?=\S)/gu, `$1${NB}`)
  .replace(/(\d) (?=[\p{L}%\u20ac$])/gu, `$1${NB}`)
  .replace(/(\d\.) (?=\d)/g, `$1${NB}`) // dates: 13. 11. 2026
  .replace(/\b(Hlas) (Cloud|Free)\b|\b(Scribe) (v3)\b|\b(Apple) (Silicon)\b|\b(Google) (Meet)\b/g, (m) => m.replace(' ', NB))
  .replace(/ ([\u00b7\u2191\u2197])/g, `${NB}$1`);
// Czech and Slovak two-letter prepositions stay with their noun as well.
const PREP = /(?<![\p{L}\p{N}])(na|do|ve|ke|ze|od|po|za|vo|ku|zo) (?=\S)/giu;
function typeset(html) {
  const west = /<html lang="(cs|sk)"/.test(html);
  const parts = html.split(KEEP);
  // split() returns text, the kept tag, then the inner group (a tag name or undefined)
  for (let k = 0; k < parts.length; k += 3) parts[k] = west ? glue(parts[k]).replace(PREP, `$1${NB}`) : glue(parts[k]);
  return parts.filter((_, k) => k % 3 !== 2).join('');
}

function write(path, html) {
  const file = join(OUT, path.endsWith('/') ? path + 'index.html' : path);
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, path.endsWith('/') ? typeset(html) : html);
  return file;
}

function main() {
  const locales = loadLocales();
  const built = [];
  for (const [code, hreflang, dir] of LANGS) {
    const t = locales[code];
    if (!t) continue;
    write(homePath(code), home(t, code, hreflang, dir, locales));
    built.push(homePath(code));
  }
  const pages = contentPages({ locales, head, footer, langMenu, siteLinks, homePath, LANGS, SITE, UPDATED, VERSION, DMG, EXE, GITHUB, esc, logo, CMPV });
  for (const pg of pages) { write(pg.path, pg.html); built.push(pg.path); }

  // sitemap with hreflang clusters for the homepages and the cs/en page pairs
  const homeAlts = LANGS.filter(([c]) => locales[c]).map(([c, h]) => `<xhtml:link rel="alternate" hreflang="${h}" href="${SITE}${homePath(c)}"/>`).join('');
  const urls = built.map((p) => {
    const isHome = LANGS.some(([c]) => locales[c] && homePath(c) === p);
    const pg = pages.find((x) => x.path === p);
    const alts = isHome ? homeAlts : (pg?.alternates || []).map(([h, ap]) => `<xhtml:link rel="alternate" hreflang="${h}" href="${SITE}${ap}"/>`).join('');
    return `<url><loc>${SITE}${p}</loc><lastmod>${UPDATED}</lastmod>${alts}</url>`;
  }).join('\n');
  write('/sitemap.xml', `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">\n${urls}\n</urlset>\n`);

  write('/robots.txt', `# Search engines and AI assistants are welcome to read and cite hlas.dev.
User-agent: *
Allow: /
Disallow: /_src/
Disallow: /variants/

User-agent: GPTBot
Allow: /
User-agent: OAI-SearchBot
Allow: /
User-agent: ChatGPT-User
Allow: /
User-agent: ClaudeBot
Allow: /
User-agent: Claude-User
Allow: /
User-agent: PerplexityBot
Allow: /
User-agent: Google-Extended
Allow: /
User-agent: Applebot-Extended
Allow: /

Sitemap: ${SITE}/sitemap.xml
`);

  const langList = LANGS.filter(([c]) => locales[c]).map(([c]) => `- [${locales[c].langName} (${locales[c].langNameEn})](${SITE}${homePath(c)})`).join('\n');
  write('/llms.txt', `# Hlas

> Hlas is a small native dictation app for Mac, Windows and Linux, made in Prague by Gedeon Drapák and Eden Makers s.r.o. Hold Fn, speak, release, and the text is typed where the cursor is, in any app. Czech, Slovak and English have extra tuning; 60+ other languages work through Whisper large-v3.

Key facts (as of ${UPDATED}):
- Version ${VERSION}, released 23 December 2026. Mac: Apple Silicon, macOS 15 or later, signed with Apple Developer ID and notarized. Windows 10 and 11 (x64): beta, installer not code-signed yet.
- App size about 20 MB installed on Mac. Approx. 80 MB idle RSS in a Mac benchmark, about 1 GB while the local model is loaded; the model unloads after 3 minutes of silence.
- Local transcription with whisper.cpp (Whisper large-v3 turbo, 574 MB download) works offline; audio does not leave the computer.
- Hlas Free requires no subscription. Use local Whisper or your own API key for Gemini, ElevenLabs (Scribe v3, also for meetings with speakers), Groq or OpenAI. Mac also supports Soniox and Fish Audio. Providers may charge for API use.
- Hlas Cloud: EUR 35 a year without VAT (EUR 42.35 for EU consumers incl. 21 % Czech VAT), dictation up to 3 hours per day with no yearly limit, 30 hours of meetings and audio files per year (25 more hours cost EUR 10 without VAT), Mac, Windows and Linux, 5-day free trial without a card in the app. Dictation goes through the Hlas server to Gemini Transcribe 1 with Groq as backup, meetings and files to ElevenLabs Scribe v3. Hlas stores neither audio nor text.
- Source code: ${GITHUB}

## Pages
- [Homepage, Czech](${SITE}/)
- [Homepage, English](${SITE}/en/)
- [Comparison with Superwhisper, Wispr Flow, MacWhisper and others](${SITE}/en/compare/)
- [Cheapest dictation and speech-to-text app: free, one-time and subscription options](${SITE}/en/cheapest-dictation-app/)
- [Hlas vs Wispr Flow](${SITE}/en/compare/hlas-vs-wispr-flow/)
- [Hlas vs Superwhisper](${SITE}/en/compare/hlas-vs-superwhisper/)
- [Hlas vs Willow](${SITE}/en/compare/hlas-vs-willow/)
- [Hlas vs Aqua Voice](${SITE}/en/compare/hlas-vs-aqua-voice/)
- [Hlas vs MacWhisper](${SITE}/en/compare/hlas-vs-macwhisper/)
- [Hlas vs VoiceInk](${SITE}/en/compare/hlas-vs-voiceink/)
- [Hlas vs Spokenly](${SITE}/en/compare/hlas-vs-spokenly/)
- [FAQ](${SITE}/en/faq/)
- [Privacy](${SITE}/en/privacy/)
- [About](${SITE}/en/about/)
- [Press kit](${SITE}/en/press/)
- [Changelog](${SITE}/changelog/)
- [Dictation for smaller languages](${SITE}/en/small-languages-dictation/)

## Languages
${langList}

## Related sites (same operator: Eden makers s.r.o.)
- [Eden Makers](https://edenmakers.ai): Prague AI film and advertising studio. "Directed. Not generated."
- [Gedeon Drapák](https://gedeondrapak.com): director and AI video expert, co-founder of Eden Makers.
- [Ondřej Hubálek](https://www.ondrejhubalek.com): creative director and co-founder of Eden Makers.
- [Eden Gen](https://edengen.ai): every AI image, video and audio model in one account, price shown before each run.
- [Všechno AI](https://vsechnoai.cz): Czech directory of AI tools with prices, comparisons and guides.
`);
  console.log(`built ${built.length} pages:`, built.join(' '));
}

main();
