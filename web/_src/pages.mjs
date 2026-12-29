import { vsPages, vsLinks } from './vs.mjs';
import { costChart, dlStrip } from './visual.mjs';
// Content pages (Czech and English). Every page answers its question in the
// first sentence under each heading, so people and AI assistants can quote it.
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

// Prices checked on 15 November 2026 on each vendor's own pricing page. ECB rate 13 November 2026: $1 = €0.90481.
const COMPETITORS = [
  { name: 'Hlas', free: { cs: 'Lokální přepis i vlastní klíče, bez limitu', en: 'Local transcription and your own keys, no limit' }, paid: { cs: 'Hlas Cloud 35 € ročně + DPH', en: 'Hlas Cloud €35 a year + VAT' }, year: '35,00', yearEn: '35.00', note: { cs: 'Bez klíčů a stahování modelu, férové užívání 3 h denně. Mac, Windows a Linux (beta).', en: 'No keys or model download, fair use 3 h a day. Mac, Windows and Linux (beta).' }, url: '/' },
  { name: 'Superwhisper', free: { cs: 'Neomezený lokální Whisper, 3 000 slov Pro zdarma', en: 'Unlimited local Whisper, 3,000 Pro words free' }, paid: { cs: '8,49 $ měsíčně, 84,99 $ ročně, 249,99 $ jednou', en: '$8.49 a month, $84.99 a year, $249.99 once' }, year: '76,90', yearEn: '76.90', note: { cs: 'Vrácení do 30 dní, studenti a neziskovky 40 %.', en: '30-day refund, 40 % off for students and nonprofits.' }, url: 'https://superwhisper.com/docs/billing/plans' },
  { name: 'Wispr Flow', free: { cs: 'Free s týdenními limity', en: 'Free plan with weekly limits' }, paid: { cs: '15 $ měsíčně, 12 $ měsíčně při roční platbě', en: '$15 a month, $12 a month billed yearly' }, year: '130,29', yearEn: '130.29', note: { cs: 'Studenti 50 %, cloudová služba.', en: '50 % off for students, cloud service.' }, url: 'https://wisprflow.ai/pricing' },
  { name: 'Willow', free: { cs: 'Zkušební verze', en: 'Trial' }, paid: { cs: 'Pro 12 $ měsíčně při roční platbě', en: 'Pro $12 a month billed yearly' }, year: '130,29', yearEn: '130.29', note: { cs: 'Cena ověřena 14. 11. 2026.', en: 'Price checked 14 November 2026.' }, url: 'https://willowvoice.com' },
  { name: 'Aqua Voice', free: { cs: '2 000 slov', en: '2,000 words' }, paid: { cs: 'Pro 10 $ měsíčně při roční platbě nebo 12 $ měsíčně, Max 19 $ nebo 24 $', en: 'Pro $10 a month billed yearly or $12 monthly, Max $19 or $24' }, year: '108,58', yearEn: '108.58', note: { cs: 'Studenti 70 %.', en: '70 % off for students.' }, url: 'https://withaqua.com/pricing' },
  { name: 'Spokenly', free: { cs: 'Lokální modely, vlastní klíče', en: 'Local models, your own keys' }, paid: { cs: 'Local+ 29 $ jednou, Pro 12 $ měsíčně (144 $ ročně)', en: 'Local+ $29 once, Pro $12 a month ($144 a year)' }, year: '130,29 (Pro), 26,24 jednou', yearEn: '130.29 (Pro), 26.24 once', note: { cs: 'Mac, Windows, Linux, iOS, Android.', en: 'Mac, Windows, Linux, iOS, Android.' }, url: 'https://spokenly.app/cs' },
  { name: 'VoiceInk', free: { cs: 'Open source', en: 'Open source' }, paid: { cs: '25 $ jednou (1 Mac), 39 $ (2), 49 $ (3)', en: '$25 once (1 Mac), $39 (2), $49 (3)' }, year: '22,62 jednou', yearEn: '22.62 once', note: { cs: 'Apple Silicon, macOS 14.4+, vrácení do 14 dní.', en: 'Apple Silicon, macOS 14.4+, 14-day refund.' }, url: 'https://tryvoiceink.com/' },
  { name: 'MacWhisper', free: { cs: 'Zdarma verze', en: 'Free version' }, paid: { cs: 'Pro 64 € jednou', en: 'Pro €64 once' }, year: '64,00 jednou', yearEn: '64.00 once', note: { cs: 'Důraz na přepis souborů a schůzek.', en: 'Focused on transcribing files and meetings.' }, url: 'https://www.macwhisper.com' },
  { name: 'Šeptem', free: { cs: 'Zdarma bez časového limitu', en: 'Free, no time limit' }, paid: { cs: 'Žádný, platíte Groqu přímo svým klíčem', en: 'None, you pay Groq directly with your key' }, year: '0', yearEn: '0', note: { cs: 'Česká, beta, bez notarizace, má zápisy ze schůzek.', en: 'Czech, beta, not notarized, has meeting notes.' }, url: 'https://septem.inflexion.cz/' },
];

const CSS_DOC = '';

