"""Run one speech-to-text engine over a list of wav files and cache results as JSON lines.

Usage: python run_engines.py ENGINE OUT.jsonl [--workers N] [--reps N] file1.wav [...]

Engines:
  whisper         local whisper.cpp (whisper-cli) large-v3-turbo q5_0, settings as in Hlas LocalWhisper.swift
  whisper_vocab   same + vocabulary appended to the priming prompt (as Hlas does)
  gemini          Gemini Transcribe 1, verbatim (default mode), language cs-CZ
  gemini_smart    Gemini Transcribe 1, mode "smart"
  gemini_vocab    Gemini Transcribe 1, verbatim + custom_vocabulary
  gemini_nostore  Gemini Transcribe 1, verbatim, "store": false (no server-side copy of the interaction)
  scribe          ElevenLabs Scribe v3, language ces, tag_audio_events=false
  scribe_vocab    Scribe v3 + keyterms
  scribe_digits   Scribe v3 + numbers_format=digits

Keys come from GEMINI_API_KEY / ELEVENLABS_API_KEY and are never printed.
A file already present in OUT.jsonl (status ok) is skipped, so the script can be re-run after errors.
Each line: {"file", "dur_s", "text", "ms" (wall time per rep, upload included), "status", "usage"?}.
"""
import argparse, base64, json, os, re, subprocess, sys, threading, time, urllib.error, urllib.request, uuid
from concurrent.futures import ThreadPoolExecutor

WHISPER_MODEL = os.path.expanduser("~/Library/Application Support/SpectoFlow/whisper/ggml-large-v3-turbo-q5_0.bin")
PRIMING = "Toto je přesný přepis mluveného projevu se správnou diakritikou, interpunkcí a velkými písmeny."
# One shared user dictionary for every engine (Hlas joins vocabulary with ", " and appends it to the prompt).
VOCAB = ["Seedance", "Higgsfield", "Kling", "Mindfall Protocol", "Edenmakers", "Tomáš Hubálek", "Darina",
         "Ondra", "ElevenLabs", "Google Drive", "pull request", "storyboard", "Hlas", "Gedeon Drapák", "AI"]
GEMINI_URL = "https://generativelanguage.googleapis.com/v1beta/interactions"
SCRIBE_URL = "https://api.elevenlabs.io/v1/speech-to-text"
SCRIBE_MODEL = "scribe_v3"


def wav_dur(path):
    import soundfile as sf
    info = sf.info(path)
    return round(info.frames / info.samplerate, 3)


def run_whisper(path, vocab):
    prompt = PRIMING + (" " + ", ".join(VOCAB) if vocab else "")
    t = time.perf_counter()
    p = subprocess.run(["whisper-cli", "-m", WHISPER_MODEL, "-l", "cs", "--prompt", prompt, "-bs", "5",
                        "-t", "6", "-fa", "-nt", "-f", path], capture_output=True, text=True)
    wall = (time.perf_counter() - t) * 1000
    if p.returncode != 0:
        raise RuntimeError(p.stderr[-300:])
    text = " ".join(l.strip() for l in p.stdout.splitlines() if l.strip())
    err = p.stderr
    load = re.search(r"load time =\s+([\d.]+) ms", err)
    total = re.search(r"total time =\s+([\d.]+) ms", err)
    # inference = whisper total minus model load (CLI-measured, one process per file)
    infer = float(total.group(1)) - float(load.group(1)) if load and total else wall
    return text, round(infer, 1), {"process_wall_ms": round(wall, 1)}


def http(req, timeout=180):
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def run_gemini(path, mode, store=True):
    tc = {"language_codes": ["cs-CZ"]}
    if mode == "smart":
        tc["mode"] = "smart"
    if mode == "vocab":
        tc["custom_vocabulary"] = VOCAB
    b64 = base64.b64encode(open(path, "rb").read()).decode()
    body = {"model": "gemini-transcribe-1", "input": [{"type": "audio", "data": b64, "mime_type": "audio/wav"}],
            "generation_config": {"transcription_config": tc}}
    if not store:
        body["store"] = False  # Interactions API stores every interaction by default (55 days paid, 1 day free)
    req = urllib.request.Request(GEMINI_URL, data=json.dumps(body).encode(),
                                 headers={"x-goog-api-key": os.environ["GEMINI_API_KEY"], "Content-Type": "application/json"})
    t = time.perf_counter()
    d = http(req)
    ms = (time.perf_counter() - t) * 1000
    if d.get("status") != "completed":
        raise RuntimeError("status " + str(d.get("status")))
    text = " ".join(c.get("text", "") for s in d.get("steps", []) for c in s.get("content", []) if c.get("type") == "text").strip()
    return text, round(ms, 1), {"usage": d.get("usage"), "service_tier": d.get("service_tier")}


