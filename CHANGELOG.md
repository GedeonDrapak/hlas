# Changelog

## 0.9.0 - 2026-12-29

Mac:

- Live meeting transcript. While a meeting records, the words appear in the floating panel. With Hlas Cloud or your own Gemini or ElevenLabs key they appear as people speak. ElevenLabs (Scribe v3 Live) follows a change of language in the middle of a sentence. With Local Whisper or another key each phrase appears a few seconds after it is spoken. When the audio leaves the Mac, Hlas asks once before the first meeting. A button in the panel hides the text while it keeps running.
- Meeting summary with your own instructions. Write how it should look, rewrite any note with other instructions, and edit the summary, highlights and decisions by hand. It works with Hlas Cloud or your own OpenAI or Groq key.
- The live transcript is saved next to the recording. After a crash, a failed or a cancelled transcription, it becomes the notes.
- History has its own section in Settings and keeps 500 dictations instead of 50. Click one to copy it. A dictation whose transcription failed keeps its audio, so you can try again later. For dictations cancelled with Esc you can choose the same, or have them transcribed.
- When you switch apps while Hlas transcribes, Settings > Text & formatting can paste the text into the app in front or save it only to History. The window with the text stays the default.
- Estimated cost in Settings > Transcription: what cloud transcription, smart text and summaries cost in the last 24 hours, 7 or 30 days, from vendor list prices. Only amounts are counted, never text.
- Optional Dock icon (Settings > General), so Cmd-Tab can switch to Hlas.
- The menu bar icon stays bright green while you dictate, also on a dark wallpaper.
- When Fn is the dictation key and macOS also opens the emoji picker on Fn, Settings > Dictation says how to turn that off.

Thanks to Matěj Krček for all of these.

- Dictate in one language, paste in another. Hold Shift together with the dictation key and Hlas pastes the text in English. Choose from 20 languages in Settings > Text & formatting. History keeps the original. It works with Hlas Cloud or your own OpenAI or Groq key.
- Settings > Transcription lists every service with what it can do and whether its key is saved. Several keys can be saved at once.
- When a feature needs something the current setup does not have, Hlas says what and offers each way: Hlas Cloud, a key of a service that can do it, or Whisper on this Mac.
- The Hlas Cloud trial and purchase are at the top of Settings > Transcription, without choosing it first.

Hlas Cloud server:

- The live transcript uses Gemini Live: 30 hours a year, 2 hours in a trial. After that it goes on phrase by phrase, a few seconds later.
- New routes for the live transcript, translation and summaries. The live transcript and summaries have their own allowances next to dictation and meeting hours.

## 0.8.3 - 2026-12-24

- Buying Hlas Cloud from the app is simpler. After a trial, the key you already have becomes the paid one: pay in the browser, come back and keep dictating. Nothing to paste.
- The checkout page opens in your language. The licence key also comes by e-mail.
- Coming back after the subscription ended keeps your account and your key.
- Settings check the subscription again when you return to Hlas.

## 0.8.2 - 2026-12-23

- ElevenLabs with your own key. Paste it in Settings > Transcription and Scribe v3 writes both your dictation and your meetings, on Mac, Windows and Linux. No Hlas subscription. ElevenLabs charges about $0.20 per hour of audio, a little more when you use Vocabulary.
- A meeting goes to ElevenLabs in one piece, so the transcript names up to 32 speakers from start to end.
- Several preferred languages stay in one request, so you can switch language in the middle of a dictation.
- When it is done, Hlas asks ElevenLabs to delete the transcript from your account's history.
- Settings: the title bar has the same dark colour in every section, and search finds words from their beginning.

## 0.8.1 - 2026-12-22

- Meetings use the microphone chosen in Settings. In 0.8.0 they always used the system default.
- Windows and Linux record meetings too.

## 0.8.0 - 2026-12-22

Mac, new:

- Meetings. Choose Start Meeting in the menu and Hlas records the microphone and, if you want, the computer sound. It never records the screen. You get the transcript with highlights, decisions and suggested tasks, all picked from what was said on your Mac. Play the recording, jump to a sentence, rename speakers, export Markdown.
- Speakers. On your Mac with optional speaker models, or with Hlas Cloud, where Scribe v3 by ElevenLabs transcribes the whole recording at once and tells up to 32 voices apart. A 43-minute recording took 21 seconds in our test.
- An interrupted recording is not lost. If Hlas or the Mac stops in the middle, the next start recovers what was recorded.
- Recordings of any length. The 10-minute limit is gone, for meetings and for audio files you open yourself.
- Control from AI agents. A local MCP server lets Claude Code, Codex and other agents check the status, start a recording or work with your notes. It is on by default, works only inside your Mac, and asks you before a recording starts, before audio is sent and before an agent reads your text for the first time. Turn it off in Settings > General.
- Widgets and Shortcuts actions.
- Hlas speaks Czech and English, following your system. German is a beta you can pick by hand.
- Offline only: one switch keeps all dictation on local Whisper and blocks Smart text.
- Confirm a correction in History and Hlas remembers it. Share a word list with your team. Smart text can follow the style of chat, email or notes.
- First run offers free offline Whisper, a five-day Hlas Cloud trial or your own key.

