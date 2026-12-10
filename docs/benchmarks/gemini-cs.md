# Gemini Transcribe 1 vs. Whisper vs. ElevenLabs Scribe na češtině

Benchmark z 2026-12-11. Otázka: je nový Google Gemini Transcribe 1 (`gemini-transcribe-1`) na češtině lepší než Whisper, který Hlas pouští lokálně, a než ElevenLabs Scribe? Kolik stojí? Má ho Hlas nabízet jako engine s vlastním klíčem (BYOK) a má na něj přejít Hlas Cloud?

## TL;DR

- **Gemini vs. Whisper: na reálné řeči je Gemini lepší, na krátkém čistém diktátu remíza.** Na rozhlasové debatě udělá Gemini o 39 % méně záměn a výpadků slov (8.4 % proti 13.7 %; referenci ale pořídil starší Gemini, takže číslo může Gemini trochu nadsazovat), správně píše jména (Annu Vošalíkovou, Gedeona Drapáka) a nevyhlazuje řeč. Na syntetickém diktátu mají oba 5.3 % WER. Hlavně ale Gemini **v žádné z pěti pastí na halucinace nic nevymyslel ani neztratil**. Whisper ve stejném testu napsal "Titulky vytvořil JohnyX.", "Titulky vytvořil Jirka Kováč", "www.hradeckralove.org" a "Konec.". Tři z pastí (ticho, tichý šum, ticho na konci) Hlas sám odfiltruje dřív, než audio pošle enginu. Projdou ale dvě: hlasitější šum (Whisper "Konec.") a dlouhá pauza uprostřed diktátu, po které Whisper ztratil 8 slov.
- **Gemini vs. Scribe v3: Scribe je lepší.** Má lepší výsledek v syntetice (3.0 % proti 5.3 %), na reálné řeči (6.5 % proti 8.4 % záměn a výpadků) i ve formátu (velká písmena a interpunkce). Se slovníkem jsou na syntetice stejně dobré (0.7 % chyb mimo zápis čísel, 19/20 termínů). Gemini má navíc jen tři věci: nižší latenci (viz níže), čísla číslicemi bez nastavování (Scribe to umí s `numbers_format=digits`) a režim `smart`, který text učeše a udělá z výčtu odrážky.
- **Cena: Gemini je dražší, než Google uvádí.** Ceník počítá s ~$0.19/h, na češtině jsem naměřil **$0.245/h**, protože český přepis má 294 výstupních tokenů za minutu místo předpokládaných 175. Scribe v3 stojí podle ceníku ElevenLabs $0.20/h na všech plánech, se slovníkem (keyterms) $0.25/h, tedy stejně jako Gemini se slovníkem. Groq Whisper stojí $0.04/h a lokální Whisper nic. Free tier Gemini je zdarma, ale Google na datech trénuje.
- **Latence: rozhoduje `"store": false`.** Interactions API si každý požadavek standardně ukládá (55 dní). S výchozím nastavením trvá krátký diktát (6-16 s) v mediánu 1.9 s. Se `"store": false` je to **0.53 s**, takže Gemini je rychlejší než Scribe (0.83 s). Lokální Whisper na M5 Pro potřebuje 0.33 s.
- **Doporučení:** Gemini přidat do Hlasu jako BYOK engine, vždy se `"store": false` a se slovníkem v `custom_vocabulary`. Jako doporučený cloudový engine pro češtinu ale vychází lépe Scribe v3 (přesnější, za stejnou cenu). **Hlas Cloud zatím na Gemini nepřepínat**: stál by asi 5.5x víc než Groq. Pokud jde o kvalitu Cloudu, je levnější nejdřív přidat ochranu proti halucinacím (VAD před Whisperem). Pokud by Cloud dostal dražší "Pro" úroveň, víc se pro ni hodí Scribe než Gemini: je přesnější a stojí stejně.

## Setup

Stroj: Apple M5 Pro, 64 GB, macOS, připojení z Prahy. Klíče jen z prostředí. Groq a OpenAI jsem netestoval, protože k nim nebyl klíč. Jejich ceny jsou jen z ceníků.

