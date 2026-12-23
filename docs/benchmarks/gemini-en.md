# Gemini Transcribe 1 in English: names and terms with and without a vocabulary

Measured 23 December 2026. Question: how much does a personal vocabulary help with names and jargon in English dictation? These are the numbers shown on hlas.dev/en.

| | Without vocabulary | With vocabulary |
|---|---|---|
| Names and terms spelled exactly | 15/20 | 19/20 |
| Median response of the API | 654 ms | 685 ms |

## Method

- 12 synthetic English dictations, 5.0-8.5 s, generated with `gemini-3.8-flash-tts` in 4 voices. The sentences, the 20-item vocabulary and the 20 checked terms were fixed before the first run, and the set ran once.
- Engine: `gemini-transcribe-1`, verbatim mode, language `en-US`, `"store": false`. The vocabulary goes into `custom_vocabulary`, the same field Hlas uses.
- A term counts only when it is spelled exactly, including capitals. "Claude code" instead of "Claude Code" is a miss.
- Requests ran one at a time. Response is the wall time of one HTTPS request including the upload, from Prague. Times in the app vary.

## What went wrong

| Clip | Spoken | Without vocabulary | With vocabulary |
|---|---|---|---|
| e01 | Seedance | sea dance | Seedance |
| e02 | Higgsfield | Kingsfield | Higgsfield |
| e04 | Siobhan | Shivan | Siobhan |
| e08 | Claude Code | Claude code | Claude Code |
| e12 | Hlas | H-Was | Hwash |

## Limits

Synthetic speech is clean and has no hesitations, the set is small, and every checked term was in the vocabulary. The result shows what the vocabulary fixes, not the overall accuracy in English. The Czech benchmark with real speech and other engines is in [gemini-cs.md](gemini-cs.md).

## Files

- `gemini-en/references.json`: sentences, vocabulary and checked terms
- `gemini-en/run.py`: speech, transcription and scoring in one script
- `gemini-en/results.json`: every output and response time
