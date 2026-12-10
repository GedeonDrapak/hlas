"""Print every synthetic clip side by side (reference + each engine) and selected KVIFF chunks.
Usage: python show_examples.py BENCH_DIR [chunk ids...]"""
import json, os, sys
B = sys.argv[1]
refs = {u["id"]: u for u in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "references.json")))["utterances"]}
E = ["whisper", "whisper_vocab", "gemini", "gemini_vocab", "gemini_smart", "scribe", "scribe_vocab", "scribe_digits"]
by = {}
for e in E:
    p = f"{B}/out/{e}.jsonl"
    if os.path.exists(p):
        by[e] = {r["file"].split("/")[-2] + "/" + os.path.basename(r["file"])[:-4]: r.get("text") for r in map(json.loads, open(p))}
for i in sorted(refs):
    print(f"== {i} {refs[i]['tags']}\n  REF            {refs[i]['text']}")
    for e in by:
        print(f"  {e:14s} {by[e].get('syn/' + i)}")
for k in sys.argv[2:]:
    print(f"== kchunks/{k}")
    for e in by:
        print(f"  {e:14s} {by[e].get('kchunks/' + k)}")