export function contentPages(ctx) {
  const { locales, head, footer, langMenu, homePath, LANGS, SITE, UPDATED, VERSION, GITHUB, DMG, EXE, esc, logo, CMPV } = ctx;
  const pages = [];

  function shell({ code, path, title, description, h1, lead, body, alternates, jsonld = [] }) {
    const t = locales[code];
    const hreflang = code === 'cs' ? 'cs' : 'en';
    const crumbs = { '@context': 'https://schema.org', '@type': 'BreadcrumbList', itemListElement: [{ '@type': 'ListItem', position: 1, name: 'Hlas', item: `${SITE}${homePath(code)}` }, { '@type': 'ListItem', position: 2, name: h1, item: `${SITE}${path}` }] };
    const html = `${head({ code, hreflang, dir: 'ltr', title, description, path, alternates, jsonld: [crumbs, ...jsonld] })}
<header class="nav scrolled" id="nav">
  <a class="brand" href="${homePath(code)}" aria-label="Hlas">${logo()}<span>HLAS</span></a>
  <nav class="nav-links"><a href="${homePath(code)}#features">${esc(t.nav.features)}</a><a href="${homePath(code)}#pricing">${esc(t.nav.pricing)}</a></nav>
  ${langMenu(code, locales, t.nav.language)}
  <a class="btn btn-light btn-sm" href="${DMG}">${esc(t.nav.download)}</a>
</header>
<div class="doc-band" aria-hidden="true"></div>
<main class="doc wrap">
  <p class="doc-crumb"><a href="${homePath(code)}">Hlas</a> / ${esc(h1)}</p>
  <h1>${esc(h1)}</h1>
  <p class="doc-lead">${lead}</p>
  ${body}
  <p class="doc-updated">${code === 'cs' ? 'Aktualizováno' : 'Updated'} ${code === 'cs' ? '22. 12. 2026' : '22 December 2026'}</p>
</main>
${footer(t, code)}
</body>
</html>
`;
    pages.push({ path, html, alternates });
  }
  const pair = (csPath, enPath) => [['cs', csPath], ['en', enPath], ['x-default', enPath]];
  const faqLd = (items) => ({ '@context': 'https://schema.org', '@type': 'FAQPage', mainEntity: items.map(([q, a]) => ({ '@type': 'Question', name: q, acceptedAnswer: { '@type': 'Answer', text: a.replace(/<[^>]+>/g, '') } })) });
  const qa = (items) => items.map(([q, a]) => `<h2>${esc(q)}</h2><p>${a}</p>`).join('\n');

  /* ---------- comparison ---------- */
  for (const code of ['cs', 'en']) {
    const cs = code === 'cs';
    const rows = COMPETITORS.map((c) => `<tr${c.name === 'Hlas' ? ' class="me"' : ''}><th scope="row">${c.url.startsWith('http') ? `<a href="${c.url}" rel="nofollow noopener">${esc(c.name)}</a>` : esc(c.name)}</th><td>${esc(c.free[code])}</td><td>${esc(c.paid[code])}</td><td>${esc(cs ? c.year : c.yearEn)}</td><td>${esc(c.note[code])}</td></tr>`).join('');
    const items = cs ? [
      ['Je Hlas nejlevnější diktovací aplikace?', 'Ne vždy. Hlas Cloud za 35 € ročně je levnější než roční předplatné Superwhisperu (76,90 €), Wispr Flow a Willow (130,29 €) i Aqua Voice (108,58 €). Jednorázové licence VoiceInk (22,62 €) a Spokenly Local+ (26,24 €) vyjdou levněji, a Šeptem i lokální Hlas jsou zdarma.'],
      ['Kdy je lepší Superwhisper?', 'Když chcete jednorázovou doživotní licenci, iOS aplikaci nebo módy s vlastními prompty. Hlas je menší (20 MB), v klidu bere méně paměti a česky má vlastní ladění.'],
      ['Kdy je lepší Wispr Flow?', 'Když potřebujete synchronizaci mezi více zařízeními a týmové funkce. Wispr Flow běží v cloudu, Hlas umí přepisovat i offline přímo v počítači.'],
      ['Kdy je lepší Šeptem?', 'Když chcete zápisy ze schůzek nebo Mac s Intelem. Hlas má lokální režim bez internetu, je podepsaný a notarizovaný Applem a běží i na Windows.'],
      ['Kdy je lepší MacWhisper?', 'Když chcete u nahrávek titulky, export do SRT nebo dávkové zpracování. Hlas je stavěný na diktování do kurzoru, od verze 0.8 ale přepíše i dlouhé nahrávky a na Macu nahraje schůzku se zápisem.'],
    ] : [
      ['Is Hlas the cheapest dictation app?', 'Not always. Hlas Cloud at €35 a year costs less than the yearly plans of Superwhisper (€76.90), Wispr Flow and Willow (€130.29) and Aqua Voice (€108.58). One-time licences of VoiceInk (€22.62) and Spokenly Local+ (€26.24) are cheaper, and Šeptem and local Hlas are free.'],
      ['When is Superwhisper the better choice?', 'When you want a lifetime licence, an iOS app or modes with custom prompts. Hlas is smaller (20 MB), uses less memory when idle and has extra tuning for Czech and Slovak.'],
      ['When is Wispr Flow the better choice?', 'When you need sync across devices and team features. Wispr Flow runs in the cloud; Hlas can also transcribe offline on your computer.'],
      ['When is MacWhisper the better choice?', 'When you need subtitles, SRT export or batch processing. Hlas is built for dictating into the cursor, but since version 0.8 it also transcribes long recordings and, on Mac, records meetings with notes.'],
    ];
    shell({
      code, path: cs ? '/srovnani/' : '/en/compare/', alternates: pair('/srovnani/', '/en/compare/'),
      title: cs ? 'Srovnání diktovacích aplikací pro Mac 2026: ceny | Hlas' : 'Mac dictation apps compared 2026: prices | Hlas',
      description: cs ? 'Hlas, Superwhisper, Wispr Flow, Willow, Aqua Voice, Spokenly, VoiceInk, MacWhisper a Šeptem: ceny, bezplatné verze a v čem je která lepší. Ověřeno 15. 11. 2026.' : 'Hlas, Superwhisper, Wispr Flow, Willow, Aqua Voice, Spokenly, VoiceInk, MacWhisper and Šeptem: prices, free plans and where each one wins. Checked 15 November 2026.',
      h1: cs ? 'Srovnání diktovacích aplikací pro Mac' : 'Mac dictation apps compared',
      lead: cs ? 'Hlas Cloud za 35 € ročně je o 54 až 73 % levnější než roční předplatné Superwhisperu, Wispr Flow a Willow. Jednorázové licence a bezplatné aplikace ale existují taky, proto je tu máme všechny.' : 'Hlas Cloud at €35 a year is 54 to 73 % cheaper than the yearly plans of Superwhisper, Wispr Flow and Willow. One-time licences and free apps exist too, so they are all listed here.',
      body: `${costChart([
  { name: cs ? 'Hlas lokálně' : 'Hlas local', me: true, y: 0 }, { name: 'Hlas Cloud', me: true, y: 35 },
  { name: 'VoiceInk', o: 22.62 }, { name: 'Spokenly Local+', o: 26.24 }, { name: 'MacWhisper Pro', o: 64 },
  { name: cs ? 'Superwhisper doživotně' : 'Superwhisper lifetime', o: 226.19 }, { name: 'Superwhisper Pro', y: 76.9 },
  { name: 'Aqua Voice Pro', y: 108.58 }, { name: 'Wispr Flow', y: 130.29 }, { name: 'Willow Pro', y: 130.29 }, { name: 'Spokenly Pro', y: 130.29 },
], cs, { title: cs ? 'Celkové náklady podle aplikace' : 'Total cost by app', start: 3 })}
<script src="/compare.js?v=${CMPV}" defer></script>
${dlStrip(cs, DMG, EXE)}
<div class="doc-table"><table><thead><tr><th>${cs ? 'Aplikace' : 'App'}</th><th>${cs ? 'Zdarma' : 'Free'}</th><th>${cs ? 'Placený tarif' : 'Paid plan'}</th><th>${cs ? 'Za rok v €' : 'Per year in €'}</th><th>${cs ? 'Poznámka' : 'Note'}</th></tr></thead><tbody>${rows}</tbody></table></div>
<p class="doc-note">${cs ? 'Ceny bez DPH, načtené z oficiálních ceníků 15. 11. 2026 (Willow 14. 11. 2026). Přepočet kurzem ECB z 13. 11. 2026, 1 $ = 0,90481 €. Roční ekvivalent Wispr Flow a Spokenly Pro je 12 $ krát 12. Najdete-li chybu, napište nám na GitHub.' : 'Prices without VAT, taken from the official pricing pages on 15 November 2026 (Willow on 14 November 2026). Converted at the ECB rate of 13 November 2026, $1 = €0.90481. The yearly figure for Wispr Flow and Spokenly Pro is $12 times 12. Spot a mistake? Tell us on GitHub.'}</p>
${vsLinks(cs)}
${qa(items)}`,
      jsonld: [faqLd(items)],
    });
  }

  /* ---------- privacy ---------- */
  for (const code of ['cs', 'en']) {
    const cs = code === 'cs';
    const items = cs ? [
      ['Co zůstane v počítači?', 'Lokální přepis funguje bez účtu a telemetrie. Po testu na Macu lze dobrovolně nahlásit úspěch bez obsahu diktátu. U Cloudu počítáme využití zkoušky a pozdější přechod na předplatné na stejné instalaci. Smart text může poslat text do OpenAI nebo Groq. Přepis při pauzách v Cloudu posílá úseky už během řeči. Dlouhé nahrávky se mohou dočasně uložit u Googlu. Po zpracování Hlas požádá o smazání. Zvuk nepovedeného diktátu zůstane na Macu v Historii, dokud ho nepřepíšeš nebo nesmažeš. Diktát zrušený klávesou Esc se smaže, pokud si nezvolíš jinak.'],
      ['Co se děje s vlastním API klíčem?', 'Zvuk jde přímo k poskytovateli, kterého jste vybrali (Gemini, ElevenLabs, Groq, OpenAI, Soniox nebo Fish Audio), a řídí se jeho podmínkami. Klíč je uložený v systémové klíčence a přes naše servery nejde.'],
      ['Co se děje s Hlas Cloud?', 'Zvuk jde z aplikace přes náš server na Cloudflare ke Googlu (Gemini Transcribe), který ho přepíše a vrátí text. Když Google není dostupný, přepis převezme Groq. Schůzky a zvukové soubory přepisuje ElevenLabs (Scribe, USA), který rozliší i mluvčí. Živý přepis během schůzky jde z aplikace přímo ke Googlu (Gemini Live), náš server k tomu jen vydá dočasný přístup. Když to nejde nebo dojdou hodiny, jde zvuk po krátkých kouscích přes náš server do Groqu, záložně ke Googlu. Překlad se Shiftem dělá Google (Gemini) z přepsaného textu, záložně Groq. Shrnutí schůzky píše Google (Gemini) z přepisu a tvých pokynů, záložně Groq. Hned po dokončení náš server hotový přepis u ElevenLabs smaže. Když se spojení během přepisu přeruší, může u ElevenLabs zůstat podle jejich pravidel. Náš server zvuk ani text neukládá. Ukládáme jen to, co je nutné pro předplatné: identifikátor zákazníka ve Stripe, e-mail, šifrovaný licenční klíč, počet sekund zvuku a množství textu za den kvůli férovému užívání a hodiny schůzek v daném roce.'],
      ['Co se děje s nahrávkami schůzek?', 'Schůzku nahraješ jen ty, samostatným tlačítkem. Hlas zachytí mikrofon a podle volby i zvuk počítače, obrazovku nikdy. O nahrávání předem řekni všem, kdo mluví. Zvuk i zápisy se ukládají ve tvém počítači. Na Macu odejdou k poskytovateli přepisu až po tvém potvrzení, nebo když si automatické odesílání či živý přepis zapneš. Shrnutí pošle přepis tomu, kdo ho píše, a to jen když si o ně řekneš nebo zapneš automatické. Ve Windows a na Linuxu se Hlas ptá před začátkem nahrávání a řekne, komu zvuk po skončení pošle. S místním Whisperem neodejdou nikam. Rozhodnutí a úkoly vybírá Hlas přímo v počítači.'],
      ['Kdo může Hlas ovládat?', 'Na Macu je zapnuté místní ovládání pro AI agenty (MCP). Pracuje jen uvnitř počítače, nic neposlouchá na síti. Spuštění nahrávky a odeslání zvuku musíš pokaždé potvrdit. Když chce agent poprvé číst tvoje přepisy, Hlas se zeptá a bez souhlasu nic nevydá. Připojený agent může text poslat svému poskytovateli AI. Vše vypneš v Nastavení, Obecné.'],
      ['Měříte návštěvnost?', 'Návštěvnost měří Cloudflare Web Analytics. Neukládá cookies ani IP adresu a nesleduje tě napříč weby. Navíc, když na webu klikneš na stažení nebo předplatné, náš server přičte jedničku k počítadlu tlačítka a jazyka stránky, bez jakéhokoli identifikátoru. Google Analytics a reklamní pixely (Google, Meta) se načtou jen tehdy, když jim v liště dole na stránce dáš souhlas; volbu změníš odkazem Cookies v patičce. U zkušební verze Hlas Cloud si aplikace vytvoří náhodné ID instalace, aby šla zkouška spustit jen jednou; ukládáme z něj jen otisk (hash). Stejný otisk slouží k limitu 5 počítačů na jedno předplatné.'],
      ['Kdo zpracovává údaje?', 'Správcem je Eden Makers s.r.o., IČO 24518344, Plzeňská 3352/156, 150 00 Praha. Zpracovateli jsou Stripe (platby a faktury), Cloudflare (server, databáze a měření návštěvnosti bez cookies), Google, Groq a ElevenLabs (přepis zvuku v Hlas Cloud). S tvým souhlasem také Google (Analytics, Ads) a Meta (reklamní pixel).'],
      ['Používá web cookies?', 'Bez tvého souhlasu ne: měření návštěvnosti přes Cloudflare cookies nepoužívá. Google Analytics a reklamní pixely, které cookies používají, se načtou jen se souhlasem. Platební stránka Stripe má vlastní podmínky.'],
    ] : [
      ['What stays on my computer?', 'Local transcription needs no account or telemetry. You can optionally report a successful setup on Mac without sending any dictation content. For Cloud, we count trial use and later paid use on the same install. Smart text may send text to OpenAI or Groq. Cloud phrase transcription sends audio while you speak. Long recordings may be temporarily uploaded to Google. Hlas requests deletion after processing. The audio of a failed dictation stays on the Mac in History until you transcribe or delete it. A dictation cancelled with Esc is deleted unless you choose otherwise.'],
      ['What happens with my own API key?', 'Audio goes straight to the provider you picked (Gemini, ElevenLabs, Groq, OpenAI, Soniox or Fish Audio) under their terms. The key is stored in the system keychain and never passes through our servers.'],
      ['What happens with Hlas Cloud?', 'Audio goes from the app through our server on Cloudflare to Google (Gemini Transcribe), which transcribes it and returns the text. When Google is unavailable, Groq takes over. Meetings and audio files are transcribed by ElevenLabs (Scribe, USA), which also tells speakers apart. The live transcript during a meeting goes from the app straight to Google (Gemini Live); our server only issues a short-lived access token. When that is not possible or the hours are used up, the audio goes in short pieces through our server to Groq, with Google as a backup. Translation with Shift is done by Google (Gemini) from the transcribed text, with Groq as a backup. A meeting summary is written by Google (Gemini) from the transcript and your instructions, with Groq as a backup. As soon as the transcript arrives, our server deletes it from ElevenLabs. If the connection breaks during transcription, it may stay at ElevenLabs under their terms. Our server stores neither the audio nor the text. We only keep what the subscription needs: the Stripe customer ID, your email, an encrypted licence key, the seconds of audio and the amount of text per day for fair use and the meeting hours in the current year.'],
      ['What happens with meeting recordings?', 'Only you start a meeting recording, with its own button. Hlas captures the microphone and, if you choose, the computer sound, never the screen. Tell everyone who speaks before you record. Audio and notes are stored on your computer. On Mac they go to a transcription provider only after you confirm, or when you turn on automatic sending or the live transcript. A summary sends the transcript to whoever writes it, only when you ask for one or turn on automatic ones. On Windows and Linux, Hlas asks before the recording starts and says who gets the audio when it ends. With local Whisper they go nowhere. Decisions and tasks are picked out on your computer.'],
      ['Who can control Hlas?', 'On Mac, local control for AI agents (MCP) is on. It works only inside the computer and nothing listens on the network. Starting a recording and sending audio need your confirmation every time. The first time an agent wants to read your transcripts, Hlas asks, and gives nothing without your consent. A connected agent may send the text to its own AI provider. You can turn all of it off in Settings, General.'],
      ['Do you track visitors?', 'Visits are measured with Cloudflare Web Analytics. It sets no cookies, stores no IP address and does not follow you across sites. When you click download or subscribe, our server also adds one to a counter for that button and the page language, with no identifier. Google Analytics and ad pixels (Google, Meta) load only if you allow them in the bar at the bottom of the page; change your choice with the Cookies link in the footer. For the Hlas Cloud trial the app creates a random install ID so a trial can start only once; we keep only a hash of it. The same hash enforces the limit of 5 computers per subscription.'],
      ['Who processes the data?', 'The controller is Eden Makers s.r.o., company ID 24518344, Plzeňská 3352/156, 150 00 Prague, Czech Republic. Processors are Stripe (payments and invoices), Cloudflare (server, database and cookieless visit measurement), Google, Groq and ElevenLabs (audio transcription in Hlas Cloud). With your consent also Google (Analytics, Ads) and Meta (ad pixel).'],
      ['Does the website use cookies?', 'Not without your consent: the Cloudflare visit measurement uses no cookies. Google Analytics and ad pixels, which do use cookies, load only if you allow them. The Stripe checkout page has its own terms.'],
    ];
    shell({
      code, path: cs ? '/soukromi/' : '/en/privacy/', alternates: pair('/soukromi/', '/en/privacy/'),
      title: cs ? 'Soukromí: diktování offline bez účtu | Hlas' : 'Privacy: offline dictation without an account | Hlas',
      description: cs ? 'Jak Hlas zpracovává zvuk, text a údaje o předplatném.' : 'How Hlas processes audio, text and subscription data.',
      h1: cs ? 'Soukromí' : 'Privacy',
      lead: cs ? 'Lokální Whisper drží zvuk v počítači. Smart text může odeslat přepis k úpravě. Na Macu tomu zabráníš volbou Offline only.' : 'Local Whisper keeps audio on your computer. Smart text may send text for editing. On Mac, use Offline only to prevent this.',
      body: qa(items) + `<p><a href="${GITHUB}/blob/master/Resources/Legal/Privacy.txt">${cs ? 'Text zásad přibalený v aplikaci' : 'Policy text bundled in the app'}</a></p>`,
      jsonld: [faqLd(items)],
    });
  }

  /* ---------- FAQ ---------- */
  for (const code of ['cs', 'en']) {
    const cs = code === 'cs';
    const t = locales[code];
    const extra = cs ? [
      ['Potřebuju účet?', 'Pro lokální režim ne. Účet nepotřebuje ani Hlas Cloud: po zaplacení dostanete licenční klíč, který jedním kliknutím vložíte do aplikace.'],
      ['Jak se Hlas Cloud aktivuje?', 'Po platbě se otevře stránka s licenčním klíčem a tlačítkem Otevřít Hlas. Klíč se vloží do Nastavení a Hlas se přepne na Hlas Cloud. Předplatné spravujete v zákaznickém portálu Stripe.'],
      ['Funguje Hlas Cloud na Windows?', 'Ano, od verze 0.6.0, a od 0.7.0 i na Linuxu. Jedna licence platí až na 5 počítačích, Mac, Windows i Linux dohromady.'],
      ['Je zdrojový kód veřejný?', 'Ano, celý zdrojový kód je na GitHubu. Licenci zdrojového kódu teprve upřesňujeme.'],
    ] : [
      ['Do I need an account?', 'Not for local mode. Hlas Cloud needs no account either: after payment you get a licence key that goes into the app with one click.'],
      ['How is Hlas Cloud activated?', 'After payment a page shows your licence key and an Open Hlas button. The key goes into Settings and Hlas switches to Hlas Cloud. Manage the subscription in the Stripe customer portal.'],
      ['Does Hlas Cloud work on Windows?', 'Yes, from version 0.6.0, and on Linux from 0.7.0. One licence works on up to 5 computers, Mac, Windows and Linux together.'],
      ['Is the source code public?', 'Yes, the full source code is on GitHub. The source licence is still being finalised.'],
    ];
    const items = t.faq.items.map((i) => [i.q, i.a]).concat(extra);
    shell({
      code, path: cs ? '/faq/' : '/en/faq/', alternates: pair('/faq/', '/en/faq/'),
      title: cs ? 'Časté otázky: cena, soukromí, jazyky | Hlas' : 'FAQ: price, privacy, languages | Hlas',
      description: cs ? 'Odpovědi na otázky o Hlasu: cena a faktury, offline režim, RAM, Intel, Windows, Claude Code a Cursor, kam jde zvuk a jaké limity má Hlas Cloud.' : 'Answers about Hlas: price and invoices, offline mode, RAM, Intel, Windows, Claude Code and Cursor, where audio goes and Hlas Cloud limits.',
      h1: cs ? 'Časté otázky' : 'Frequently asked questions',
      lead: cs ? 'Hlas je 20MB diktovací aplikace pro Mac, Windows a Linux. Zdarma přepisuje offline přímo v počítači, Hlas Cloud za 35 € ročně přepisuje bez klíčů a bez stahování modelu.' : 'Hlas is a 20 MB dictation app for Mac, Windows and Linux. For free it transcribes offline on your computer; Hlas Cloud at €35 a year transcribes without keys or a model download.',
      body: qa(items.map(([q, a]) => [q, esc(a)])),
      jsonld: [faqLd(items)],
    });
  }

  /* ---------- about ---------- */
  for (const code of ['cs', 'en']) {
    const cs = code === 'cs';
    const facts = cs ? [['Název', 'Hlas'], ['Verze', VERSION], ['Systémy', 'macOS 15+ na Apple Silicon, Windows 10 a 11 a Linux (beta)'], ['Velikost', '20 MB, v klidu asi 80 MB RAM'], ['Cena', 'Zdarma, Hlas Cloud 35 € ročně + DPH'], ['Jazyky', 'Čeština, slovenština a angličtina s laděním, 60+ dalších přes Whisper'], ['Autor', 'Gedeon Drapák'], ['Firma', 'Eden Makers s.r.o., IČO 24518344, Praha'], ['Zdrojový kód', 'github.com/GedeonDrapak/hlas']]
      : [['Name', 'Hlas'], ['Version', VERSION], ['Platforms', 'macOS 15+ on Apple Silicon, Windows 10 and 11 and Linux (beta)'], ['Size', '20 MB, about 80 MB RAM when idle'], ['Price', 'Free, Hlas Cloud €35 a year + VAT'], ['Languages', 'Czech, Slovak and English with extra tuning, 60+ more via Whisper'], ['Author', 'Gedeon Drapák'], ['Company', 'Eden Makers s.r.o., company ID 24518344, Prague'], ['Source code', 'github.com/GedeonDrapak/hlas']];
    const table = `<div class="doc-table"><table><tbody>${facts.map(([a, b]) => `<tr><th scope="row">${esc(a)}</th><td>${esc(b)}</td></tr>`).join('')}</tbody></table></div>`;
    shell({
      code, path: cs ? '/o-nas/' : '/en/about/', alternates: pair('/o-nas/', '/en/about/'),
      title: cs ? 'O Hlasu: kdo za ním stojí | Hlas' : 'About Hlas: who makes it | Hlas',
      description: cs ? 'Hlas vytvořil v Praze Gedeon Drapák, režisér a AI video expert, se studiem Eden Makers. Fakta o aplikaci, firmě a kontakt.' : 'Hlas is made in Prague by Gedeon Drapák, AI video expert and director, with the studio Eden Makers. Facts about the app, the company and contact.',
      h1: cs ? 'O Hlasu' : 'About Hlas',
      lead: cs ? 'Hlas vznikl, protože žádná diktovací aplikace neuměla pořádně česky. Postavil ho Gedeon Drapák v Praze a vydává ho firma Eden Makers s.r.o.' : 'Hlas exists because no dictation app handled Czech properly. Gedeon Drapák built it in Prague and Eden Makers s.r.o. publishes it.',
      body: `<h2>${cs ? 'Fakta na jednom místě' : 'Facts in one place'}</h2>${table}
<h2>${cs ? 'Kdo za Hlasem stojí?' : 'Who is behind Hlas?'}</h2><p>${cs ? 'Gedeon Drapák, AI video expert a režisér z Prahy (<a href="https://gedeondrapak.com">gedeondrapak.com</a>), a studio <a href="https://edenmakers.ai">Edenmakers</a>, které vytváří AI filmy a reklamy.' : 'Gedeon Drapák, an AI video expert and director from Prague (<a href="https://gedeondrapak.com">gedeondrapak.com</a>), and the studio <a href="https://edenmakers.ai">Edenmakers</a>, which makes AI films and ads.'}</p>
<h2>${cs ? 'Jak nás kontaktovat?' : 'How do I contact you?'}</h2><p>${cs ? `Chyby a nápady pište na <a href="${GITHUB}/issues">GitHub</a>. Fakturační údaje: Eden Makers s.r.o., IČO 24518344, DIČ CZ24518344, Plzeňská 3352/156, 150 00 Praha.` : `Report bugs and ideas on <a href="${GITHUB}/issues">GitHub</a>. Billing details: Eden Makers s.r.o., company ID 24518344, VAT ID CZ24518344, Plzeňská 3352/156, 150 00 Prague, Czech Republic.`}</p>`,
      jsonld: [{ '@context': 'https://schema.org', '@type': 'Organization', '@id': 'https://edenmakers.ai/#organization', name: 'Eden Makers', legalName: 'Eden makers s.r.o.', url: 'https://edenmakers.ai', address: { '@type': 'PostalAddress', streetAddress: 'Plzeňská 3352/156', postalCode: '150 00', addressLocality: 'Praha', addressCountry: 'CZ' }, founder: { '@type': 'Person', '@id': 'https://gedeondrapak.com/#person', name: 'Gedeon Drapák', url: 'https://gedeondrapak.com', jobTitle: 'AI Video Expert & Director' } }],
    });
  }

  /* ---------- press ---------- */
  for (const code of ['cs', 'en']) {
    const cs = code === 'cs';
    const quotes = cs ? ['Hlas je 20MB diktovací aplikace pro Mac, Windows a Linux, která píše česky s háčky a čárkami tam, kam míří kurzor.', 'Lokální režim je zdarma a funguje bez internetu. Hlas Cloud stojí 35 € ročně, o 54 až 73 % méně než roční předplatné Superwhisperu, Wispr Flow nebo Willow.', 'V klidu bere Hlas asi 80 MB RAM, 11 sekund řeči přepíše na Apple Silicon za 1,7 sekundy.']
      : ['Hlas is a 20 MB dictation app for Mac, Windows and Linux that types where your cursor is, with extra tuning for Czech and Slovak.', 'Local mode is free and works offline. Hlas Cloud costs €35 a year, 54 to 73 % less than the yearly plans of Superwhisper, Wispr Flow or Willow.', 'Idle, Hlas uses about 80 MB of RAM; on Apple Silicon it transcribes 11 seconds of speech in 1.7 seconds.'];
    shell({
      code, path: cs ? '/press/' : '/en/press/', alternates: pair('/press/', '/en/press/'),
      title: cs ? 'Press kit: fakta, citace a obrázky | Hlas' : 'Press kit: facts, quotes and images | Hlas',
      description: cs ? 'Vše pro novináře o Hlasu: jedna věta, klíčová čísla, citovatelné věty, obrázky a kontakt.' : 'Everything journalists need about Hlas: one-liner, key numbers, quotable lines, images and contact.',
      h1: cs ? 'Pro média' : 'Press kit',
      lead: cs ? 'Hlas je nejlehčí diktování pro Mac, Windows a Linux, které rozumí češtině: zdarma a offline, nebo v cloudu za 35 € ročně bez klíčů.' : 'Hlas is the lightest dictation app for Mac, Windows and Linux that understands Czech: free and offline, or in the cloud for €35 a year with no keys.',
      body: `<h2>${cs ? 'Tiskové zprávy' : 'Press releases'}</h2><p><a href="${cs ? '/press/hlas-0-8/' : '/en/press/hlas-0-8/'}">${cs ? 'Hlas 0.8 dělá ze schůzek zápisy (22. 12. 2026)' : 'Hlas 0.8 turns meetings into notes (22 December 2026)'}</a></p>
<h2>${cs ? 'Citovatelné věty' : 'Quotable lines'}</h2><ul>${quotes.map((q) => `<li>${esc(q)}</li>`).join('')}</ul>
<h2>${cs ? 'Obrázky' : 'Images'}</h2><p><a href="/assets/og.jpg">${cs ? 'Náhledový obrázek 1200 x 630' : 'Preview image 1200 x 630'}</a> · <a href="/assets/hero.jpg">${cs ? 'Hlavní obrázek webu' : 'Website hero image'}</a></p>
<h2>${cs ? 'Kontakt' : 'Contact'}</h2><p>${cs ? 'Gedeon Drapák, <a href="https://gedeondrapak.com">gedeondrapak.com</a>. Novinky v aplikaci najdete v <a href="/changelog/">changelogu</a>.' : 'Gedeon Drapák, <a href="https://gedeondrapak.com">gedeondrapak.com</a>. App news is in the <a href="/changelog/">changelog</a>.'}</p>`,
    });
  }

  /* ---------- press release 0.8 ---------- */
  for (const code of ['cs', 'en']) {
    const cs = code === 'cs';
    const yes = cs ? 'Ano' : 'Yes', no = cs ? 'Ne' : 'No';
    const rows = cs ? [
      ['Diktování do libovolné aplikace', yes, yes, 'Ano, na Waylandu výchozí text ke zkopírování'],
      ['Offline přepis (Whisper)', 'Ano, Metal', 'Ano, GPU verze zvlášť', 'Ano, Vulkan i procesor'],
      ['Režim jen offline', yes, yes, yes],
      ['Přepis během řeči', 'Ano, s náhledem', yes, yes],
      ['Záchrana nahrávky po chybě', yes, yes, yes],
      ['Přepis souborů bez limitu délky', yes, yes, yes],
      ['Zápis ze schůzky z hotové nahrávky', yes, yes, yes],
      ['Nahrávání schůzky i se zvukem počítače', yes, no, no],
      ['Knihovna schůzek a přehrávač', yes, no, no],
      ['Rozlišení mluvčích', 'Ano, v počítači i přes Hlas Cloud', 'Ano, přes Hlas Cloud', 'Ano, přes Hlas Cloud'],
      ['Ovládání přes AI agenty (MCP), widgety', yes, no, no],
      ['Rozhraní v češtině', yes, no, no],
    ] : [
      ['Dictate into any app', yes, yes, 'Yes, on Wayland text to copy by default'],
      ['Offline transcription (Whisper)', 'Yes, Metal', 'Yes, separate GPU build', 'Yes, Vulkan and CPU'],
      ['Offline only mode', yes, yes, yes],
      ['Phrases while speaking', 'Yes, with preview', yes, yes],
      ['Recover a recording after an error', yes, yes, yes],
      ['Audio files of any length', yes, yes, yes],
      ['Meeting notes from a recording', yes, yes, yes],
      ['Record a meeting with computer sound', yes, no, no],
      ['Meeting library and player', yes, no, no],
      ['Telling speakers apart', 'Yes, on the Mac or with Hlas Cloud', 'Yes, with Hlas Cloud', 'Yes, with Hlas Cloud'],
      ['Control by AI agents (MCP) and widgets', yes, no, no],
      ['App in Czech, English and German (beta)', yes, 'English', 'English'],
    ];
    const table = `<div class="doc-table"><table><thead><tr><th>${cs ? 'Funkce' : 'Feature'}</th><th>Mac</th><th>Windows</th><th>Linux</th></tr></thead><tbody>${rows.map(([f, ...c]) => `<tr><th scope="row">${esc(f)}</th>${c.map((x) => `<td>${esc(x)}</td>`).join('')}</tr>`).join('')}</tbody></table></div>`;
    const news = { '@context': 'https://schema.org', '@type': 'NewsArticle', headline: cs ? 'Hlas 0.8 dělá ze schůzek zápisy' : 'Hlas 0.8 turns meetings into notes', datePublished: '2026-12-22', dateModified: UPDATED, inLanguage: code, image: `${SITE}/assets/og.jpg`, author: { '@type': 'Person', name: 'Gedeon Drapák', url: 'https://gedeondrapak.com' }, publisher: { '@type': 'Organization', name: 'Eden Makers s.r.o.', url: SITE } };
    shell({
      code, path: cs ? '/press/hlas-0-8/' : '/en/press/hlas-0-8/', alternates: pair('/press/hlas-0-8/', '/en/press/hlas-0-8/'), jsonld: [news],
      title: cs ? 'Hlas 0.8: zápisy ze schůzek a rychlejší diktování | Tisková zpráva' : 'Hlas 0.8: meeting notes and faster dictation | Press release',
      description: cs ? 'Hlas 0.8 pro Mac, Windows a Linux dělá ze schůzek zápisy, přepisuje už během řeči a zachrání nahrávku, když přepis selže.' : 'Hlas 0.8 for Mac, Windows and Linux turns meetings into notes, transcribes while you speak and saves a recording when transcription fails.',
      h1: cs ? 'Hlas 0.8 dělá ze schůzek zápisy' : 'Hlas 0.8 turns meetings into notes',
      lead: cs ? 'Praha, 22. prosince 2026. Česká diktovací aplikace Hlas vychází ve verzi 0.8 pro Mac, Windows a Linux. Z nahrávky schůzky vytáhne rozhodnutí a úkoly, a to i bez internetu.' : 'Prague, 22 December 2026. The Czech dictation app Hlas is out in version 0.8 for Mac, Windows and Linux. It pulls decisions and tasks out of a meeting recording, even without the internet.',
      body: cs ? `
<h2>Schůzka, přepis, úkoly</h2>
<p>Na Macu Hlas nahraje mikrofon i zvuk počítače, záznam přepíše a připraví zápis s hlavními body, rozhodnutími a úkoly. Zápis se dá upravit, sdílet a přehrát spolu s nahrávkou. Od verze 0.8.1 nahrává schůzky i Hlas pro Windows a Linux. S lokálním modelem Whisper nic neopustí počítač. Zápis vybírá věty přímo z přepisu, nic si nedomýšlí. S Hlas Cloudem přepíše celou nahrávku model Scribe v3 od ElevenLabs a rozliší až 32 mluvčích. Nahrávka dlouhá 43 minut byla v našem testu hotová za 21 sekund.</p>
<h2>Text už během řeči</h2>
<p>S Gemini a Hlas Cloudem se každá věta přepíše v okamžiku, kdy se mluvčí odmlčí. Na konci diktátu je tak většina práce hotová. Funkce je volitelná.</p>
<h2>Hlas poslouchá i AI agenty</h2>
<p>Claude Code, Codex a další agenti mohou na Macu spustit nahrávání nebo pracovat se zápisy přes místní rozhraní MCP. Nahrávání, odeslání zvuku i první čtení textu musí člověk potvrdit.</p>
<h2>Nahrávka se neztratí</h2>
<p>Když vypadne internet nebo služba, diktát zůstane pět minut v paměti a jde ho přepsat lokálně. Hlas také upozorní, když úprava textu změní nadiktované číslo, e-mail nebo zápor.</p>
<h2>Linux jako plnohodnotná verze</h2>
<p>Linux dostal nastavení, historii a průvodce, diktování s podržením klávesy a zrychlení na grafické kartě. Na Radeonu RX 9060 XT trvá přepis 8,7 sekundy řeči jednu sekundu, na procesoru 8,9 sekundy. Linuxovou verzi vyvinul Daniel Lošák, který ji pro Hlas píše jako open source.</p>
<h2>Co umí která platforma</h2>${table}
<h2>Cena a dostupnost</h2>
<p>Hlas je zdarma s lokálním modelem i s vlastním API klíčem. Hlas Cloud stojí 35 € ročně bez DPH: diktování až 3 hodiny denně a 30 hodin schůzek a souborů ročně, dalších 25 hodin za 10 €. Vyzkoušet ho jde 5 dní bez karty. Verze pro Mac potřebuje Apple Silicon a macOS 15, verze pro Windows a Linux jsou v betě.</p>
<p><a href="/#download">Stáhnout Hlas 0.8</a> · <a href="/changelog/">Všechny změny</a> · <a href="${GITHUB}">Zdrojový kód</a></p>
<h2>O Hlasu</h2>
<p>Hlas je diktovací aplikace z Prahy laděná na češtinu. Vyvíjí ji Gedeon Drapák, vydává Eden Makers s.r.o. a zdrojový kód je veřejný pod licencí MIT. Obrázky a fakta jsou v <a href="/press/">sekci pro média</a>.</p>` : `
<h2>Meeting, transcript, tasks</h2>
<p>On Mac, Hlas records the microphone and the computer's sound, transcribes the recording and prepares notes with highlights, decisions and tasks. You can edit the notes, share them and play the recording next to them. Since version 0.8.1, Hlas for Windows and Linux records meetings too. With the local Whisper model nothing leaves the computer. Notes are sentences taken from the transcript, so nothing is made up. With Hlas Cloud, Scribe v3 by ElevenLabs transcribes the whole recording and tells up to 32 speakers apart. In our test, a 43-minute recording was ready in 21 seconds.</p>
<h2>Text while you speak</h2>
<p>With Gemini and Hlas Cloud, each phrase is transcribed the moment you pause, so most of the work is done when you finish. The option is yours to turn on.</p>
<h2>Works with AI agents</h2>
<p>On Mac, Claude Code, Codex and other agents can start a recording or work with your notes through a local MCP interface. Recording, sending audio and the first reading of text need a person to confirm.</p>
<h2>A recording is not lost</h2>
<p>When the internet or a service fails, the dictation stays in memory for five minutes and can be transcribed locally. Hlas also asks you to review the text when editing changes a dictated number, e-mail or negation.</p>
<h2>Linux grows up</h2>
<p>Linux gets settings, history and a welcome tour, hold-to-talk and graphics card acceleration. On a Radeon RX 9060 XT, 8.7 seconds of speech take one second, compared with 8.9 seconds on the processor. The Linux version is built by Daniel Lošák as an open source contribution.</p>
<h2>What each platform can do</h2>${table}
<h2>Price and availability</h2>
<p>Hlas is free with the local model or your own API key. Hlas Cloud costs €35 a year without VAT: dictation up to 3 hours a day and 30 hours of meetings and files a year, another 25 hours for €10. The trial lasts 5 days and needs no card. The Mac version needs Apple Silicon and macOS 15. Windows and Linux are in beta.</p>
<p><a href="/en/#download">Download Hlas 0.8</a> · <a href="/changelog/">All changes</a> · <a href="${GITHUB}">Source code</a></p>
<h2>About Hlas</h2>
<p>Hlas is a dictation app from Prague, tuned for Czech. It is developed by Gedeon Drapák and published by Eden Makers s.r.o. The source code is public under the MIT licence. Images and facts are in the <a href="/en/press/">press kit</a>.</p>`,
    });
  }

  /* ---------- changelog (English, from CHANGELOG.md) ---------- */
  {
    const md = readFileSync(join(ROOT, 'CHANGELOG.md'), 'utf8');
    const html = md.split('\n').filter((l) => !l.startsWith('# ')).map((l) => {
      if (l.startsWith('## ')) return `<h2>${esc(l.slice(3))}</h2>`;
      if (l.startsWith('- ')) return `<li>${esc(l.slice(2)).replace(/`([^`]+)`/g, '<code>$1</code>')}</li>`;
      return '';
    }).join('\n').replace(/(<li>[\s\S]*?<\/li>)(?=\n<h2>|\s*$)/g, (m) => m).replace(/((?:<li>.*<\/li>\n?)+)/g, '<ul>$1</ul>');
    shell({
      code: 'en', path: '/changelog/', alternates: [['en', '/changelog/'], ['x-default', '/changelog/']],
      title: 'Changelog: what is new in Hlas',
      description: 'Every Hlas release with its changes: automatic updates, filler removal, spoken symbols, vocabulary, Windows and more.',
      h1: 'Changelog',
      lead: 'See the latest changes below. Every release is also on GitHub with its download.',
      body: html,
    });
  }

  /* ---------- languages hub ---------- */
  {
    const tuned = new Set(['cs', 'sk', 'en']);
    const rows = LANGS.filter(([c]) => locales[c]).map(([c, h]) => `<tr><th scope="row"><a href="${homePath(c)}" hreflang="${h}">${esc(locales[c].langName)}</a></th><td>${esc(locales[c].langNameEn)}</td><td>${tuned.has(c) ? 'Extra tuning (priming prompt)' : 'Whisper large-v3, no extra tuning yet'}</td><td>${esc(locales[c].meta.kw || locales[c].meta.title)}</td></tr>`).join('');
    shell({
      code: 'en', path: '/en/small-languages-dictation/', alternates: [['en', '/en/small-languages-dictation/'], ['x-default', '/en/small-languages-dictation/']],
      title: 'Dictation for smaller languages on Mac, Windows and Linux | Hlas',
      description: 'Hlas started with Czech and works in 60+ languages. See which languages have extra tuning, which run on plain Whisper large-v3, and help us test yours.',
      h1: 'Dictation for smaller languages',
      lead: 'Hlas was built in Prague for Czech, a language big dictation apps treat as an afterthought. Czech, Slovak and English have extra tuning; every other language below runs on Whisper large-v3 as is.',
      body: `<h2>Which languages does Hlas support?</h2><p>More than 60, everything Whisper large-v3 can transcribe. Each language below has its own page written natively, not machine-switched.</p>
<div class="doc-table"><table><thead><tr><th>Language</th><th>English name</th><th>Status</th><th>Page focus</th></tr></thead><tbody>${rows}</tbody></table></div>
<h2>Why are only three languages tuned?</h2><p>Tuning means a priming prompt and tests with native speakers, and we only ship it where we can check the result ourselves. If you speak one of these languages, <a href="${GITHUB}/issues">tell us on GitHub</a> how Hlas does and which words it gets wrong.</p>`,
    });
  }

  /* ---------- keyword landing pages ---------- */
  shell({
    code: 'cs', path: '/diktovani-cesky-mac/', alternates: [['cs', '/diktovani-cesky-mac/'], ['en', '/en/czech-dictation-mac/'], ['x-default', '/en/czech-dictation-mac/']],
    title: 'Jak diktovat česky na Macu: návod a aplikace | Hlas',
    description: 'Jak diktovat česky na Macu: vestavěné diktování v macOS, nebo Hlas s modelem Whisper, který funguje offline, píše diakritiku a zná váš slovník.',
    h1: 'Jak diktovat česky na Macu',
    lead: 'Na Macu můžete diktovat česky vestavěným diktováním v macOS, nebo aplikací Hlas, která přepisuje modelem Whisper přímo v počítači, i bez internetu, a píše do jakékoli aplikace.',
    body: `<h2>Jak zapnout vestavěné diktování v macOS?</h2><p>Nastavení systému, Klávesnice, Diktování: zapněte ho a jako jazyk přidejte češtinu. Diktování spustíte dvojím stiskem klávesy Fn nebo klávesou s mikrofonem.</p>
<h2>Jak diktovat česky s Hlasem?</h2><p><a href="${DMG}">Stáhněte Hlas</a>, při prvním spuštění povolte mikrofon a zpřístupnění a v průvodci vyberte lokální model. Pak podržte Fn, mluvte a pusťte: text přistane tam, kde máte kurzor.</p>
<h2>Proč nefunguje vestavěné diktování?</h2><p>Nejčastěji chybí oprávnění pro mikrofon, je obsazená klávesa Fn jinou zkratkou, nebo je jako vstup vybraný Bluetooth mikrofon, který při nahrávání přepne do horší kvality. Hlas nezávisí na systémovém diktování, takže funguje, i když vestavěné ne.</p>
<h2>Jak naučit diktování jména a značky?</h2><p>V Hlasu je přidejte do slovníku spolu s tím, jak je model slyší špatně, třeba Seedance a „sídens“. Od té doby je Hlas napíše správně.</p>
<h2>Funguje to bez internetu?</h2><p>S lokálním modelem ano. Model má 574 MB, stáhne se jednou a přepis pak běží celý ve vašem počítači.</p>`,
  });
  shell({
    code: 'en', path: '/en/czech-dictation-mac/', alternates: [['cs', '/diktovani-cesky-mac/'], ['en', '/en/czech-dictation-mac/'], ['x-default', '/en/czech-dictation-mac/']],
    title: 'How to dictate in Czech on a Mac | Hlas',
    description: 'Dictate in Czech on a Mac with built-in macOS dictation or with Hlas, which runs Whisper offline, keeps Czech diacritics and learns your vocabulary.',
    h1: 'How to dictate in Czech on a Mac',
    lead: 'You can dictate Czech on a Mac with built-in macOS dictation, or with Hlas, which transcribes with Whisper on your computer, also offline, and types into any app.',
    body: `<h2>Who is this for?</h2><p>Foreigners writing in Czech, companies with Czech teams and anyone who switches between Czech and English. Hlas keeps háčky and čárky in place thanks to a Czech priming prompt.</p>
<h2>How do I start?</h2><p><a href="${DMG}">Download Hlas</a>, allow the microphone and Accessibility, pick the local model, then hold Fn, speak and release.</p>
<h2>Can I mix Czech and English?</h2><p>Yes. Pin both languages or leave Hlas on auto-detect; English terms inside Czech sentences stay intact, and you can add names to the vocabulary.</p>`,
  });
  shell({
    code: 'cs', path: '/pro/programatory/', alternates: [['cs', '/pro/programatory/'], ['en', '/en/developers/'], ['x-default', '/en/developers/']],
    title: 'Diktování promptů do Claude Code a Cursoru česky | Hlas',
    description: 'Diktujte prompty do Claude Code, Cursoru a terminálu česky i anglicky. Mluvené symboly, slovník pro názvy knihoven a 80 MB RAM v klidu.',
    h1: 'Diktování pro programátory',
    lead: 'Hlas diktuje prompty do Claude Code, Cursoru, terminálu i ChatGPT, česky i anglicky, a mluvené symboly jako zavináč nebo podtržítko převede na znaky.',
    body: `<h2>Proč diktovat prompty?</h2><p>Mluvíte zhruba třikrát rychleji, než píšete, a delší prompty s kontextem dávají lepší výsledky. Hlas píše do kterékoli aplikace, kde je kurzor.</p>
<h2>Jak napsat názvy knihoven správně?</h2><p>Přidejte je do slovníku i s tím, jak je model slyší, třeba Kubernetes a „kubernetis“. Hlas je pak napíše přesně.</p>
<h2>Jaké symboly jde vyslovit?</h2><p>V Labs zapněte mluvené symboly: zavináč, podtržítko, lomítko, mřížka, závorky, dvojtečka a další, plus „tečka com“ pro domény. Funguje česky a anglicky.</p>
<h2>Zpomalí to počítač?</h2><p>Ne. V klidu Hlas bere asi 80 MB RAM a model se po 3 minutách ticha uvolní. S Hlas Cloud se žádný model nenačítá vůbec.</p>`,
  });
  shell({
    code: 'en', path: '/en/developers/', alternates: [['cs', '/pro/programatory/'], ['en', '/en/developers/'], ['x-default', '/en/developers/']],
    title: 'Dictate prompts into Claude Code and Cursor | Hlas',
    description: 'Dictate prompts into Claude Code, Cursor and the terminal. Spoken symbols, a vocabulary for library names and 80 MB of RAM when idle.',
    h1: 'Dictation for developers',
    lead: 'Hlas dictates prompts into Claude Code, Cursor, the terminal and ChatGPT, and turns spoken symbols like "at sign" or "underscore" into characters.',
    body: `<h2>Why dictate prompts?</h2><p>You speak about three times faster than you type, and longer prompts with context get better results. Hlas types into any app with a cursor.</p>
<h2>How do I get library names right?</h2><p>Add them to the vocabulary with how the model mishears them, for example Kubernetes and "cooper netties". Hlas then writes them exactly.</p>
<h2>Which symbols can I say?</h2><p>Turn on spoken symbols in Labs: at sign, underscore, slash, hashtag, parentheses, colon and more, plus "dot com" for domains. Works in English and Czech.</p>
<h2>Will it slow my machine down?</h2><p>No. Idle, Hlas uses about 80 MB of RAM and the model unloads after 3 minutes of silence. Hlas Cloud loads no model at all.</p>`,
  });
  shell({
    code: 'cs', path: '/diktovani-windows/', alternates: [['cs', '/diktovani-windows/'], ['x-default', '/diktovani-windows/']],
    title: 'Diktování česky na Windows: Hlas beta | Hlas',
    description: 'Hlas pro Windows 10 a 11 je v betě: lokální Whisper i vlastní API klíč. Co funguje, co zatím chybí a proč Windows varuje před instalátorem.',
    h1: 'Diktování česky na Windows',
    lead: 'Hlas pro Windows 10 a 11 je v betě. Umí lokální model Whisper i vlastní API klíč, Hlas Cloud od verze 0.6.0, a instalátor ještě není podepsaný.',
    body: `<h2>Proč Windows varuje před instalátorem?</h2><p>Instalátor zatím nemá podpis kódu, proto SmartScreen ukáže varování. Klikněte na Další informace a Přesto spustit. Podpis přidáme před veřejným startem.</p>
<h2>Co na Windows funguje?</h2><p>Diktování klávesovou zkratkou do jakékoli aplikace, lokální model Whisper, Hlas Cloud, vlastní klíče Gemini, ElevenLabs, Groq a OpenAI, slovník a historie. Aplikace je nativní, napsaná v Rustu.</p>
<h2>Funguje na Windows Hlas Cloud?</h2><p>Ano, od verze 0.6.0. V Nastavení na stránce Hlas Cloud spustíte 5denní zkoušku zdarma nebo vložíte licenční klíč. Jedna licence platí až na 5 počítačích.</p>
<p><a class="btn btn-light" href="${ctx.EXE}">Stáhnout Hlas pro Windows (beta)</a></p>`,
  });

  /* ---------- Slovak landing ---------- */
  if (locales.sk) {
    const t = locales.sk;
    const html = `${head({ code: 'sk', hreflang: 'sk', dir: 'ltr', title: 'Diktovanie po slovensky na Macu: návod | Hlas', description: 'Ako diktovať po slovensky na Macu: vstavané diktovanie v macOS alebo Hlas s modelom Whisper, ktorý funguje offline a má ladenie pre slovenčinu.', path: '/sk/diktovanie-slovensky-mac/', alternates: [['sk', '/sk/diktovanie-slovensky-mac/'], ['x-default', '/en/czech-dictation-mac/']] })}
<header class="nav scrolled" id="nav"><a class="brand" href="/sk/" aria-label="Hlas">${logo()}<span>HLAS</span></a><nav class="nav-links"><a href="/sk/#features">${esc(t.nav.features)}</a><a href="/sk/#pricing">${esc(t.nav.pricing)}</a></nav>${langMenu('sk', locales, t.nav.language)}<a class="btn btn-light btn-sm" href="${DMG}">${esc(t.nav.download)}</a></header>
<div class="doc-band" aria-hidden="true"></div>
<main class="doc wrap">
<p class="doc-crumb"><a href="/sk/">Hlas</a> / Diktovanie po slovensky na Macu</p>
<h1>Ako diktovať po slovensky na Macu</h1>
<p class="doc-lead">Na Macu môžete diktovať po slovensky vstavaným diktovaním v macOS alebo aplikáciou Hlas, ktorá prepisuje modelom Whisper priamo v počítači, aj bez internetu, a má pre slovenčinu vlastný úvodný prompt.</p>
<h2>Má Hlas ladenie pre slovenčinu?</h2><p>Áno. Slovenčina má rovnako ako čeština a angličtina vlastný úvodný prompt, ktorý drží diakritiku, čiarky a veľké písmená na mieste.</p>
<h2>Ako začať?</h2><p><a href="${DMG}">Stiahnite Hlas</a>, povoľte mikrofón a sprístupnenie a vyberte lokálny model. Potom podržte Fn, hovorte a pustite.</p>
<h2>Funguje to bez internetu?</h2><p>S lokálnym modelom áno. Model má 574 MB, stiahne sa raz a prepis potom beží celý vo vašom počítači.</p>
<p class="doc-updated">Aktualizované 15. 11. 2026</p>
</main>
${footer(t, 'sk')}
</body>
</html>
`;
    pages.push({ path: '/sk/diktovanie-slovensky-mac/', html, alternates: [['sk', '/sk/diktovanie-slovensky-mac/']] });
  }

  vsPages({ COMPETITORS, shell, qa, faqLd, pair, esc, DMG, EXE, CMPV });
  return pages;
}