Mac, better:

- The microphone turns off right after a dictation by default, also for people who update.
- The text can be ready sooner: Hlas Cloud and Gemini can transcribe each phrase when you pause, and the pill shows a preview. The final text is pasted once. This option sends audio before you release the key.
- When a transcription fails, the recording stays in memory for five minutes. Retry it or transcribe it locally.
- Several preferred languages: Hlas picks among them in each dictation. Keep one to pin it. Local Whisper and Groq choose only from your list, and a Groq or OpenAI transcript in a language you do not use is redone in your first one. An update keeps the language you had.
- Smart text goes to review when a dictated number, address or e-mail changes or a negation disappears ("nepůjdu" to "půjdu").
- A damaged or cut-off recording that you open yourself is transcribed as far as it goes.
- The app installs at 20 MB.

Hlas Cloud:

- The trial is five days, 30 minutes a day, no card.
- €35 a year + VAT: dictation without a yearly limit, up to three hours a day, and 30 hours of meetings and audio files a year. Another 25 hours cost €10 + VAT.

## 0.7.0 - 2026-12-11

- Gemini Transcribe 1. Google's newest speech model is a new transcription engine with your own key (Settings > Engine > Gemini) on Mac, Windows and Linux. In our Czech benchmark (docs/benchmarks/gemini-cs.md) it made 39 % fewer content errors than Whisper on real speech, got names and terms right with the vocabulary (sent as custom terms), and invented no text in silence, noise or long pauses. About $0.19 to $0.25 per hour of audio. Use a key from a Google Cloud project with billing: on the free tier Google may use the audio to improve its products. Hlas sends every request with store: false, to disable interaction storage.
- Hlas Cloud transcribes with Gemini Transcribe 1, with Groq as an automatic backup. Nothing to change in the app.
- Hlas for Linux (beta), built by Daniel Lošák: .deb for Ubuntu 22.04+ and Debian 12+, and an AppImage. See the Windows and Linux notes below.
- An hlas://activate link no longer stores a licence or switches dictation to Hlas Cloud on its own. Any web page can open such a link, so Hlas now asks first and shows which licence would replace which. Reported by Daniel Lošák.

## 0.6.2 - 2026-12-08

- Cut a long silent tail off the recording before transcription (0.6 s is kept after the last sound). That silence is where Whisper invents subtitle credits, and Hlas Cloud no longer bills it. Same on Windows and Linux.
- Drop a subtitle credit that Whisper appends to real dictation after a long silence ("... Titulky vytvořil JohnyX."). Each sentence that is mostly a stock phrase is removed; a real mention inside a sentence stays. Same rule on Windows and Linux. Reported by Daniel Lošák.
- The bundled privacy text describes Hlas Cloud and links the full policy at hlas.dev.
- The local model download is shown as 574 MB, as Finder and Explorer count it.
- New hotkey choice: Fn + Control. Hold both to dictate, release either to stop. Pick it in Settings or the welcome tour.
- Quick-tap hands-free mode can be turned off in Settings > Hotkey. Off, a short tap does nothing at all (no microphone, no pill), so Globe still switches the keyboard layout. Thanks to Pavel Beníšek.

## 0.6.1 - 2026-11-16

- Updates come from hlas.dev instead of GitHub (`https://hlas.dev/download/appcast.xml`), so they keep working when GitHub is unreachable.

## 0.6.0 - 2026-11-15

- Hlas Cloud: unlimited dictation and Smart text for EUR 35 a year with a licence key instead of an API key. Settings > Engine > Hlas Cloud shows the licence status, "Get Hlas Cloud" and "Manage subscription". The page after payment opens Hlas through `hlas://activate` and fills in the key.
- Free 7-day Hlas Cloud trial without a card (30 minutes a day), one per install: "Try free for 7 days" in Settings.
- One Hlas Cloud licence works on up to 5 computers. Hlas Cloud requests carry a random install id for that.
- The status pill drops its hairline border and the "Transcript" label while recording. A dotted orb replaces the dot: green while listening, grey while transcribing (thinking-orbs by Jakub Antalik, MIT).

## 0.5.0 - 2026-11-04

- Hlas for macOS and Hlas for Windows now live in one repository and ship in one GitHub release with one version number.
- Automatic updates through Sparkle. Hlas asks once before it starts checking, and Settings and the menu bar have "Check for Updates".
- Remove filler sounds (ehm, eee, hmm, um) locally, in both output modes. On by default, toggle in Settings > Clean-up.
- Spoken line breaks: say "nový řádek" or "nový odstavec" (new line, new paragraph) as a separate phrase. On by default.
- Labs in Settings, for experiments that are off by default. First one: spoken symbols ("zavináč" to @, "podtržítko" to _, "gmail tečka com" to gmail.com).
- Vocabulary words can carry how the engine mishears them. Click a word, add "sídens, sí dens", and Hlas writes Seedance.
- Ctrl+Option+V pastes your last dictation again, also from the menu bar.
- Fix lost dictations: when Whisper's Czech priming prompt turns real speech into a subtitle credit ("Titulky vytvořil..."), Hlas now transcribes the same audio again without any prompt instead of discarding it.
- Free the local model before quitting, so ggml no longer aborts at exit.
- Welcome tour: new "Your text" step explains Transcript vs Smart text and the clean-up switches; steps slide in from the side, backgrounds crossfade, the current-step highlight glides, permission cards animate when granted.
- Shorter menu bar menu: daily actions on top, the tour, updates, diagnostics and legal under Help. "Make smart text" moved into the last-dictation window.
- Fix "Transcribe Audio File" opening its file dialog behind other apps, so the click seemed to do nothing.
- Settings: the engine is now a menu. Five segments needed more than the window's width and pushed the whole page past both edges.
- Credits: "Made by Gedeon Drapák and Edenmakers" with links in Help, About and at the bottom of Settings.
- The recording waveform is drawn every display frame (up to 120 Hz on ProMotion) and scrolls smoothly between level updates.