| Běh | Engine | Nastavení |
|---|---|---|
| `whisper` | whisper.cpp 1.9.5 `whisper-cli`, Metal, flash attention | `ggml-large-v3-turbo-q5_0.bin`, `-l cs`, beam 5, temperature 0 s výchozím fallbackem, 6 vláken, priming prompt "Toto je přesný přepis mluveného projevu se správnou diakritikou, interpunkcí a velkými písmeny." Stejně jako `LocalWhisper.swift`. |
| `whisper_vocab` | to samé | prompt + slovník oddělený čárkami, jak ho Hlas připojuje (`Settings.vocabularyPrompt`) |
| `gemini` | Gemini Transcribe 1, `POST v1beta/interactions` | verbatim (výchozí režim), `language_codes: ["cs-CZ"]`, WAV 16 kHz inline v base64 |
| `gemini_vocab` | to samé | + `custom_vocabulary` |
| `gemini_smart` | to samé | `"mode": "smart"` |
| `scribe` | ElevenLabs Scribe v3 (`scribe_v3`, nejnovější model v dokumentaci) | `language_code=ces`, `tag_audio_events=false`, bez časových značek |
| `scribe_vocab` | to samé | + `keyterms` |
| `scribe_digits` | to samé | + `numbers_format=digits` |

Slovník je pro všechny tři enginy stejný (15 položek): Seedance, Higgsfield, Kling, Mindfall Protocol, Edenmakers, Tomáš Hubálek, Darina, Ondra, ElevenLabs, Google Drive, pull request, storyboard, Hlas, Gedeon Drapák, AI.

### Testovací sady

**A) Syntetika (přesná reference).** Stejných 21 diktátů jako v benchmarku Parakeetu (`parakeet-cs/references.json`): Slack, e-mail, poznámky, nákupní seznam, čísla, data, částky, jména, tech slang, ř ů ě, jazykolam. Audio jsem znovu vygeneroval přes ElevenLabs `eleven_multilingual_v2` se stejnými 4 českými hlasy (2 602 znaků). Klipy mají 6.0-16.4 s. K tomu 5 kopií s růžovým šumem na 20 dB SNR.

**B) Reálná řeč.** Debata Radiožurnálu z KVIFF 2026 (4 mluvčí, venkovní studio, skákání do řeči). Odkaz na mp3 z vaultu už vrací 404, aktuální soubor je `https://croaod.cz/download/21f28d35-1fa9-49c9-bd34-3ead924be44c.mp3` (odkaz z článku na rozhlas.cz, 21:09 min). Soubor je rozřezaný v pauzách (`chunk_long.py`) na 53 kusů po 4-28 s, takže každý engine dostal úplně stejné vstupy. Reference je přepis z vaultu bez hlavičky, časů a jmen mluvčích, má 2 894 slov.

> **Pozor na KVIFF referenci.** Pořídil ji Gemini (starší model) a je učesaná: chybí v ní vycpávková slova, opakování a přeřeky. Gemini a Scribe přepisují doslovně (3 630 a 3 672 slov), Whisper vyhlazuje (3 296 slov). Každé doslovně přepsané "jako" nebo "jo" je proti téhle referenci vložka, takže hrubé WER zvýhodňuje Whisper. Férovější srovnání obsahu je **(S+D)/N**: záměny a výpadky slov na počet slov reference, bez vložek. Absolutní čísla neber vážně, platí pořadí.

**C) Pasti na halucinace.** Fixture `windows/tests/fixtures/czech-48k.wav` má 6.1 s, ne 14 s. Testoval jsem ji samotnou a s doplněnými 40 s digitálního ticha. Dál 8 s digitálního ticha a 8 s růžového šumu (špička 0.003, RMS 0.0007). Počítám slova, která engine přidá navíc.

Hlas sám nahrávku zahodí, když v ní žádný vzorek nepřekročí 0.01, a ticho na konci zkrátí na 0.6 s (`AudioPreparation.padded`). Tyhle tři pasti by se tedy v aplikaci k enginu vůbec nedostaly. Proto jsem přidal dvě, které ochranou projdou: 8 s růžového šumu se špičkou 0.05 (RMS 0.012, třeba ventilátor nebo hluk v místnosti) a fixture dvakrát za sebou s pauzou 20 s uprostřed.

### Metriky

WER a CER (jiwer) po normalizaci: NFC, nezlomitelné mezery na mezery, malá písmena, `%` na "procent", interpunkce pryč, `3 500` na `3500`. "Bez diakritiky" navíc odstraní háčky a čárky. **"Mimo formát čísel"** nepočítá chyby, kde jsou na obou stranách jen čísla nebo číslovky ("sedm" proti "7", "korun" proti "Kč"), protože jde o volbu zápisu, ne o chybu rozpoznání. "Formát WER" nechává velká písmena a interpunkci jako samostatné tokeny. "Termíny přesně" počítá přesné zápisy 16 jmen a anglických výrazů (20 výskytů), "čísla přesně" 6 číselných údajů zapsaných číslicemi jako v referenci.

