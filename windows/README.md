# Hlas for Windows

**Dictation. Not typing.**

Hold **Right Ctrl**, speak Czech or English, release: the text lands at your
cursor, in any app. No subscription, no account, no telemetry, no cloud unless
you ask for it.

The Windows twin of [Hlas for macOS](https://github.com/GedeonDrapak/hlas).
Native Rust, no Electron, no runtime: one small `.exe` that idles at a few MB
of RAM.

## Install

Download `Hlas-windows-x64-setup.exe` from the
[latest release](https://github.com/GedeonDrapak/hlas/releases). It
installs per user, needs no administrator rights and registers a normal
uninstaller.

Until the installer is code-signed, Windows shows "Windows protected your PC".
Click **More info > Run anyway**. The source of every line is in this repo.

On first launch a short welcome tour checks the microphone, lets you pick the
engine and download the local model, and gives you a box to try it in.

## How it works

- **Hold Right Ctrl**, speak, release: the text is pasted where your cursor is.
- **Quick-tap Right Ctrl** to keep listening hands-free; tap again to stop.
- **Esc** cancels at any time. **Shift** held at the start gives a plain
  transcript even when Smart text is on.
- Right Ctrl shortcuts (Right Ctrl+C and friends) keep working: pressing
  another key with it cancels the dictation silently.
- Switched to another app while it was transcribing? Hlas does not paste into
  the wrong place; it shows the text in a small window with a Copy button.
- Windows has no Fn key for apps to listen to, so the macOS "hold Fn" gesture
  maps to Right Ctrl. Settings offers Right Alt, Right Shift, Scroll Lock,
  Pause and F13 to F16 instead.

## Engines

| Engine | What runs | Cost |
|---|---|---|
| **Local** (default) | whisper.cpp `large-v3-turbo-q5_0` on this PC. Audio never leaves it. One-time 574 MB download, verified by SHA-256. | free |
| **Groq** | `whisper-large-v3-turbo`, your own API key | about $1 to 3 a month |
| **OpenAI** | `gpt-transcribe`, your own API key | about $8 a month at heavy use |
| **Gemini** | Google `gemini-transcribe-1`, your own API key. Strong Czech, your vocabulary goes along as custom terms. Use a key from a Google Cloud project with billing: on the free tier Google may use the audio to improve its products. | about $0.19 per hour of audio, about $6 a month at heavy use |

**Smart text** (optional) reformats the transcript by intent: messages stay
prose, real lists become bullets, procedures become numbered steps. It uses
Groq or OpenAI with the same prompt and safeguards as the macOS app.

## Recordings in the 0.8 preview

Whisper Turbo is the default. Choose Large v3 in Engine settings or use
`--model large-v3` for the full quantized model (1.08 GB). Each model has its
own file and SHA-256. With several preferred languages, local Whisper scores
only those choices after pauses. Upgrading from a primary language and several
favorites enables this behavior. Leave a single preference for fixed dictation.

File imports run in blocks of up to two minutes, with a cut near a pause.
The ten-minute microphone limit still applies to live dictation. Files longer
than that skip Smart text. Manual imports use your selected engine, so a cloud
choice can send multiple requests and consume your quota.

```sh
hlas --download-model --model turbo
hlas --watch "/path/to/recordings" --model turbo
```

The watcher uses only local Whisper. It handles existing and incoming recordings
in that folder. Files must be at least 16 seconds old with a stable size and
modification date. Incomplete files are retried when they change. The watcher creates
`recording.m4a.txt` alongside the original. Existing transcripts are skipped.
A sync client may transfer both files. Use an inbox you control, transfer
complete files with a final rename, and restart the watcher to retry a failure.
The folder needs hard-link support. Stop the process to stop watching.

## Privacy

- Local engine: audio is processed on this PC and discarded.
- Cloud engines and Smart text: audio or text goes straight to the provider
  you chose. API keys are stored in Windows Credential Manager.
- History (last 50 results) stays in `%LOCALAPPDATA%\Hlas` and can be turned
  off or cleared in Settings. Dictations are kept out of Windows clipboard
  history and cloud clipboard.
- The log never contains transcripts or keys. Hlas never connects anywhere on
  its own; "Check for updates" asks GitHub only when you click it.

## Build

On Windows with the Rust toolchain:

```powershell
winget install LLVM.LLVM Kitware.CMake
cargo build --release
```

`target\release\hlas.exe` is the whole app. `installer\hlas.nsi` packages it
with NSIS. CI builds both on every push and attaches them to tagged releases.

The platform-independent core (audio preparation, text rules, history,
config) is tested on any OS:

```bash
cargo test
```

More for contributors and coding agents: [AGENTS.md](AGENTS.md). Current state
and the hardware test plan: [docs/HANDOFF.md](docs/HANDOFF.md).

## Linux (experimental)

For x64 Ubuntu 22.04+ and Debian 12+, download the .deb or AppImage from the
[latest release](https://github.com/GedeonDrapak/hlas/releases). Local inference
requires AVX2, FMA and F16C.

```bash
sudo apt install ./Hlas-linux-x64.deb
hlas
# Or keep the AppImage in a permanent location:
chmod +x Hlas-linux-x64.AppImage
./Hlas-linux-x64.AppImage
```

On X11, hold the key configured as `hotkey_vk` in `config.json` to record,
then release it to transcribe and paste. The key cannot be picked in a window
yet. If you made a `hlas --toggle` shortcut on the same key, remove it on X11.
On Wayland, Hlas requests a hold shortcut via GlobalShortcuts. If your desktop
supports it, choose a key in the portal dialog. Hold and release to dictate
or tap twice for hands-free use. The assigned shortcut appears in Settings.
If unavailable or declined, create a desktop shortcut for `hlas --toggle`
(use the absolute AppImage path when applicable). A shortcut tap then starts
recording, and the next tap stops it. Wayland opens the result for
review by default. Enable automatic pasting in Dictation only if you accept
that switching windows can send the result to the newly focused app.
On GNOME, install and enable
`gnome-shell-extension-appindicator` for the tray. On the first Wayland portal
dialog, enable **Remember This Selection** to remember paste permission.

After a failed dictation, use `hlas --recover` within five minutes to retry
with local Whisper, even without a tray icon. The running process holds the
audio in memory. On X11 press Esc, or run `hlas --cancel` on either desktop.
Cancelling stops the local worker and lets you retry until the original
five-minute deadline. Recovery keeps the original language
and vocabulary and only saves history if enabled both then and now.

Run `hlas --set-key groq` (or `openai`, `gemini` or `hlascloud`), paste the key on stdin,
then press Enter and Ctrl+D. Keys live in Secret Service (GNOME Keyring or
KWallet); run inside your desktop session with the keyring unlocked. Use the
AppImage path in place of `hlas` if applicable.

The AppImage requires system GTK 4.6 or newer, plus ALSA, glibc and the C++
runtime. Ubuntu 22.04+, Debian 12+ and Fedora 36+ provide compatible GTK
packages. If GTK is missing on your desktop, install `libgtk-4-1` on Ubuntu
or Debian, or `gtk4` on Fedora.
If FUSE is unavailable, use `./Hlas-linux-x64.AppImage --appimage-extract`
and run `./squashfs-root/AppRun`. Config and models live in
`${XDG_DATA_HOME:-~/.local/share}/Hlas`. File transcription remains available:
`hlas --transcribe recording.wav --out transcript.txt --engine local --language cs`.

Build from `windows/` with `libasound2-dev libgtk-4-dev libclang-dev cmake` installed:
`cargo build --release --locked`. Package an existing binary without downloads:
`bash packaging/linux/build.sh target/release/hlas dist`. AppImage packaging
requires `APPIMAGETOOL` and `APPIMAGE_RUNTIME` pointing to the pinned files
downloaded by CI and verified by `build.sh`. Pass `HLAS_VULKAN_BINARY`
with a second build compiled using `--features vulkan` for packages that
automatically select the GPU. See [Vulkan instructions](packaging/linux/VULKAN.md).

## License

MIT. whisper.cpp and the Whisper model are MIT licensed by their authors.

## Record a meeting

Choose **Record a meeting** in the tray menu, on Linux also `hlas --meeting`
(the same command stops it). Hlas asks first and names what it records and who
transcribes it. **Pause meeting** and **Stop meeting** are in the same menu.
**Meetings > Include computer sound** decides whether the other side of a call
is recorded. Get everyone's permission.

The FLAC files are in `Meetings` next to `config.json`, in a folder only you
can read. Hlas never deletes a recording with sound in it. On Linux the
computer sound comes through `libpulse-simple` (package `libpulse0`), which
works with PulseAudio and PipeWire.

## Meeting Notes preview

In the Linux desktop app, transcribe an audio file and click **Meeting Notes**
in the result window. The draft uses the current text. In History, select a
recording and click **Meeting Notes** to use the original transcript. Edit
the draft and click **Copy Markdown** before closing it. The draft is not
saved automatically. Automatic speaker labels are not included on Linux.

For a local Markdown file on Linux or Windows, use a fresh output path.

```sh
hlas --transcribe meeting.m4a --engine local --language cs --meeting-notes --out meeting.md
```

With the local model installed this requires no network. The notes select
existing sentences, flag possible decisions and actions, and retain the whole
transcript. Check them against the recording. The text may contain mistakes.
The folder watcher continues to produce plain text.
