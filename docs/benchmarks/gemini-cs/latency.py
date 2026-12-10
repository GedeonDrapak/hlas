"""Sequential, interleaved latency run: whisper (local), gemini (verbatim, default store and store=false), scribe (v3).
Latency clips (10-30 s from KVIFF) x REPS, plus each synthetic dictation clip (6-16 s) once.
Nothing runs in parallel. API latency = wall time of one HTTPS request incl. upload; a retried request is
recorded with its retry count and left out of the stats. Whisper = CLI total minus model load, one process per file.
Usage: python latency.py OUT.jsonl REPS clips/*.wav -- syn/*.wav"""
import json, sys, time
sys.path.insert(0, __file__.rsplit("/", 1)[0])
import run_engines as R

out, reps = sys.argv[1], int(sys.argv[2])
args = sys.argv[3:]
cut = args.index("--")
clips, syn = args[:cut], args[cut + 1:]
engines = ["whisper", "gemini", "gemini_nostore", "scribe"]
plan = [(f, r) for r in range(reps) for f in clips] + [(f, 0) for f in syn]
with open(out, "a") as fh:
    for f, rep in plan:
        for e in engines:
            try:
                (text, ms, extra), retries = R.with_retry(R.ENGINES[e], f)
                rec = {"engine": e, "file": f, "rep": rep, "dur_s": R.wav_dur(f), "ms": ms, "retries": retries}
            except Exception as ex:
                rec = {"engine": e, "file": f, "rep": rep, "error": str(ex)[:200]}
            fh.write(json.dumps(rec) + "\n"); fh.flush()
            print(e, f.split("/")[-1], rep, rec.get("ms"), flush=True)
            time.sleep(0.3)
