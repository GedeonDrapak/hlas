"""English vocabulary check for Gemini Transcribe 1: 12 synthetic dictations, 20 names and terms.
The sentences, the vocabulary and the 20 checked terms were fixed before the first run.
Reads GEMINI_API_KEY from the environment (never printed). Audio goes to OUT_DIR, results to stdout.
Usage: python3 run.py OUT_DIR > results.json
"""
import base64, json, os, statistics, sys, time, urllib.error, urllib.request, wave
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
R = json.load(open(os.path.join(HERE, "references.json")))
OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
API = "https://generativelanguage.googleapis.com/v1beta/"


def post(path, body):
    req = urllib.request.Request(API + path, data=json.dumps(body).encode(),
                                 headers={"x-goog-api-key": os.environ["GEMINI_API_KEY"], "Content-Type": "application/json"})
    for i in range(5):
        t = time.perf_counter()
        try:
            d = json.load(urllib.request.urlopen(req, timeout=120))
            return d, (time.perf_counter() - t) * 1000, i
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or i == 4:
                raise RuntimeError(f"HTTP {e.code}: {e.read()[:300]!r}")
            time.sleep(4 * (i + 1))


def tts(iu):
    i, u = iu
    f = os.path.join(OUT, u["id"] + ".wav")
    if not os.path.exists(f):
        d, _, _ = post(f"models/{R['tts_model']}:generateContent", {
            "contents": [{"parts": [{"text": u["text"]}]}],
            "generationConfig": {"responseModalities": ["AUDIO"], "speechConfig": {"voiceConfig": {
                "prebuiltVoiceConfig": {"voiceName": R["voices"][i % len(R["voices"])]}}}}})
        pcm = base64.b64decode(d["candidates"][0]["content"]["parts"][0]["inlineData"]["data"])
        with wave.open(f, "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(24000); w.writeframes(pcm)
    with wave.open(f) as w:
        return f, round(w.getnframes() / w.getframerate(), 1)


def transcribe(f, vocab):
    tc = {"language_codes": ["en-US"]}
    if vocab:
        tc["custom_vocabulary"] = R["vocabulary"]
    d, ms, retries = post("interactions", {
        "model": "gemini-transcribe-1", "store": False,
        "input": [{"type": "audio", "data": base64.b64encode(open(f, "rb").read()).decode(), "mime_type": "audio/wav"}],
        "generation_config": {"transcription_config": tc}})
    text = " ".join(c.get("text", "") for s in d.get("steps", []) for c in s.get("content", []) if c.get("type") == "text").strip()
    return text, round(ms), retries


with ThreadPoolExecutor(4) as ex:
    clips = list(ex.map(tts, enumerate(R["utterances"])))
rows, lat = [], []
for u, (f, dur) in zip(R["utterances"], clips):  # one request at a time, so the latency is honest
    row = {"id": u["id"], "dur_s": dur}
    for name, vocab in (("plain", False), ("vocab", True)):
        text, ms, retries = transcribe(f, vocab)
        row[name] = {"text": text, "ms": ms, "retries": retries, "missed": [t for t in u["terms"] if t not in text]}
        if not vocab and not retries:
            lat.append(ms)
    rows.append(row)
total = sum(len(u["terms"]) for u in R["utterances"])
print(json.dumps({
    "terms": total,
    "correct_plain": total - sum(len(r["plain"]["missed"]) for r in rows),
    "correct_vocab": total - sum(len(r["vocab"]["missed"]) for r in rows),
    "median_ms_plain": statistics.median(lat), "rows": rows}, ensure_ascii=False, indent=1))