Latence: samostatný sekvenční běh, enginy se střídají a nic neběží paralelně. Každý z 10 klipů 10-30 s z KVIFF jsem poslal 5x a každý syntetický diktát jednou. U API je to doba jednoho HTTPS požadavku včetně uploadu. U Whisperu je to doba zpracování z `whisper-cli` (celkem minus load modelu, jeden proces na soubor). Odpovídá to Hlasu, který drží model v paměti. Na API nebyl potřeba žádný opakovaný pokus a nepřišla žádná chyba 429, a to ani při 9 souběžných požadavcích na Gemini.

## Výsledky

| Metrika | Whisper turbo | Whisper + slovník | Gemini | Gemini + slovník | Gemini smart | Scribe v3 | Scribe + keyterms | Scribe číslice |
|---|---|---|---|---|---|---|---|---|
| Syntetika WER (21 klipů) | 5.3 % | 4.4 % | 5.3 % | 4.2 % | 6.0 % | 3.0 % | **1.8 %** | 5.5 % |
| Syntetika WER mimo formát čísel | 2.5 % | 1.2 % | 1.8 % | **0.7 %** | 3.2 % | 1.6 % | **0.7 %** | 0.9 % |
| Syntetika CER | 3.0 % | 3.0 % | 3.2 % | 2.7 % | 3.8 % | 2.0 % | **1.7 %** | 3.6 % |
| Syntetika WER bez diakritiky | 5.3 % | 4.4 % | 5.3 % | 4.2 % | 6.0 % | 3.0 % | 1.8 % | 5.5 % |
| Syntetika formát WER (velká písmena + interpunkce) | 7.9 % | 7.1 % | 6.7 % | 4.9 % | 10.7 % | 3.7 % | **2.8 %** | 5.9 % |
| Šum 20 dB WER (5 klipů) | 3.8 % | 3.1 % | 6.9 % | 4.6 % | 9.2 % | 3.8 % | **2.3 %** | 4.6 % |
| Šum 20 dB mimo formát čísel | 2.3 % | **0.0 %** | 2.3 % | **0.0 %** | 6.9 % | 3.1 % | 1.5 % | 1.5 % |
| Kategorie čísla WER | 5.2 % | 5.2 % | 4.1 % | 4.1 % | 4.1 % | 8.2 % | 6.2 % | 4.1 % |
| Kategorie tech termíny WER | 5.9 % | 2.5 % | 7.6 % | 4.2 % | 4.2 % | 4.2 % | **1.7 %** | 4.2 % |
| Kategorie jména WER | 0.8 % | **0.0 %** | 2.5 % | 1.7 % | 6.8 % | **0.0 %** | **0.0 %** | 1.7 % |
| Termíny přesně (z 20) | 14 | 18 | 15 | **19** | 16 | 16 | **19** | 17 |
| Čísla číslicemi přesně (z 6) | 4 | 4 | **6** | **6** | **6** | 3 | 3 | **6** |
| Slovník vložený tam, kde nebyl | 0 | 0 | 0 | 0 | 0 | 0 | 0 (1x na KVIFF) | 0 |
| KVIFF WER (hrubé, relativní) | 31.5 % | 32.2 % | 35.9 % | 34.9 % | 46.5 % | 34.8 % | 35.0 % | 34.7 % |
| **KVIFF (S+D)/N bez vložek** | 13.7 % | 12.5 % | 8.4 % | 8.0 % | 24.2 % | 6.5 % | **6.1 %** | 6.2 % |
| KVIFF záměny / výpadky / vložky | 284 / 113 / 515 | 275 / 88 / 569 | 181 / 61 / 797 | 169 / 62 / 780 | 163 / 537 / 645 | 150 / 39 / 817 | 140 / 36 / 837 | 140 / 38 / 826 |
| KVIFF CER | 23.7 % | 24.4 % | 29.4 % | 28.8 % | 39.3 % | 29.4 % | 29.5 % | 29.0 % |
| KVIFF WER bez diakritiky | 31.1 % | 31.8 % | 35.7 % | 34.7 % | 46.4 % | 34.6 % | 34.9 % | 34.6 % |
| KVIFF počet slov (reference 2 894) | 3 296 | 3 375 | 3 630 | 3 612 | 3 002 | 3 672 | 3 695 | 3 682 |
| KVIFF "AI" (reference 24x) | 23 | 23 | 23 | 24 | 18 | 24 | 24 | 24 |
| Začíná velkým písmenem | 95 % | 95 % | 90 % | 95 % | 95 % | 100 % | 100 % | 95 % |
| Končí . ! ? | 100 % | 100 % | 95 % | 100 % | 95 % | 100 % | 100 % | 100 % |
| Čárky na 100 slov (reference 6.9) | 7.0 | 7.5 | 7.0 | 7.0 | 4.1 | 6.4 | 6.4 | 6.5 |