def run_scribe(path, vocab, digits=False):
    boundary = uuid.uuid4().hex
    fields = [("model_id", SCRIBE_MODEL), ("language_code", "ces"), ("tag_audio_events", "false"),
              ("timestamps_granularity", "none")]
    if vocab:
        fields += [("keyterms", k) for k in VOCAB]
    if digits:
        fields.append(("numbers_format", "digits"))
    parts = []
    for k, v in fields:
        parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n".encode())
    parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\n"
                 f"Content-Type: audio/wav\r\n\r\n".encode() + open(path, "rb").read() + b"\r\n")
    parts.append(f"--{boundary}--\r\n".encode())
    req = urllib.request.Request(SCRIBE_URL, data=b"".join(parts),
                                 headers={"xi-api-key": os.environ["ELEVENLABS_API_KEY"],
                                          "Content-Type": f"multipart/form-data; boundary={boundary}"})
    t = time.perf_counter()
    d = http(req)
    ms = (time.perf_counter() - t) * 1000
    return (d.get("text") or "").strip(), round(ms, 1), {"language_code": d.get("language_code")}


ENGINES = {
    "whisper": lambda p: run_whisper(p, False),
    "whisper_vocab": lambda p: run_whisper(p, True),
    "gemini": lambda p: run_gemini(p, "verbatim"),
    "gemini_smart": lambda p: run_gemini(p, "smart"),
    "gemini_nostore": lambda p: run_gemini(p, "verbatim", store=False),
    "gemini_vocab": lambda p: run_gemini(p, "vocab"),
    "scribe": lambda p: run_scribe(p, False),
    "scribe_vocab": lambda p: run_scribe(p, True),
    "scribe_digits": lambda p: run_scribe(p, False, digits=True),
}


def with_retry(fn, path, tries=6):
    """Retry 429/5xx/network errors with backoff. Retried attempts are not counted in latency."""
    last = None
    for i in range(tries):
        try:
            return fn(path), i
        except urllib.error.HTTPError as e:
            last = f"HTTP {e.code}: {e.read()[:200]!r}"
            if e.code not in (408, 429, 500, 502, 503, 504):
                break
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            last = repr(e)
        time.sleep(min(60, 2 ** i * 2))
    raise RuntimeError(last)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("engine"); ap.add_argument("out"); ap.add_argument("files", nargs="+")
    ap.add_argument("--workers", type=int, default=1); ap.add_argument("--reps", type=int, default=1)
    a = ap.parse_args()
    fn = ENGINES[a.engine]
    done = set()
    if os.path.exists(a.out):
        for l in open(a.out):
            r = json.loads(l)
            if r.get("status") == "ok":
                done.add(r["file"])
    lock = threading.Lock()

    def job(path):
        if path in done:
            return
        rec = {"file": path, "dur_s": wav_dur(path), "engine": a.engine, "ms": [], "retries": 0}
        try:
            for _ in range(a.reps):
                (text, ms, extra), retries = with_retry(fn, path)
                rec["ms"].append(ms); rec["retries"] += retries
                rec.update(extra); rec["text"] = text
            rec["status"] = "ok"
        except Exception as e:  # recorded as an error, never as an empty transcript
            rec["status"] = "error"; rec["error"] = str(e)[:300]
        with lock:
            with open(a.out, "a") as f:
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")
            print(a.engine, rec["status"], os.path.basename(path), rec.get("ms"), (rec.get("text") or rec.get("error", ""))[:70], flush=True)

    if a.workers > 1:
        with ThreadPoolExecutor(a.workers) as ex:
            list(ex.map(job, a.files))
    else:
        for p in a.files:
            job(p)


if __name__ == "__main__":
    main()
