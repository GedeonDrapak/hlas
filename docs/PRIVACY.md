# Hlas Privacy

The full policy for both apps is at **https://hlas.dev/en/privacy** (Czech: https://hlas.dev/soukromi). The text bundled in the macOS app is [`Resources/Legal/Privacy.txt`](../Resources/Legal/Privacy.txt).

In short:

- **Local mode:** transcription runs on your computer. No account, no telemetry; audio never leaves the computer.
- **Your own API key** (Gemini, ElevenLabs, Groq, OpenAI, Soniox, Fish Audio): audio goes straight to that provider under its terms. The key stays in the system keychain. With a free-tier Gemini key Google may use the audio to improve its products. ElevenLabs may use audio to improve its models unless you turn that off in your account; after each transcription Hlas asks it to delete the transcript from your history.
- **Hlas Cloud:** audio goes through our server on Cloudflare to Google (Gemini Transcribe, paid tier, not used for training), with Groq as a backup; the transcript for Smart text goes to Groq. The Hlas server does not store recordings or transcripts. Long Gemini recordings may use temporary uploads, with a deletion request after processing. After a purchase we e-mail you the licence key once. For the subscription we keep the Stripe customer ID, your e-mail, an encrypted licence key and the seconds of audio per day for fair use.

Mac users can explicitly opt in to a one-time anonymous setup success counter. No dictation content is sent with it. When enabled, phrase transcription sends audio at pauses before release. On failure the latest unfinished audio can be recovered in memory for up to five minutes. Cloud usage reports include aggregate trial and later paid use on the same install.

Meetings and History on the Mac (unreleased): with your own API key, the live meeting transcript sends the meeting audio to that provider in short pieces while you record, after you agree once. Hlas Cloud does not get live audio. A meeting summary sends the transcript and your instructions to your own OpenAI or Groq key, never through Hlas Cloud. The audio of a cancelled or failed dictation stays on the Mac (Application Support/Hlas/Unsent, up to 20 recordings, deleted with History) and is sent only when you choose Transcribe, or after Esc if you turn on automatic transcription. While a meeting records, the live transcript is also written next to the recording (Application Support/Hlas/Recordings, file mode 0600) and deleted once the notes are saved. The cost estimate keeps only amounts per hour and provider (audio seconds, token counts) in Application Support/Hlas/usage.json for 120 days, never text, and sends nothing. `Resources/Legal/Privacy.txt` and the website policy do not describe this yet.

Controller: Eden Makers s.r.o., company ID 24518344, Plzeňská 3352/156, 150 00 Prague, Czech Republic.