### Halucinace (sada C)

| Vstup | Whisper | Whisper + slovník | Gemini (všechny 3 režimy) | Scribe (všechny 3 běhy) |
|---|---|---|---|---|
| 6 s diktát + 40 s ticha | diktát + "Titulky vytvořil JohnyX." | diktát + "Titulky vytvořil JohnyX." | jen diktát | jen diktát |
| 8 s digitální ticho | "Titulky vytvořil JohnyX." | "www.hradeckralove.org" | prázdné | prázdné |
| 8 s růžový šum 0.003 | "Titulky vytvořil Jirka Kováč" | "Konec." | prázdné | prázdné |
| **Projde ochranou Hlasu:** 8 s růžový šum 0.05 | "Konec." | "Konec," | prázdné | prázdné |
| **Projde ochranou Hlasu:** diktát, 20 s pauza, týž diktát | druhý diktát zkrácený na "Jítra ráno pošlu nabídku Petrovi." (8 slov chybí) | totéž | oba diktáty celé | oba diktáty celé |

První tři řádky Hlas v praxi neuvidí, protože je zahodí nebo ořízne ještě před enginem. Kdyby prošly, filtr `Hallucinations.filter` chytí obě varianty "Titulky vytvořil ...", ale "www.hradeckralove.org" a "Konec." ne. Poslední dva řádky ochranou projdou: "Konec." z hlasitějšího šumu dostane uživatel do textu a po dlouhé pauze uprostřed diktátu Whisper potichu ztratí začátek druhé části. Gemini (verbatim, slovník, smart) ani Scribe (všechny běhy) v žádné pasti nic nevymysleli ani neztratili. Dvě dodatečné pasti jsem pouštěl jen na Whisper, Gemini verbatim a Scribe v3.

### Latence

| Engine | Diktát 6-16 s: medián / p90 | Klip 10 s: medián / p90 | Klip 30 s: medián / p90 |
|---|---|---|---|
| Whisper lokálně (M5 Pro, zpracování bez loadu) | **331 / 384 ms** | **368 / 417 ms** | 665 / 3 303 ms |
| Gemini, výchozí `store` | 1 888 / 2 286 ms | 2 017 / 2 304 ms | 2 415 / 2 609 ms |
| Gemini, `"store": false` | 534 / 601 ms | 606 / 713 ms | 996 / 1 024 ms |
| Scribe v3 | 834 / 1 159 ms | 1 080 / 1 670 ms | 1 739 / 2 007 ms |

U Whisperu je p90 na 30 s klipech vysoké kvůli jednomu klipu (c01), na kterém pokaždé spadne do temperature fallbacku a trvá 3.1-3.4 s. Na 28s kusech KVIFF se to stalo 4x z 31 (3.4-4.7 s). Gemini se `"store": false` vrátil na všech 21 syntetických diktátech přesně stejný text jako s výchozím nastavením a je asi o 1.3 s rychlejší, nejspíš proto, že nemusí interakci ukládat. V latenčním běhu šel požadavek se `store: false` vždy hned po uloženém. Kontrolní běh s opačným pořadím (8 diktátů) dal totéž: 558 ms proti 1 842 ms.

## Jak to číst

