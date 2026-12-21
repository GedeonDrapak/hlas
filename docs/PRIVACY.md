# Hlas Privacy

The full policy for both apps is at **https://hlas.dev/en/privacy** (Czech: https://hlas.dev/soukromi). The text bundled in the macOS app is [`Resources/Legal/Privacy.txt`](../Resources/Legal/Privacy.txt).

In short:

- **Local mode:** transcription runs on your computer. No account, no telemetry; audio never leaves the computer.
- **Your own API key** (Gemini, Groq, OpenAI, Soniox, Fish Audio): audio goes straight to that provider under its terms. The key stays in the system keychain. With a free-tier Gemini key Google may use the audio to improve its products.
- **Hlas Cloud:** audio goes through our server on Cloudflare to Google (Gemini Transcribe, paid tier, not used for training), with Groq as a backup; the transcript for Smart text goes to Groq. The Hlas server does not store recordings or transcripts. Long Gemini recordings may use temporary uploads, with a deletion request after processing. For the subscription we keep the Stripe customer ID, your e-mail, an encrypted licence key and the seconds of audio per day for fair use.

Mac users can explicitly opt in to a one-time anonymous setup success counter. No dictation content is sent with it. When enabled, phrase transcription sends audio at pauses before release. On failure the latest unfinished audio can be recovered in memory for up to five minutes. Cloud usage reports include aggregate trial and later paid use on the same install.

Controller: Eden Makers s.r.o., company ID 24518344, Plzeňská 3352/156, 150 00 Prague, Czech Republic.
