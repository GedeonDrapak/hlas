# Hlas 0.8.0

Released 22 December 2026. What changed: [CHANGELOG.md](../CHANGELOG.md) for Mac and Hlas Cloud, [windows/CHANGELOG.md](../windows/CHANGELOG.md) for Windows and Linux.

## Features by platform

| | Mac | Windows | Linux |
|---|---|---|---|
| Dictation into the cursor | yes | yes | yes, on Wayland ready to copy |
| Local Whisper on the graphics card | Metal | processor by default, separate GPU build | Vulkan, falls back to the processor |
| Transcribe files of any length | yes | yes | yes |
| Meeting notes from a file | yes | yes | yes |
| Record a meeting, play it back | yes | no | no |
| Speakers | on the Mac or Hlas Cloud | Hlas Cloud | Hlas Cloud |
| Phrases while speaking | yes | yes | yes |
| Offline only | yes | yes | yes |
| Smart text style by app | yes | no | no |
| MCP control for AI agents | yes | no | no |

## Hlas Cloud

- Dictation goes to Gemini Transcribe 1 with Groq as backup. Meetings and files go to ElevenLabs Scribe v3 through `POST /v1/meetings`. The Worker deletes the transcript at ElevenLabs after it returns it.
- Limits live in `cloud/wrangler.jsonc`: `TRIAL_DAYS`, `MEETING_HOURS`, `PACK_HOURS`, `PACK_CENTS`.
- An app that reaches a server without the meeting route falls back to transcription in blocks.

## Phone pilot

The iOS and Android projects are standalone recorders for testing. They are not in a store and not part of this release.