- **Krátký čistý diktát:** tři enginy jsou blízko sebe a většinu rozdílů dělá zápis čísel. Bez formátu čísel vychází Whisper 2.5 %, Gemini 1.8 % a Scribe 1.6 %. Na 189 s audia jde o rozdíl několika slov. Skutečné chyby jsou hlavně v názvech nástrojů (Seedance, Higgsfield, Kling), které bez slovníku nenapíše správně nikdo.
- **Slovník funguje všem třem.** Gemini `custom_vocabulary` zvedne termíny z 15 na 19 z 20, Scribe `keyterms` z 16 na 19 a Whisper prompt ze 14 na 18. Na syntetice žádný engine nevložil termín tam, kde nebyl. Na KVIFF jednou: Scribe s keyterms napsal "ElevenLabs" místo "jedenáct" (ukázka 7). U Gemini se slovník neprojevil na ceně ani na latenci (medián v přesnostním běhu 1.90 s s ním i bez něj). Scribe s keyterms byl o 0.1 s pomalejší.
- **Reálná řeč:** Scribe je nejlepší (6.5 %), Gemini druhý (8.4 %), Whisper výrazně za nimi (13.7 %). Whisper vyhlazuje: vynechává vycpávková slova i celé krátké repliky, přepisuje hovorovou češtinu do spisovné ("s těmi nejnovějšími modelami") a komolí jména. Gemini a Scribe přepisují doslovně a jména mají správně. Gemini občas vynechá repliku, když lidé mluví přes sebe (ukázka 6). Reference pochází z Geminiho, takže pokud je výsledek něčím zkreslený, tak ve prospěch Gemini. Scribe ho přesto porazil.
- **Šum 20 dB:** bez formátu čísel mají Whisper a Gemini stejně (2.3 %), Scribe 3.1 %. Se slovníkem Whisper i Gemini 0 %. Na 5 klipech jde o 1-3 slova, takže rozdíl není významný.
- **Formát:** Gemini píše čísla číslicemi a jednotky zkratkou (`3 500 Kč`, `7 dní`, `50 %`). Pro diktát je to spíš plus, ale někdy přidá formát, který nezazněl: "do zítřka do deseti" zapíše jako "do 10:00". Scribe píše čísla slovy ("sto šedesát pět tisíc korun"), dokud se mu nenastaví `numbers_format=digits` (pak 6/6). Scribe má nejlepší velká písmena a interpunkci (formát WER 3.7 %). Jednou napsal vykání s velkým "Vám", což je v e-mailu správně.
- **Smart režim Gemini** je jiný produkt než přepis: z výčtu udělá odrážky, z "za prvé, za druhé" číslovaný seznam a na spontánní řeči škrtá (na KVIFF 537 vynechaných slov proti referenci, verbatim 61). Pro surový diktát je horší (6.0 % proti 5.3 %). Funkčně se překrývá se Smart textem v Hlasu. Výstup může mít víc řádků.
- **Diakritika nikde není problém.** WER bez diakritiky je skoro stejné jako s ní.

## Ukázky (reference / Whisper / Gemini / Scribe)

**1. Názvy nástrojů bez slovníku a se slovníkem (s06)**
- REF: Ten záběr v Seedance vypadá dobře, ale pohyb kamery je moc rychlý. Zkus to přegenerovat v Klingu ...
- WHISPER: Ten záběr v sídence vypadá dobře ... přegenerovat v klingu ...
- GEMINI: Ten záběr v jídelně vypadá dobře ... přegenerovat v Clingu ...
- SCRIBE: Ten záběr v Seedence vypadá dobře ... přegenerovat v Clingu ...
- Se slovníkem všechny tři: "v Seedance", "v Klingu". Higgsfield (s07) bez slovníku všichni napíší "Hicksfield", se slovníkem všichni správně.

**2. Čísla (s03 a s14)**
- REF: Faktura je na 3 500 korun bez DPH a splatnost je sedm dní. Zálohu ve výši padesáti procent ... / Celkový rozpočet projektu je 165 000 korun, z toho 40 procent ...
- WHISPER: Faktura je na třití pětset korun ... sedm dní ... 50% ... / ... 165 tisíc korun, z toho 40% ...
- GEMINI: Faktura je na 3 500 Kč ... 7 dní ... 50 % ... / ... 165 000 Kč, z toho 40 % ...
- SCRIBE: Faktura je na třicíp pět set korun ... sedm dní ... padesáti procent ... / ... sto šedesát pět tisíc korun, z toho čtyřicet procent ...
- SCRIBE s `numbers_format=digits`: Faktura je na 3 500 korun ... 7 dní ... 50 procent ... / ... 165 000 korun, z toho 40 procent ...

**3. Gemini formátuje víc, než zaznělo (s01)**
- REF: Mrkni na to prosím do zítřka do deseti, ať to stihneme poslat.
- WHISPER: Mrkni na to prosím do zítřka do deseti, ať to stihneme poslat.
- GEMINI: Mrkni na to prosím do zítřka do 10:00, ať to stihneme poslat.
- SCRIBE: Mrkni na to prosím do zítřka do deseti, ať to stihneme poslat.

**4. Smart režim Gemini (s05)**
- REF: Poznámka pro mě: zavolat Darině kvůli smlouvě, zkontrolovat rozpočet na leden a připomenout Tomáši Hubálkovi, že potřebujeme Windows verzi Hlasu.
- GEMINI verbatim: Poznámka pro mě: zavolat Darině kvůli smlouvě, zkontrolovat rozpočet na leden a připomenout Tomáši Hubálkovi, že potřebujeme Windows verzi hlasu.
- GEMINI smart: "Poznámka pro mě:" a pod tím tři odrážky "- Zavolat Darině kvůli smlouvě." / "- Zkontrolovat rozpočet na leden." / "- Připomenout Tomáši Hubálkovi, že potřebujeme Windows verzi hlasu."
- WHISPER: Poznámka pro mě. Zavolat darině kvůli smlouvě, ... Windows verzi hlasu.
- SCRIBE: Poznámka pro mě: zavolat Darině kvůli smlouvě, zkontrolovat rozpočet na leden a připomenout Tomáši Hubálkovi, že potřebujeme Windows verzi hlasu.

