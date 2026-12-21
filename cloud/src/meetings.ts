// Meetings: one long recording to ElevenLabs Scribe, streamed through the
// Worker. Scribe takes hours of audio in one request and labels speakers, so
// a meeting is never cut into blocks whose speakers do not match.

export interface MeetingOptions { seconds: number; language: string; terms: string[] }
export interface Turn { speaker: number; start: number; text: string }
export interface Meeting { text: string; duration: number; language: string; turns: Turn[] }

/** Cloudflare accepts 100 MB per request; 48 kbit/s audio is 21.6 MB an hour. */
export const MAX_MEETING_BYTES = 95 * 1024 * 1024;

/** Client options travel in one header, so vocabulary never lands in a URL log. */
export function meetingOptions(header: string | null, bytes: number, mime: string): MeetingOptions {
  let raw: { seconds?: unknown; language?: unknown; terms?: unknown } = {};
  try { raw = JSON.parse(decodeURIComponent(header ?? "")) ?? {}; } catch { /* defaults */ }
  const declared = Number(raw.seconds);
  return {
    // Never below what the size implies at 256 kbit/s. An app that does not say
    // how long a compressed file is gets a careful guess of 64 kbit/s. The real
    // length from the provider corrects the reservation afterwards.
    seconds: Math.max(1, bytes / 32_000, declared > 0 && Number.isFinite(declared) ? declared
      : /wav|flac|aiff/i.test(mime) ? 0 : bytes / 8_000),
    language: typeof raw.language === "string" && /^[a-z]{2,3}$/.test(raw.language) ? raw.language : "",
    terms: (Array.isArray(raw.terms) ? raw.terms : [])
      .filter((t): t is string => typeof t === "string")
      .map((t) => t.replace(/[<>{}[\]\\]/g, "").trim())
      .filter((t) => t.length > 0 && t.length <= 50 && t.split(/\s+/).length <= 5)
      .slice(0, 100),
  };
}

interface ScribeWord { text: string; type: string; start?: number | null; speaker_id?: string | null }
interface ScribeReply { text?: string; language_code?: string; audio_duration_secs?: number | null; transcription_id?: string | null; words?: ScribeWord[] }

/** Consecutive words of one speaker become a turn. Speakers count from 1 in order of appearance. */
export function meetingFrom(reply: ScribeReply): Meeting {
  const ids = new Map<string, number>();
  const turns: Turn[] = [];
  for (const w of reply.words ?? []) {
    if (w.type === "audio_event") continue;
    if (w.type === "word") {
      const id = w.speaker_id ?? "speaker_0";
      if (!ids.has(id)) ids.set(id, ids.size + 1);
      const speaker = ids.get(id)!;
      const last = turns.at(-1);
      // A long monologue gets a new paragraph after 45 s, between sentences.
      const long = last && (w.start ?? 0) - last.start > 45 && /[.!?]\s*$/.test(last.text);
      if (last?.speaker !== speaker || long) turns.push({ speaker, start: w.start ?? 0, text: "" });
    }
    const current = turns.at(-1);
    if (current) current.text += w.text;
  }
  for (const t of turns) t.text = t.text.trim();
  return {
    text: ids.size > 1 ? turns.map((t) => t.text).join("\n") : (reply.text ?? "").trim(),
    duration: Number(reply.audio_duration_secs) || 0,
    language: reply.language_code ?? "",
    turns: ids.size > 1 ? turns : [],
  };
}

export class ScribeError extends Error {
  constructor(readonly status: number) { super(`scribe ${status}`); }
}

/**
 * Starts the upload and resolves once the recording has been passed on, so
 * the caller can answer while Scribe works. The body is never held in memory.
 */
export async function startScribe(
  opts: { apiKey: string; model: string; base?: string; bytes: number; mime: string; options: MeetingOptions },
  body: ReadableStream<Uint8Array>,
  background: (p: Promise<unknown>) => void,
): Promise<{ result: Promise<Meeting> }> {
  const base = opts.base || "https://api.elevenlabs.io";
  const boundary = `hlas${crypto.randomUUID().replaceAll("-", "")}`;
  const field = (name: string, value: string) => `--${boundary}\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${value}\r\n`;
  const enc = new TextEncoder();
  const head = enc.encode(
    field("model_id", opts.model) + field("diarize", "true") + field("tag_audio_events", "false")
    + (opts.options.language ? field("language_code", opts.options.language) : "")
    + opts.options.terms.map((t) => field("keyterms", t)).join("")
    + `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="meeting"\r\nContent-Type: ${opts.mime}\r\n\r\n`);
  const tail = enc.encode(`\r\n--${boundary}--\r\n`);
  const { readable, writable } = new FixedLengthStream(head.length + opts.bytes + tail.length);
  const pump = (async () => {
    let w = writable.getWriter();
    await w.write(head);
    w.releaseLock();
    await body.pipeTo(writable, { preventClose: true });
    w = writable.getWriter();
    await w.write(tail);
    await w.close();
  })();
  const response = fetch(`${base}/v1/speech-to-text`, {
    method: "POST",
    headers: { "xi-api-key": opts.apiKey, "Content-Type": `multipart/form-data; boundary=${boundary}` },
    body: readable,
  });
  const result = (async () => {
    const res = await response;
    if (!res.ok) { await res.body?.cancel(); throw new ScribeError(res.status); }
    const reply = await res.json<ScribeReply>();
    // ElevenLabs keeps a finished transcript in its history. Remove it.
    if (reply.transcription_id) {
      background(remove(`${base}/v1/speech-to-text/transcripts/${encodeURIComponent(reply.transcription_id)}`, opts.apiKey));
    }
    return meetingFrom(reply);
  })();
  result.catch(() => {});
  // An early refusal (bad key, bad file) ends the wait before the upload does.
  await Promise.race([pump, response.then(() => {}, () => {})]).catch(() => {});
  pump.catch(() => {});
  return { result };
}

async function remove(url: string, apiKey: string): Promise<void> {
  for (const wait of [0, 1000, 5000]) {
    if (wait) await new Promise((r) => setTimeout(r, wait));
    const res = await fetch(url, { method: "DELETE", headers: { "xi-api-key": apiKey } }).catch(() => null);
    if (res && (res.ok || res.status === 404)) return;
  }
  console.error("scribe transcript not deleted");
}
