# Changelog

## 0.9.0 - 2026-12-29

- Same version number as Hlas for Mac. Nothing changes on Windows and Linux in this release.

## 0.8.3 - 2026-12-24

- Buying Hlas Cloud from the app is simpler. After a trial, the key you already have becomes the paid one, so there is nothing to paste. Settings > Hlas Cloud > Check shows the new state.
- The licence key also comes by e-mail.
- Coming back after the subscription ended keeps your account and your key.

## 0.8.2 - 2026-12-23

- ElevenLabs with your own key: Settings > Engine > ElevenLabs. Scribe v3 transcribes dictation, and meetings and audio files in one piece with up to 32 speakers named. On Linux also `hlas --set-key elevenlabs`.
- Hlas checks the key when you save it, for free, and says when it lacks the Speech to Text permission.
- When it is done, Hlas asks ElevenLabs to delete the transcript from your account's history.
- An account without credit gets its own message, for every provider.

## 0.8.1 - 2026-12-22

- Record a meeting: the microphone and, if you want, everything the computer plays. Start, pause and stop it in the tray menu, on Linux also with `hlas --meeting`. Hlas asks first and says where the audio goes when the recording ends.
- The transcript appears as soon as you stop, and one click turns it into Meeting Notes. With Hlas Cloud it names the speakers.
- The recording is saved as it runs. After a crash or a power cut the next start offers to transcribe it. Recordings stay in the Meetings folder until you delete them. An hour takes about 40 MB.
- Unplug a headset during the meeting and Hlas moves to the next microphone. The computer does not go to sleep while it records.
- On Linux the computer sound needs PulseAudio or PipeWire. Without them Hlas records the microphone and says so.

## 0.8.0 - 2026-12-22

Windows and Linux:

- Meeting Notes: transcribe a recording and get highlights, decisions and suggested tasks as a Markdown draft, made on your computer. In the result window, in History and as `hlas --transcribe meeting.m4a --meeting-notes`.
- Recordings of any length. Long files are transcribed in blocks cut at a quiet moment, and silence is skipped. The 10-minute limit is gone. If a long file is stopped or the connection fails, you keep the text that is done.
- With Hlas Cloud, a recording goes to Scribe v3 by ElevenLabs in one piece, and the transcript names the speakers.
- Phrases while speaking: Hlas Cloud and Gemini can transcribe each phrase when you pause, so the text is ready sooner. Off by default, because Esc cannot recall audio already sent.
- When a transcription fails, the recording stays in memory for five minutes. Recover it with local Whisper from the tray or with `hlas --recover`.
- Several preferred languages: Hlas picks among them in each dictation. Keep one to pin it. An update keeps the language you had, including auto-detect. Local Whisper and Groq choose only from your list, and an OpenAI transcript in the wrong alphabet is redone in your first language.
- Optional Whisper Large v3 (1.08 GB). Turbo stays the default.
- Smart text goes to review instead of being pasted when a dictated number, address or e-mail changes or a negation disappears.
- Groq, OpenAI and Gemini keys are checked before saving, and the provider confirms that a new key works. New Gemini keys that start with `AQ.` are accepted.
- Offline only: one switch keeps dictation on local Whisper and blocks Smart text.
- Delete a single entry in History.
- Esc now also stops a dictation that waits for the keychain, before any audio is sent.
- Watch a folder: `hlas --watch <folder>` writes a transcript next to every finished recording, for example from a phone through Syncthing or KDE Connect.

Windows:

- Settings can turn on phrases while speaking and check for updates at launch (off by default).
- A key that Credential Manager cannot read is never overwritten or deleted by Save.
- An upgrade waits for a running dictation instead of closing Hlas. This applies to upgrades from 0.8.0 on; close Hlas 0.7.0 before you install over it silently.
- Far fewer wakeups while Hlas waits in the tray, which saves battery.
- A lost microphone ends the recording, keeps the text and says so.

Linux, by Daniel Lošák:

- Settings, History, the welcome tour and the result window in GTK 4.
- Hold a key to talk on X11, and on Wayland through the GlobalShortcuts portal (KDE Plasma, GNOME 48 and later). Elsewhere the shortcut starts and stops. On GNOME, one click creates it. On X11 you choose the key in Settings.
- The packages use the graphics card through Vulkan and fall back to the processor. On a Radeon RX 9060 XT an 8.7 s dictation took 1.0 s instead of 8.9 s.
- On Wayland the text is shown ready to copy by default, because Wayland does not tell which window is active. Automatic paste can be turned on.
- The desktop ID is now `dev.hlas.Hlas`. Launch at login is carried over.
- An AppImage no longer leaves the activation link in the process list.

## 0.7.0 - 2026-12-11

- Gemini Transcribe 1 as an engine with your own Google key, on Windows and Linux (Settings or the tray menu; on Linux `hlas --set-key gemini`). Vocabulary goes along as custom terms; requests use store: false. Hlas Cloud now transcribes with Gemini Transcribe 1 too, with Groq as backup.
- Hlas for Linux (beta), by Daniel Lošák:
  - `Hlas-linux-x64.deb` (Ubuntu 22.04+, Debian 12+) and `Hlas-linux-x64.AppImage`, attached to every release.
  - Dictation toggled from a desktop shortcut bound to `hlas --toggle` (GNOME on Wayland gives apps no global key hook); `hlas --cancel` and the tray cancel.
  - Paste through the RemoteDesktop portal on Wayland (asked once, then remembered) or XTest on X11; the previous clipboard comes back afterwards and neither the dictation nor the restored text lands in clipboard history.
  - Tray icon (StatusNotifierItem; GNOME needs the AppIndicator extension) with start/stop, language, output mode, engine, model download and launch at login; notifications for state and errors, including a start notice when no tray is shown.
  - Keys in the Secret Service via `hlas --set-key groq|openai|gemini|hlascloud`. An activation link stores a licence only when none is saved and never switches the engine.
  - Data folder, history, config and log are private to the user (0700 and 0600).
- Windows setup tour: switching between Groq, OpenAI and Gemini no longer saves the key from the field under the newly picked provider, which sent a Groq key to OpenAI or Google. Reported by Daniel Lošák.
- An `hlas://activate` link no longer stores a licence or switches dictation to Hlas Cloud on its own: Hlas asks first and shows which licence would replace which. Reported by Daniel Lošák.
- Use the cleaned text, not the original, when a subtitle credit is dropped from the end of a dictation: paste, Smart text, history and `hlas --transcribe`. 0.6.2 detected the credit but still used the original. Fixed by Daniel Lošák.

## 0.6.2 - 2026-12-08

- Drop subtitle credits ("Titulky vytvořil...") that Whisper appends to real dictation after a long silence, and cut a long silent tail off the recording before transcription. Reported by Daniel Lošák.
- New shared app layer (`src/app/`) and platform-neutral hotkey type, the base of the Linux port; a headless Linux CLI (`hlas --transcribe`). No change in behaviour on Windows. Thanks to Daniel Lošák.
- The local model download is shown as 574 MB.

## 0.6.1 - 2026-11-16

- "Check for updates" reads `https://hlas.dev/download/latest.json` instead of the GitHub releases API, and the privacy link opens hlas.dev.

## 0.6.0 - 2026-11-15

- Hlas Cloud on Windows: a fourth engine that dictates through the Hlas Cloud subscription (EUR 35 a year) with a licence key instead of an API key. Smart text goes through Hlas Cloud too when it is the engine.
- New Settings page "Hlas Cloud": licence key, live subscription status, "Get Hlas Cloud" and "Manage subscription" (Stripe customer portal).
- `hlas://activate?key=...` links from the page shown after payment store the licence in Credential Manager and switch to Hlas Cloud, also when Hlas is already running. The installer registers the `hlas:` protocol and the uninstaller removes it with the stored licence.
- Free 7-day Hlas Cloud trial without a card (30 minutes a day): "Try free for 7 days" on the Hlas Cloud page. One trial per install.
- Hlas Cloud requests carry a random install id (`%LOCALAPPDATA%\Hlas\install-id`); one licence works on up to 5 computers.
- The status pill no longer draws a border.
- Clear messages for an unknown licence, an ended trial or subscription, too many computers and the daily fair-use limit.

## 0.5.0 - 2026-11-04

- Hlas for Windows moved into the Hlas repository (`windows/`) and now ships in the same GitHub release as Hlas for macOS, with the same version number. The installer is `Hlas-windows-x64-setup.exe`.
- "Check for updates" reads releases of GedeonDrapak/hlas and only offers a release that has the Windows installer attached.

