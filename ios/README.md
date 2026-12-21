# Hlas pro iPhone

Soukromá vývojová verze. Projekt vygeneruješ v adresáři `ios` příkazem `xcodegen generate`. Otevři `HlasPhone.xcodeproj` a vyber schéma HlasPhone. Pro fyzický iPhone potřebují aplikace i klávesnice stejnou App Group `group.dev.hlas.HlasPhone` a odpovídající podepsané profily. Testy v simulátoru podpis na telefonu neověřují.

## Diktování

- Při prvním spuštění lze rovnou nastavit klávesnici, zvolit přepis nebo přeskočit úvod.
- Lokální režim na iOS 26 a novějším vyhledá odpovídající nainstalovaný jazyk SpeechTranscriberu. Záloha používá výhradně rozpoznávání na zařízení. Při nedostupnosti jazyka zůstává další volba na uživateli. Aplikace sama neaktivuje online službu.
- Vlastní klíč patří do Klíčenky v hlavní aplikaci. Vedle Groq, OpenAI a Gemini lze použít Soniox a Fish Audio. Online režimy podporují preferované jazyky podle možností služby. AI formátování je při prvním spuštění vypnuté. Pro Groq, OpenAI a Hlas Cloud lze zvolit zprávu, e-mail, poznámky nebo automatický styl. Úprava používá stejnou službu jako přepis. K původnímu znění se dostaneš v aplikaci.
- Přidání klávesnice vede přes Nastavení > Obecné > Klávesnice > Klávesnice > Přidat novou klávesnici > Hlas. Plný přístup je potřeba pro spojení s hlavní aplikací při diktování. Běžné psaní funguje i bez něj. Podržením R napíšeš ř, podržením I napíšeš í.
- V Hlasu zapni režim klávesnice. Mikrofon je aktivní nejvýš pět minut i na pozadí. Klávesnice předává povely hlavní aplikaci. Zvuk mezi diktáty se zahazuje. Jednotlivý diktát končí po minutě. Na výsledek, který se nepodaří vložit automaticky, máš v klávesnici nejvýš minutu. Přepnutí pole nebo psaní vyžaduje ruční vložení.
- Klávesnice neodesílá stisknuté klávesy. Pro oddělení diktovaných vět mezerou zkontroluje lokálně znak před kurzorem. Do chráněných polí může iOS vrátit systémovou klávesnici.

## Schůzky

Domluv se s účastníky, otevři Schůzky, zadej složku a klepni na Nahrát do telefonu. Zaznamenává se zvuk mikrofonu v místnosti. Hlas na iPhonu nezachytává interní zvuk jiných aplikací. M4A se ukládá do Application Support/Nahravky. Při povolených Live Activities je vidět čas a akce zastavení. Aplikaci během záznamu neukončuj.

Lokální přepis může začít po zastavení nebo po návratu do aplikace. Během přepisu nech aplikaci otevřenou. Online přepis vyžaduje potvrzení pro celý soubor a může být zpoplatněný. Po přerušení lze uložený soubor zpracovat znovu od začátku. Zápisy jsou samostatné místní soubory v Application Support/Hlas/Meetings. Hlavní body, rozhodnutí a návrhy úkolů vznikají výběrem vět. Před sdílením je zkontroluj. Smazání audia a smazání zápisu jsou dvě oddělené akce.

## Ověření

V izolovaném simulátoru jménem `Hlas Keyboard QA` přidej klávesnici Hlas a zapni jí plný přístup. Spusť testy schématu. Scénáře s příznakem `-HlasSimulatedCapture` používají syntetický výsledek jen v debug sestavení simulátoru. Příznak `-HlasMeetingFixture` přidá ukázková data do dočasného úložiště. Ani jeden není součástí produkční cesty.

Před vydáním ověř na fyzickém iPhonu povolení, český jazyk bez sítě, dva různé editory, odmítnutí plného přístupu, hovor během záznamu, Bluetooth, zamčení na dvě hodiny, zastavení z Live Activity a následné přehrání konce M4A. Ověř také widget na ploše a přidání klávesnice po aktualizaci.
