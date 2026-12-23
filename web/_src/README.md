# hlas.dev source

The site is generated. Edit these files, never the generated `index.html` pages:

- `locales/<code>.json`: all text of the homepage in one language (40 languages). `en.json` is the master for structure.
- `ui-strings.json`: Hlas Cloud texts in 40 languages, consent banner and send-link form in the 37 that are not in `build.mjs`.
- `../assets/call/`: webcam loops of the meeting scene (AI generated people from the 0.8 promo film). The scene is `meetings()` here, `meetScene` in `app.js`.
- `build.mjs`: homepage template, language list, hreflang, schema.org, sitemap.xml, robots.txt, llms.txt.
- `pages.mjs`: content pages in Czech and English (comparison, privacy, FAQ, about, press, changelog, language hub, keyword pages).

Build: `node web/_src/build.mjs` (no dependencies). Output lands in `web/`.

Rules: no em or en dashes; Czech, Slovak and English are the only tuned languages, every other page must say so honestly; prices checked 15 November 2026.

Homepage order: hero, stats, features, performance, price comparison, languages, meetings, vocabulary (Czech and English only), pricing, FAQ. News about a version goes below the languages, never between the hero and the features.