## 0.4.4 - 2026-10-27

- Add Soniox (stt-async-v5, ~$0.10 per hour) and Fish Audio (transcribe-1-pro, ~$0.36 per hour) as bring-your-own-key transcription engines in Settings and the welcome tour. Soniox gets your vocabulary as context terms; the upload and job are deleted right after transcription.
- Explain an exhausted cloud balance (HTTP 402) instead of a generic error.

## 0.4.3 - 2026-10-27

- Add a hotkey picker in Settings and the welcome tour: Fn / Globe, Right Option, Right Command, Right Control or F13-F19, for keyboards without Fn.
- Cancel dictation when a right-side modifier hotkey is used in a shortcut such as Right Cmd+C.
- Stop F-key hotkeys from leaking autorepeat key presses into the focused app.
- Detect a stale Accessibility entry from an older build in the welcome tour and offer a one-click reset (`tccutil reset Accessibility`) instead of a card that never turns green.

## 0.4.2 - 2026-09-09

- Let Smart text choose structure from intent instead of forcing lists by action count.
- Keep messages, explanations and stories in prose; reserve bullets for real enumerations and numbering for procedures.
- Add live Czech format-selection fixtures covering prose, quoted requests, shopping lists, task assignments and instructions.

## 0.4.1 - 2026-09-09

- Restore automatic paste for editors that expose no Accessibility focused element. Guard only changes of application; Cmd-V uses the actual caret.
- Preserve and restore every clipboard format without rejecting images or payloads over 1 MB.
- Add regression tests for unavailable AX fields, large rich clipboards, and a newer user copy during restoration.

## 0.4.0 - 2026-09-09

- Add Transcript / automatic Smart text, original recovery, and reprocessing from history.
- Serialize microphone lifecycle off the UI thread, throttle metering and adapt microphone cooldown.
- Cancel local inference cooperatively and ignore obsolete sessions; prefetch the local model during speech.
- Fix model idle-unload races and release it under memory pressure.
- Preserve raw transcripts, add exact replacements, optional history and retention; persist history off the main thread.
- Check the original focused input before paste and preserve rich clipboard content through a copy fallback.
- Import audio files and bound recordings to 10 minutes.
- Reduce WAV allocations and add session-level timing metadata and offline/live regression tests.

## 0.3.1 - 2026-08-09

- Keep the recording pill on the Space you are actually on. `.stationary` conflicted with `.canJoinAllSpaces` and could pin the pill to the Space where it was first created; the collection behavior is now re-asserted on every show.
- Stop clipping the pill's drop shadow. The panel was 260x44 around a 40pt capsule, so the shadow survived left and right but was sheared off top and bottom.
- Replace the personal-use Konect demo with the purchased commercial cut. Digits and punctuation are now safe in display text.
- Ship the first public DMG, signed with a stable developer certificate so Accessibility and Microphone grants survive updates.

## 0.3.0 - 2026-08-06

- Add Apple Silicon-only distribution configuration with Hardened Runtime and microphone entitlement.
- Add a notarized DMG release command with signing and Gatekeeper validation.
- Verify local Whisper model downloads by HTTP response, exact size, and SHA-256 before atomically installing them.
- Keep a working local model when a replacement download is invalid or cancelled.
- Turn cloud transcription failures into actionable messages for API keys, rate limits, connectivity, timeouts, and provider outages.
- Add bundled privacy policy, third-party notices, and access to them from Settings and the menu bar.
- Add fast regression tests for WAV encoding, hallucination filtering, cloud errors, and model integrity.
- Add privacy-safe diagnostics export, microphone startup timing, VoiceOver state announcements, Reduce Motion support, and keyboard-accessible controls.

## 0.2.0 - 2026-08-06

- Store API keys in macOS Keychain with automatic migration.
- Prevent stale transcription results and preserve the final audio buffer.
- Add Esc cancellation, searchable History and Launch at Login settings.
- Keep transcript contents out of diagnostics and secure local files.
- Add custom Hlas app and menu bar icons with bundled Satoshi typography.
- Follow the active window across displays and refresh microphone devices live.
- Make Bluetooth audio capture reliable with AVCaptureSession and default to the built-in mic.
- Rebuild the warm capture session immediately after microphone or system audio changes.