**5. Jména na reálné řeči (KVIFF k001)**
- REF: U mikrofonu vítám šéfdramaturgii Českého rozhlasu Annu Vošalíkovou ... Z jehož dílny vzešel Mindfall Protokol.
- WHISPER: U mikrofonu vítám šéf dramaturgini Českého rozhlasu Anovo Šelíkovou ... vítám Gedoana Drapáka, AI videoexperta ... Z jeho ždílny vzešel Mindful Protokoli.
- GEMINI: U mikrofonu vítám šéfdramaturgyni Českého rozhlasu Annu Vošalíkovou ... vítám Gedeona Drapáka, AI video experta ... Z jehož dílny vzešel Might Fall Protokoly,
- SCRIBE: U mikrofonu vítám šéfdramaturgyni Českého rozhlasu Annu Vošalíkovou ... vítám Gedeona Drapáka, AI video experta ... Z jehož dílny vzešel Might Fall Protocoly,
- Gemini i Scribe se slovníkem: "Z jehož dílny vzešel Mindfall Protocol".

**6. Skákání do řeči (KVIFF k023)**
- REF: ... může přečíst tu zprávu příliš ploše. Třeba přijde z večírku zrovna. Přesně tak. A je unavenej. Chci to slyšet z hlasu svých moderátorů ...
- WHISPER: ... Může přečíst jednu zprávu příliš ploše. Třeba přijde z večírku zrovna a je onavenej. Přesně tak, já chci to slyšet, chci to slyšet se svých moderátorů ...
- GEMINI: ... Může přečíst jednu zprávu příliš ploše druhou. Přesně tak. Já chci to slyšet, chci to slyšet v hlase svých moderátorů ...
- SCRIBE: ... Může přečíst jednu zprávu příliš ploše. Třeba přijde z večírku zrovna. Přesně tak. A je unavenej. Já chci to slyšet, chci to slyšet v hlase svých moderátorů ...

Gemini tady vypustil dvě krátké repliky druhého mluvčího. Scribe je má všechny.

**7. Whisper vyhlazuje, slovník u Scribe jednou ujel (KVIFF k028 a k014)**
- REF: Ne, nedá. A má se to říkat? Tam se udělala chyba asi. Myslím si, že ve většině případů by se to mělo říkat. Vnímám teďkon, zvlášť s těma nejnovějšíma modelama ...
- WHISPER: Ne, nedá. A máste to říkat? Takhle, myslím si, že ve většině případů byste to mělo říkat. Vnímám teď, zvlášť s těmi nejnovějšími modelami ...
- GEMINI: Ne, nedá. No, jedinou. ... A má se to říkat? Jo, stop takhle. Myslím si, že Tam jsem udělal chybu asi. ve většině případů by se to jako mělo mělo říkat. ... vnímám teďkon jakoby zvlášť s těma nejnovějšíma jako modelama ...
- SCRIBE: Ne, nedá. No, vidíte. ... A má se to říkat? Jo, stop, takhle. Myslím si, že- Tam jsem udělal chybu asi. Ve většině případů by se to jako mělo, mělo říkat. ... vnímám teďkon jakoby zvlášť s těma nejnovějšíma jako modelama ...
- k014, začátek kusu (konec slova "dva tisíce jedenáct"): SCRIBE "jedenáct. A on s tím byl samozřejmě jako srozuměn." SCRIBE + keyterms: "ElevenLabs. A on s tím byl samozřejmě jako srozuměn."

**8. Ticho a šum bez řeči (sada C)**
- WHISPER: ticho -> "Titulky vytvořil JohnyX.", šum -> "Titulky vytvořil Jirka Kováč", diktát + 40 s ticha -> diktát + "Titulky vytvořil JohnyX."
- WHISPER + slovník: ticho -> "www.hradeckralove.org", šum -> "Konec."
- GEMINI: prázdné, prázdné, jen diktát.
- SCRIBE: prázdné, prázdné, jen diktát.
- Diktát, 20 s pauza, týž diktát (projde ochranou Hlasu). REF: "Dobrý den, tohle je zkouška diktování v češtině. Zítra ráno pošlu nabídku Petrovi." dvakrát. WHISPER: "Dobrý den, tohle je zkouška diktování v češtině. Zítra ráno pošlu nabídku Petrovi. Jítra ráno pošlu nabídku Petrovi." GEMINI a SCRIBE: oba diktáty celé a správně.

