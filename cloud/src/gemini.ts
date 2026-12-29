// Gemini Transcribe 1 (Google) as the Hlas Cloud transcription backend.
// Interactions API with an API key; audio inline up to INLINE_MAX bytes,
// larger recordings through the Files API (uploaded, used once, deleted).

const BASE = "https://generativelanguage.googleapis.com";
/** Requests are capped at 20 MB and base64 grows the audio by a third. */
const INLINE_MAX = 14_000_000;

export interface GeminiOptions {
  apiKey: string;
  model: string;
  base?: string;
  language?: string;
  vocabulary: string[];
  /** Override of INLINE_MAX, for tests. */
  inlineMax?: number;
  onDeleteFailure?: () => Promise<void>;
}

export class GeminiError extends Error {
  readonly status: number;
  /** Tokens Google billed although there is no usable answer. */
  readonly tokens: number;
  /** The answer hit the output limit. */
  readonly cut: boolean;
  constructor(status: number, message: string, tokens = 0, cut = false) {
    super(message);
    this.status = status;
    this.tokens = tokens;
    this.cut = cut;
  }
}

function base64(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  }
  return btoa(binary);
}

async function upload(o: GeminiOptions, bytes: Uint8Array, remember: (name: string) => void): Promise<{ name: string; uri: string }> {
  const base = o.base || BASE;
  const res = await fetch(`${base}/upload/v1beta/files`, {
    method: "POST", signal: AbortSignal.timeout(30000),
    headers: { "x-goog-api-key": o.apiKey, "Content-Type": "audio/wav", "X-Goog-Upload-Protocol": "raw" },
    body: bytes,
  });
  if (!res.ok) throw new GeminiError(res.status, `upload ${res.status}: ${(await res.text()).slice(0, 200)}`);
  let file = (await res.json<{ file: { name: string; uri: string; state?: string } }>()).file;
  const name = file.name;
  remember(name);
  for (let i = 0; file.state === "PROCESSING" && i < 60; i++) {
    await new Promise((r) => setTimeout(r, 500));
    const poll = await fetch(`${base}/v1beta/${name}`, { signal: AbortSignal.timeout(5000), headers: { "x-goog-api-key": o.apiKey } });
    if (!poll.ok) throw new GeminiError(poll.status, `file state ${poll.status}`);
    file = await poll.json();
  }
  if (file.state && file.state !== "ACTIVE") throw new GeminiError(502, `file state ${file.state}`);
  return file;
}

/** Transcribes 16 kHz mono WAV. Returns the text ("" for silence). */
export async function geminiTranscribe(o: GeminiOptions, wav: Uint8Array, cleanup: (p: Promise<unknown>) => void): Promise<string> {
  const base = o.base || BASE;
  let audio: Record<string, string>;
  let uploaded = "";
  try {
    if (wav.length <= (o.inlineMax || INLINE_MAX)) {
      audio = { type: "audio", data: base64(wav), mime_type: "audio/wav" };
    } else {
      const file = await upload(o, wav, name => { uploaded = name; });
      audio = { type: "audio", uri: file.uri, mime_type: "audio/wav" };
    }
    const config: Record<string, unknown> = {};
    if (o.language) config.language_codes = [o.language];
    if (o.vocabulary.length) config.custom_vocabulary = o.vocabulary;
    const res = await fetch(`${base}/v1beta/interactions`, {
      signal: AbortSignal.timeout(wav.length < 1_000_000 ? 8000 : 60000),
      method: "POST",
      headers: { "x-goog-api-key": o.apiKey, "Content-Type": "application/json" },
      // store: false keeps Google from storing the interaction (55 days by
      // default on paid keys) and answers about 3.5 times faster.
      body: JSON.stringify({ model: o.model, input: [audio], store: false, generation_config: { transcription_config: config } }),
    });
    if (!res.ok) throw new GeminiError(res.status, `interactions ${res.status}: ${(await res.text()).slice(0, 200)}`);
    const out = await res.json<{ steps?: { content?: { type?: string; text?: string }[] }[] }>();
    return (out.steps ?? [])
      .flatMap((s) => s.content ?? [])
      .filter((c) => c.type === "text" && typeof c.text === "string")
      .map((c) => c.text!.trim())
      .filter(Boolean)
      .join(" ");
  } finally {
    if (uploaded) {
      const name = uploaded;
      cleanup((async () => {
        for (let attempt = 0; attempt < 3; attempt++) {
          const res = await fetch(`${base}/v1beta/${name}`, {
            method: "DELETE", signal: AbortSignal.timeout(4000), headers: { "x-goog-api-key": o.apiKey }
          }).catch(() => null);
          if (res?.ok || res?.status === 404) return;
          if (attempt < 2) await new Promise(resolve => setTimeout(resolve, 250 * (attempt + 1)));
        }
        console.error("Gemini temporary file cleanup failed after 3 attempts");
        await o.onDeleteFailure?.();
      })());
    }
  }
}