## 0.2.0 - 2026-10-09

Rebuilt around a platform-independent, unit-tested core (`src/core`) and a
Win32 layer (`src/win`). Feature parity with Hlas for macOS 0.4.2.

### Fixed (broken in 0.1.0)

- **Half of every dictation was lost on 48 kHz microphones.** The recording was
  resampled as a single FFT chunk without flushing the resampler's delay, so
  Whisper received 5 s of silence followed by only the first half of a 10 s
  recording. Most Windows microphones run at 48 kHz.
- **Groq and OpenAI never worked.** `keyring` was built without its
  `windows-native` backend and silently stored API keys in an in-memory mock.
- **The CI-built exe could only run on AVX-512 processors.** whisper.cpp was
  compiled for the GitHub runner's CPU (`GGML_NATIVE`), so it would crash with
  an illegal instruction on most laptops. Builds now target a portable AVX2
  baseline, and older CPUs get a message pointing to Groq instead of a crash.
- **Local transcription aborted at random.** whisper-rs 0.16's safe abort
  callback reads its closure back as the wrong type, so whisper.cpp polled
  garbage and stopped the encoder ("failed to encode"). Hlas now passes its
  cancel flag through the raw callback.
- Recordings between 0.1 and 1 second failed inside whisper.cpp. Audio is now
  prepared like macOS: 0.25 s lead-in (no clipped first word), 1.2 s minimum,
  silent recordings skipped.
- Right Ctrl shortcuts (Ctrl+C with the right hand) started a dictation. A key
  pressed together with the push-to-talk key now cancels silently.
- Launching Hlas twice installed two keyboard hooks and pasted every dictation
  twice. A second launch now opens Settings in the running copy.
- The clipboard restore kept only plain text (images and rich text were lost)
  and ran 60 ms after the paste, before many apps had read it.
- The status pill leaked a GDI brush on every repaint, used the system font,
  ignored display scaling and always sat on the primary monitor.
- The local model stayed in RAM (about 1 GB) for the life of the process.
- The settings window showed API keys in clear text and opened a new copy on
  every click.
- Hlas's own synthetic Ctrl+V was seen by its own keyboard hook.

### Added

- Dark look after the macOS design: near-black surfaces, Eden green, Satoshi,
  Settings with a sidebar, switches, segmented controls and dark dropdowns.
- Hold to talk, or quick-tap to keep listening hands-free; tap again to stop.
  Esc cancels at any point.
- Smart text (same prompt and validation as macOS), exact replacements,
  hallucination filter for subtitle credits, Czech/Slovak/English priming
  prompts, vocabulary.
- History window: search, copy, copy original, reformat with Smart text,
  retention, clear.
- "Your text" window whenever a paste is not possible: you switched apps, the
  target runs as administrator, possible background audio, Smart text failed,
  or an audio file was imported.
- Transcribe audio files (wav, mp3, m4a/aac, flac, ogg; up to 10 minutes).
- Model download verified by size and SHA-256 before it replaces anything;
  idle unload after 3 minutes (configurable); prefetch while you speak; the
  0.1.0 model is moved out of the roaming profile.
- Warm microphone for 10 s after a dictation, microphone choice, rebuild after
  device changes, 10-minute limit, live level meter in the pill.
- Dictations are kept out of Windows clipboard history and cloud clipboard.
- Welcome tour in four steps, with a microphone test, the Windows privacy
  switch check, model download and a try-it box.
- Tray: language, output and engine switching, last result, history, audio
  import, welcome tour, start at sign-in, manual update check, log folder.
- Data moved to `%LOCALAPPDATA%\Hlas` (config migrated automatically); the
  program installs to `%LOCALAPPDATA%\Programs\Hlas`.
- Command line: `--transcribe`, `--download-model`, `--version`.
- CI: core tests on Linux and Windows, shared-rule drift check against the
  macOS sources, real Czech transcription on Windows, screenshots of every
  window, a hotkey-to-Notepad end-to-end run, an experimental Vulkan build and
  optional Azure Artifact Signing.

## 0.1.0 - 2026-08-15

First cut, built in CI but never run on Windows hardware.
