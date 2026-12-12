# Hlas 0.8.0 | Internal release candidate

Mac remains the primary platform. Local Whisper and direct provider keys do not require a Hlas subscription. No changes to the price of Hlas Cloud.

## Desktop

- Mac first launch has three steps. Whisper needs a one-time 574 MB model. An existing license can be entered in the Cloud card. A new trial needs an explicit click. Users can return to the free local mode.
- Mac and the Rust clients support phrase transcription for Gemini and Hlas Cloud. This uses separate Gemini Transcribe 1 requests at quiet boundaries, not a continuous WebSocket stream. Mac shows a provisional tail in the pill. Windows and Linux have the option in the tray. Final insertion happens once. An active upload cannot be recalled by cancelling. A recording without pauses may be processed entirely at release.
- The most recent failed audio stays in memory for up to five minutes. Mac offers replay to the original engine or recovery with an installed local model. Rust offers local recovery. Recovery opens review rather than pasting into a potentially changed target. A second failure replaces the first. Exiting loses the buffer.
- Mac Offline only locks transcription to Whisper and blocks Smart text. On other platforms use Local with Transcript. The Mac Smart text style is selected by bundle ID, without passing the ID or screen contents to the provider. The numeric and link difference check is a heuristic.
- Team pilot on Mac: Settings > Vocabulary > Export words. Share a UTF-8 file with teammates, one term per line. Each person explicitly imports it. No license, transcripts, or replacement rules are exported. No central account management or background sync. The iPhone vocabulary accepts the same lines as pasted text.
- On Linux, PRs 12, 15, 16 and 17 are combined here. GTK 4 settings, AppImage restart, pinned Vulkan action and X11 hold-to-talk. On Wayland configure a shortcut for `hlas --toggle`. Check the packaged AppImage and fallback launch modes on a native desktop before shipping.

## Phone pilot

Generate the iOS project with `cd ios && xcodegen generate`. Run HlasPhone in an iOS 18+ simulator or provision it for a physical device. This is a standalone recorder with a 60-second limit, copy/share, optional Apple on-device speech recognition, Gemini key and Hlas Cloud. It is not a system keyboard. A language unavailable on-device does not trigger a cloud upload. Real-device microphone, interruption handling, locale availability, provisioning and store distribution remain release gates.

## Staging and publication

1. Check pure logic with `swift test`, `python3 windows/tools/shared_from_mac.py . --check`, `cd windows && cargo test --locked` and `cd cloud && npm run typecheck && npm test`. Run Cloud tests in an isolated checkout because the existing harness owns .dev.vars and local Wrangler state.
2. Apply cloud/schema.sql to staging first. The trigger assigns new paid customers 216,000 seconds per billing period. It does not convert an existing customer. Trial expiry remains pinned to creation. Test an existing license, a new five-day trial, expiration, two concurrent final requests, fallback, renewal and plan exhaustion. For later prepaid extensions, extra_seconds is scoped to the current period. There is no live checkout for add-ons.
3. Validate a real paid Gemini request and verify provider counters and cost reports before public rollout. Provider estimates are separate from Smart text. Confirm quota wording and billing terms before activating the new plan. Check the real transition from a five-day trial to paid use. The installer targets api.hlas.dev and will receive the currently deployed policy until the backend changes.
4. Exercise a clean Mac, Windows and Linux installation. Record a 90-second sample with pauses and compare a single final paste to reference text. Repeat with Wi-Fi loss, focus changes, retry, cancellation, BT device change, no model, and a long quiet gap. Confirm no request from Local plus Transcript. Measure first-paste latency from launch rather than inferring it from an API benchmark.
5. The local DMG is a signed internal package. Public release still needs the project's normal notarization, Sparkle signing and distribution flow. The Windows test installer is unsigned. Complete Azure Artifact Signing, test a real signed install and verify updates. Build Linux packages through CI. Do not mix the 0.8 website with the old backend or 0.7 installers.
6. Regenerate the website with `node web/_src/build.mjs` after staging final downloads. Review languages, pricing and privacy. The comparison widget uses benchmark excerpts and never requests a microphone. Publish only after review.