/** One text answer. Throws unless the model finished it. */
export async function geminiWrite(o: { apiKey: string; model: string; base?: string; system: string; text: string; maxTokens: number;
  thinking?: "minimal" | "low"; timeout?: number }):
  Promise<{ text: string; tokens: number }> {
  const res = await fetch(`${o.base || BASE}/v1beta/interactions`, {
    signal: AbortSignal.timeout(o.timeout ?? 75_000),
    method: "POST",
    headers: { "x-goog-api-key": o.apiKey, "Content-Type": "application/json" },
    body: JSON.stringify({
      model: o.model, input: o.text, system_instruction: o.system, store: false,
      generation_config: { thinking_level: o.thinking ?? "low", max_output_tokens: o.maxTokens },
    }),
  });
  if (!res.ok) throw new GeminiError(res.status, `interactions ${res.status}`);
  const out = await res.json<{ status?: string; usage?: { total_tokens?: number }; steps?: { type?: string; content?: { type?: string; text?: string }[] }[] }>();
  const tokens = Number(out.usage?.total_tokens) || 0;
  if (out.status && out.status !== "completed") throw new GeminiError(502, `interaction ${out.status}`, tokens, out.status === "incomplete");
  const text = (out.steps ?? [])
    .filter((s) => !s.type || s.type === "model_output")
    .flatMap((s) => s.content ?? [])
    .filter((c) => c.type === "text" && typeof c.text === "string")
    .map((c) => c.text!)
    .join("").trim();
  if (!text) throw new GeminiError(502, "empty answer", tokens);
  return { text, tokens };
}

/** What a live transcription session may do. The token is locked to it, so it opens nothing else. */
export function liveSetup(model: string, languages: string[], vocabulary: string[]) {
  return {
    model: `models/${model}`,
    generationConfig: { responseModalities: ["TEXT"] },
    inputAudioTranscription: { languageCodes: languages, ...(vocabulary.length ? { customVocabulary: vocabulary } : {}) },
  };
}

/** A token for one live session that ends after `seconds`. The app connects to Google with it directly. */
export async function geminiLiveToken(o: { apiKey: string; base?: string; seconds: number; setup: ReturnType<typeof liveSetup> }): Promise<string> {
  const at = (s: number) => new Date(Date.now() + s * 1000).toISOString();
  const res = await fetch(`${o.base || BASE}/v1beta/auth_tokens`, {
    method: "POST", signal: AbortSignal.timeout(8000),
    headers: { "x-goog-api-key": o.apiKey, "Content-Type": "application/json" },
    body: JSON.stringify({ uses: 1, expireTime: at(o.seconds), newSessionExpireTime: at(60), bidiGenerateContentSetup: o.setup }),
  });
  if (!res.ok) throw new GeminiError(res.status, `auth_tokens ${res.status}: ${(await res.text()).slice(0, 200)}`);
  const { name } = await res.json<{ name?: string }>();
  if (!name) throw new GeminiError(502, "no token");
  return name;
}