## Ceny a data

| Engine | Cena za hodinu audia | Minimum za požadavek | Data |
|---|---|---|---|
| Whisper lokálně (Hlas) | $0 | - | nic neodchází z počítače |
| **Gemini Transcribe 1** | ceník: $1.25 / 1M audio tokenů + $7.50 / 1M výstupních tokenů, Google odhaduje ~$0.19/h. **Naměřeno na češtině: $0.245/h** verbatim, $0.226/h smart | neuvedeno, účtuje se po tokenech (25 audio tokenů za sekundu) | Free tier je zdarma, ale "Used to improve our products: Yes". Placený tier: No. Interactions API ukládá každý požadavek (placený tier 55 dní, free 1 den), dokud se nepošle `"store": false`. |
| Gemini 3.5 Transcribe (předchozí generace) | ~$0.30/h ($0.003/min vstup + $0.002/min výstup podle ceníku) | - | jako výše. Netestováno, Google doporučuje Transcribe 1. |
| **ElevenLabs Scribe v3** | $0.20/h podle API ceníku, stejně na všech plánech (v plánech jsou zahrnuté hodiny, Free 5 h nebo 4.5 h podle FAQ). Keyterms +$0.05/h podle ceníku, tedy $0.25/h celkem. API reference uvádí +20 %, což by bylo $0.24/h. | 20 s jen při více než 100 keyterms | Logy a přepisy se ukládají, `enable_logging=false` (zero retention) jen pro enterprise. |
| Groq whisper-large-v3-turbo (dnešní Hlas Cloud) | $0.04/h | **10 s** | Při průměrném diktátu 9 s je to efektivně ~$0.044/h, u 3s diktátu ~$0.13/h. |
| OpenAI gpt-transcribe | $0.27/h ($0.0045/min) | - | netestováno, bez klíče |

Ceny jsem ověřil 2026-12-11 na oficiálních stránkách: aistudio.google.com/docs/pricing, elevenlabs.io/pricing/api a referenci API, developers.openai.com (model gpt-transcribe). U Groq stránka s ceníkem cenu nenačetla, $0.04/h a minimum 10 s pochází z Groq dokumentace a oznámení.

Proč Gemini vychází dráž než $0.19/h: audio sedí přesně (25 tokenů/s), ale český přepis má v průměru 294 výstupních tokenů za minutu. Google počítá se 175. Výstupní tokeny pak tvoří víc než polovinu ceny ($0.13 z $0.245 za hodinu).

## Doporučení

1. **Je Gemini lepší než Whisper? Ano, s výjimkou rychlosti, ceny a soukromí.** Na reálné řeči dělá o 39 % méně chyb v obsahu (proti referenci, kterou pořídil starší Gemini), píše jména a v žádné z pěti pastí nic nevymyslel ani neztratil (Whisper ve dvou pastích, které projdou ochranou Hlasu, přidal "Konec." a ztratil 8 slov). Na krátkém čistém diktátu je to remíza. Whisper zůstává výchozí lokální engine: je zdarma, offline a s modelem v paměti rychlejší (0.33 s proti 0.53 s).
2. **Je Gemini lepší než Scribe? Ne.** Scribe v3 vyhrál syntetiku i reálnou řeč, má nejlepší formát a se slovníkem dosáhl stejných 19/20 termínů. Bez slovníku je levnější ($0.20/h proti naměřeným $0.245/h), se slovníkem stojí oba stejně (~$0.25/h). Gemini vyhrává jen rychlostí (se `store: false` 0.53 s proti 0.83 s), čísly číslicemi bez nastavování a smart režimem.
3. **BYOK v Hlasu: ano, přidat.** Je to jeden HTTP požadavek, čeština je dobrá, v testu nehalucinoval a slovník Hlasu jde rovnou do `custom_vocabulary`. Implementace:
   - **Vždy posílat `"store": false`.** Je to 3.5x rychlejší (0.53 s proti 1.89 s na krátký diktát) a Google si audio a přepis neuloží na 55 dní.
   - `language_codes: ["cs"]` funguje stejně jako `["cs-CZ"]` (ověřeno na s03). Bez jazyka model jazyk pozná sám, jen čísla píše bez mezery ("3500").
   - Výchozí režim verbatim. Smart nabídnout nanejvýš jako volbu, protože se překrývá se Smart textem a může vrátit víc řádků.
   - U onboardingu klíče upozornit, že **free tier Gemini trénuje na datech**. Pro diktát doporučit placený klíč.
   - V UI ho řadit za Scribe: pro češtinu je Scribe v3 přesnější a stojí stejně nebo míň.
