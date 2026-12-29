// Text rules the Worker shares with the apps. The source of truth is the
// macOS Swift code; windows/tools/shared_from_mac.py writes the JSON that
// the Windows/Linux app and this Worker read, and CI fails on drift.
import shared from "../../windows/shared/hlas-shared.json";

export const SMART_TEXT_PROMPT: string = shared.smart_text_prompt;
/** With {language} for the English name of the target language. */
export const TRANSLATION_PROMPT: string = shared.translation_prompt;
export const MEETING_SUMMARY_PROMPT: string = shared.meeting_summary_prompt;

const PATTERNS: string[] = shared.hallucination_patterns;
const RATIO: number = shared.hallucination_ratio;
/** A sentence counts as a credit when stock phrases make up more than half of it. */
const SENTENCE_RATIO = 0.5;

function dominance(text: string): number {
  const lower = text.toLowerCase();
  const total = Math.max(1, [...lower.trim()].length);
  return PATTERNS.filter((p) => lower.includes(p)).reduce((max, p) => Math.max(max, [...p].length / total), 0);
}

/**
 * Whisper invents subtitle credits ("Titulky vytvořil JohnyX.") on silence,
 * also appended to real dictation after a long pause. Returns "" when a
 * credit dominates the text, otherwise drops each sentence that is mostly a
 * credit. Mirrors Hallucinations.filter (Swift) and filter_hallucination
 * (Rust), so app versions without the sentence rule are covered too.
 */
export function filterHallucination(text: string): string {
  if (dominance(text) > RATIO) return "";
  const sentences = text.split(/(?<=[.!?…])\s+/).map((s) => s.trim()).filter(Boolean);
  if (sentences.length < 2) return text;
  const kept = sentences.filter((s) => dominance(s) <= SENTENCE_RATIO);
  return kept.length === sentences.length ? text : kept.join(" ");
}

const PRIMING: string[] = Object.values(shared.priming_prompts as Record<string, string>);

/**
 * Vocabulary terms from the Whisper prompt the apps send: the user's words
 * joined by ", ", on Windows/Linux after a priming sentence. Gemini takes a
 * term list instead of a prompt, so the priming sentence is dropped.
 */
export function vocabularyFromPrompt(prompt: string | null | undefined): string[] {
  let rest = prompt ?? "";
  for (const sentence of PRIMING) rest = rest.split(sentence).join(",");
  const seen = new Set<string>();
  return rest.split(",")
    .map((t) => t.trim())
    .filter((t) => t.length > 0 && t.length <= 60 && t.split(/\s+/).length <= 6)
    .filter((t) => !seen.has(t.toLowerCase()) && seen.add(t.toLowerCase()))
    .slice(0, 1000);
}

/** The 16 kHz mono WAV the apps send starts with "RIFF....WAVE". */
export async function isWav(file: File): Promise<boolean> {
  const head = new Uint8Array(await file.slice(0, 12).arrayBuffer());
  const ascii = (from: number, to: number) => String.fromCharCode(...head.slice(from, to));
  return head.length === 12 && ascii(0, 4) === "RIFF" && ascii(8, 12) === "WAVE";
}