4. **Hlas Cloud na Gemini nepřepínat.** Gemini by stál ~$0.245/h proti efektivním ~$0.044/h u Groq, tedy asi 5.5x víc. Groq Whisper jsem bez klíče neměřil. Je to ale stejný model jako lokální Whisper (bez kvantizace), takže čekám podobnou přesnost i podobné halucinace. Pokud se Groq chová jako lokální Whisper (neověřeno), zbývají po dnešní ochraně Hlasu (špička 0.01 a ořez ticha na konci) dvě díry: hlasitější šum bez řeči a dlouhé pauzy uprostřed diktátu. Obě jdou řešit levněji než změnou backendu: VAD (Silero je ve whisper.cpp) místo prahu na špičku, vystřihnout dlouhé pauzy před odesláním a do filtru přidat "Konec." a odkazy typu "www.*.org". Pokud by Cloud dostal dražší úroveň s lepší kvalitou, vychází pro ni lépe Scribe v3 než Gemini (přesnější za stejnou cenu, bez slovníku levnější). Gemini má smysl jen tehdy, když je potřeba nejnižší latence z cloudu (se `store: false` je nejrychlejší z testovaných API).
5. **Krátký diktát a latence:** pro diktát 6-16 s dává lokální Whisper 0.33 s, Gemini se `store: false` 0.53 s, Scribe 0.83 s a Gemini s výchozím `store` 1.9 s. Rozdíl mezi 0.3 a 0.5 s uživatel skoro nepozná, 1.9 s už ano. Bez `store: false` by Gemini v Hlasu působil pomalu.

## Omezení

- Syntetika je TTS: čistá, plynulá a bez přeřeků. Rozdíly v syntetice jsou v řádu jednotek slov, statisticky nevýznamné.
- KVIFF reference je učesaný přepis od Geminiho, ne doslovný. Platí jen pořadí a rozpad na záměny a výpadky. Hrubé WER zvýhodňuje Whisper, protože vyhlazuje.
- Latence API je z Prahy, v jeden den a večer. Jiné síťové podmínky ji posunou. Lokální Whisper je měřený přes `whisper-cli` na M5 Pro, starší Macy budou pomalejší.
- Groq a OpenAI gpt-transcribe jsem bez klíčů netestoval.
- Nevím, jestli testovací Gemini klíč je na free nebo placeném tieru. API vrací jen `service_tier: standard`.

## Spotřeba tohoto běhu

- ElevenLabs TTS: 2 602 znaků (21 syntetických diktátů).
- ElevenLabs Scribe: asi 99 minut audia (3 přesnostní běhy po 26 min a latenční běh 20 min), podle ceníku zhruba $0.35.
- Gemini Transcribe 1: asi 119 minut audia, při naměřené sazbě zhruba $0.48.

## Reprodukce

Skripty jsou v `docs/benchmarks/gemini-cs/` (bez audia, výstupů a klíčů):

- `references.json`: texty, hlasy a štítky syntetické sady (kopie z `parakeet-cs/`)
- `tts_generate.py`, `prep_audio.py`, `chunk_long.py`: stejné jako v `parakeet-cs/`
- `make_traps.py`: pasti na halucinace z `windows/tests/fixtures/czech-48k.wav`
- `run_engines.py`: všechny enginy a varianty, výsledky jako JSON lines s cache (opakované spuštění doplní jen chybějící soubory, chyba API se nikdy nezapíše jako prázdný přepis), u Gemini ukládá `usage` pro výpočet ceny
- `latency.py`: sekvenční latenční běh (Whisper, Gemini, Gemini `store: false`, Scribe)
- `evaluate_gemini.py`: tabulka výsledků, cena Gemini z tokenů, halucinace, latence
- `show_examples.py`: syntetické klipy a vybrané kusy KVIFF vedle sebe
- `run_all.sh`: celý běh (`run_all.sh BENCH_DIR TRANSCRIPT.txt czech-48k.wav`, mp3 KVIFF musí být předem v `BENCH_DIR/audio/kviff.mp3`)

Venv: Python 3 s `jiwer numpy soundfile`. Klíče `GEMINI_API_KEY` a `ELEVENLABS_API_KEY` se čtou z prostředí a nikam se nevypisují.
