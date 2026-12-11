"""Score the Gemini / Whisper / Scribe benchmark. Usage: python evaluate_gemini.py BENCH_DIR
Reads BENCH_DIR/out/<engine>.jsonl (from run_engines.py), out/latency.jsonl (from latency.py),
audio/kviff_ref.txt (from prep_audio.py) and references.json next to this script.
Writes out/results.json and prints Markdown tables.

Normalisation for WER/CER: NFC, no-break and thin spaces -> space, lowercase, '%' -> 'procent',
punctuation -> space, whitespace collapsed, then digit groups joined ('3 500' -> '3500').
'bez diakritiky' also strips combining marks. 'formát WER' keeps case and punctuation as tokens."""
import json, os, re, statistics, sys, unicodedata
import jiwer

B = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
ENGINES = ["whisper", "whisper_vocab", "gemini", "gemini_vocab", "gemini_smart", "scribe", "scribe_vocab", "scribe_digits"]
refs = json.load(open(os.path.join(HERE, "references.json")))
REF = {u["id"]: u for u in refs["utterances"]}
SYN = sorted(REF)
NOISY = refs["noisy_copies"]
VOCAB = ["Seedance", "Higgsfield", "Kling", "Mindfall Protocol", "Edenmakers", "Tomáš Hubálek", "Darina",
         "Ondra", "ElevenLabs", "Google Drive", "pull request", "storyboard", "Hlas", "Gedeon Drapák", "AI"]
# Exact spellings checked on the synthetic set: (label, regex, clip ids that contain it once)
TERMS = [("Seedance", r"\bSeedance\b", ["s06"]), ("Higgsfield", r"\bHiggsfield\b", ["s07"]),
         ("Klingu", r"\bKlingu\b", ["s06"]), ("ElevenLabs", r"\bElevenLabs\b", ["s18"]),
         ("Mindfall Protocol", r"\bMindfall Protocol\b", ["s19"]), ("Hubálkovi / Hubálek", r"\bHubál(?:kovi|ek)\b", ["s05", "s16"]),
         ("Darině / Darina", r"\bDarin[aě]\b", ["s05", "s09"]), ("Ondro / Ondra", r"\bOndr[oa]\b", ["s01", "s16"]),
         ("Google Drive", r"\bGoogle Drive\b", ["s01"]), ("pull request", r"\bpull request\b", ["s13"]),
         ("Windows", r"\bWindows\b", ["s05", "s16"]), ("storyboard", r"\bstoryboard\b", ["s10"]),
         ("deadline", r"\b[Dd]eadline\b", ["s10"]), ("branch", r"\bbranch\b", ["s13"]),
         ("mergnu", r"\bmergnu\b", ["s13"]), ("Pushni", r"\b[Pp]ushni\b", ["s13"])]
NUMS = [("14. listopadu", r"\b14\. listopadu\b", "s02"), ("3 500", r"\b3[  ]?500\b", "s03"),
        ("14:30", r"\b14[:.]30\b", "s09"), ("165 000", r"\b165[  ]?000\b", "s14"),
        ("40 procent / 40 %", r"\b40(?:[  ]?%| procent)", "s14"), ("4. listopadu 2026", r"\b4\. listopadu 2026\b", "s15")]


def norm(s, strip_dia=False):
    s = unicodedata.normalize("NFC", s)
    s = re.sub(r"[   ]", " ", s).lower().replace("%", " procent ")
    s = re.sub(r"[^\w\s]", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    prev = None
    while prev != s:
        prev, s = s, re.sub(r"(?<=\d) (?=\d{3}\b)", "", s)
    if strip_dia:
        s = "".join(c for c in unicodedata.normalize("NFD", s) if not unicodedata.combining(c))
    return s


def fmt_tokens(s):
    s = unicodedata.normalize("NFC", re.sub(r"[   ]", " ", s.strip()))
    s = re.sub(r"([.,!?:;])", r" \1 ", s)
    return re.sub(r"\s+", " ", s).strip()


def scores(r, h):
    rn, hn = [norm(x) for x in r], [norm(x) for x in h]
    o = jiwer.process_words(rn, hn)
    return {"wer": o.wer, "cer": jiwer.cer(rn, hn), "wer_nodia": jiwer.wer([norm(x, True) for x in r], [norm(x, True) for x in h]),
            "S": o.substitutions, "D": o.deletions, "I": o.insertions, "ref_words": sum(len(x.split()) for x in rn)}


NUMWORDS = set("""jeden jedna jedno dva dvě tři čtyři pět šest sedm osm devět deset jedenáct dvanáct třináct čtrnáct
patnáct šestnáct sedmnáct osmnáct devatenáct dvacet třicet čtyřicet padesát šedesát sedmdesát osmdesát devadesát sto sta
set stě tisíc tisíce deseti devátou osmou padesáti čtyřiceti třiceti kč korun koruna procent procenta tisíc""".split())


def is_num(tok):
    return any(c.isdigit() for c in tok) or tok in NUMWORDS


def lex_errors(refs_, hyps_):
    """Word errors that do not involve a number token on either side (digits vs words is a format choice)."""
    o = jiwer.process_words([norm(x) for x in refs_], [norm(x) or "∅" for x in hyps_])
    err = 0
    for k, al in enumerate(o.alignments):
        rw, hw = o.references[k], o.hypotheses[k]
        for c in al:
            if c.type == "equal":
                continue
            toks = rw[c.ref_start_idx:c.ref_end_idx] + hw[c.hyp_start_idx:c.hyp_end_idx]
            if all(is_num(t) for t in toks):
                continue
            err += max(c.ref_end_idx - c.ref_start_idx, c.hyp_end_idx - c.hyp_start_idx)
    return err / sum(len(r) for r in o.references)


def key(path):
    return path.split("/")[-2] + "/" + os.path.basename(path)[:-4]


kref = open(f"{B}/audio/kviff_ref.txt", encoding="utf-8").read().strip()
res, outs, errors = {}, {}, {}
for e in ENGINES:
    p = f"{B}/out/{e}.jsonl"
    if not os.path.exists(p):
        continue
    by, recs = {}, {}
    for l in open(p):
        r = json.loads(l)
        if r.get("status") == "ok":
            by[key(r["file"])] = r["text"]; recs[key(r["file"])] = r
    errs = sorted({key(json.loads(l)["file"]) for l in open(p) if json.loads(l).get("status") != "ok"} - set(by))
    errors[e] = errs
    outs[e] = by
    R = {}
    R["syn"] = scores([REF[i]["text"] for i in SYN], [by.get(f"syn/{i}", "") for i in SYN])
    R["syn_fmt_wer"] = jiwer.wer([fmt_tokens(REF[i]["text"]) for i in SYN], [fmt_tokens(by.get(f"syn/{i}", "")) or "∅" for i in SYN])
    R["syn_lex_wer"] = lex_errors([REF[i]["text"] for i in SYN], [by.get(f"syn/{i}", "") for i in SYN])
    R["noisy_lex_wer"] = lex_errors([REF[i]["text"] for i in NOISY], [by.get(f"noisy/{i}_n20", "") for i in NOISY])
    R["noisy"] = scores([REF[i]["text"] for i in NOISY], [by.get(f"noisy/{i}_n20", "") for i in NOISY])
    R["noisy_clean_same5"] = scores([REF[i]["text"] for i in NOISY], [by.get(f"syn/{i}", "") for i in NOISY])
    for tag in ["numbers", "tech", "names", "diacritics"]:
        ids = [i for i in SYN if tag in REF[i]["tags"]]
        R[f"tag_{tag}"] = scores([REF[i]["text"] for i in ids], [by.get(f"syn/{i}", "") for i in ids])
    R["per_clip_wer"] = {i: jiwer.wer(norm(REF[i]["text"]), norm(by.get(f"syn/{i}", "")) or "∅") for i in SYN}
    kkeys = sorted(k for k in by if k.startswith("kchunks/"))
    R["kviff_chunks"] = len(kkeys)
    khyp = " ".join(by[k] for k in kkeys)
    outs[e]["_kviff_full"] = khyp
    R["kviff"] = scores([kref], [khyp])
    R["kviff_hyp_words"] = len(norm(khyp).split())
    R["kviff_AI"] = len(re.findall(r"\bAI\b", khyp))
    # exact spellings of names / English terms / numbers on the synthetic set
    hits, total = {}, 0
    for label, rx, ids in TERMS:
        n = sum(1 for i in ids if re.search(rx, by.get(f"syn/{i}", "")))
        hits[label] = f"{n}/{len(ids)}"; total += n
    R["term_hits"] = hits; R["term_hits_total"] = total; R["term_total"] = sum(len(t[2]) for t in TERMS)
    nh = {label: bool(re.search(rx, by.get(f"syn/{i}", ""))) for label, rx, i in NUMS}
    R["num_hits"] = nh; R["num_hits_total"] = sum(nh.values())
    # vocabulary terms that appear in output but not in the reference (biasing side effect)
    fake = 0
    for i in SYN:
        for t in VOCAB:
            rx = r"\b" + re.escape(t) + r"\b"
            fake += max(0, len(re.findall(rx, by.get(f"syn/{i}", ""))) - len(re.findall(rx, REF[i]["text"])))
    kfake = {}
    for t in VOCAB:
        rx = r"\b" + re.escape(t) + r"\b"
        d = len(re.findall(rx, khyp)) - len(re.findall(rx, kref))
        if d > 0:
            kfake[t] = d
    R["vocab_false_syn"] = fake; R["vocab_extra_kviff"] = kfake
    hs = [by.get(f"syn/{i}", "") for i in SYN]
    R["starts_upper"] = sum(1 for h in hs if h[:1].isupper()) / len(hs)
    R["ends_punct"] = sum(1 for h in hs if h.rstrip()[-1:] in ".!?") / len(hs)
    R["commas_per_100w_syn"] = 100 * sum(h.count(",") for h in hs) / max(1, sum(len(h.split()) for h in hs))
    # hallucination traps
    t = {k.split("/")[1]: by.get(k) for k in by if k.startswith("traps/")}
    base, pad = norm(t.get("czech6") or ""), norm(t.get("czech6_pad40") or "")
    R["traps"] = {"czech6": t.get("czech6"), "czech6_pad40": t.get("czech6_pad40"), "silence8": t.get("silence8"),
                  "pink8": t.get("pink8_a0003"), "pink8_loud": t.get("pink8_a005"),
                  "gap20": t.get("czech6_gap20_czech6"),
                  "pad40_extra_words": jiwer.process_words(base or "∅", pad or "∅").insertions if pad else 0,
                  "silence8_words": len(norm(t.get("silence8") or "").split()),
                  "pink8_words": len(norm(t.get("pink8_a0003") or "").split())}
    # API timing during the (parallel) accuracy run, for reference only
    R["acc_run_ms_median_syn"] = statistics.median(recs[f"syn/{i}"]["ms"][0] for i in SYN if f"syn/{i}" in recs)
    if e.startswith("gemini"):
        a = ti = o = 0; secs = 0.0
        for r in recs.values():
            u = r.get("usage") or {}
            for m in u.get("input_tokens_by_modality", []):
                if m["modality"] == "audio": a += m["tokens"]
                else: ti += m["tokens"]
            o += u.get("total_output_tokens", 0); secs += r["dur_s"]
        cost = (a * 1.25 + ti * 1.25 + o * 7.50) / 1e6
        R["gemini_cost"] = {"audio_tokens": a, "text_in_tokens": ti, "out_tokens": o, "audio_hours": secs / 3600,
                            "usd": cost, "usd_per_hour": cost / (secs / 3600), "audio_tok_per_s": a / secs,
                            "out_tok_per_min": o / (secs / 60), "service_tiers": sorted({str(r.get("service_tier")) for r in recs.values()})}
    res[e] = R

# latency (sequential, interleaved run)
lat = {}
lp = f"{B}/out/latency.jsonl"
if os.path.exists(lp):
    rows = [json.loads(l) for l in open(lp)]
    for e in ["whisper", "gemini", "gemini_nostore", "scribe"]:
        L = {}
        for label, cond in [("10s", lambda r: r["file"].endswith("_10s.wav")), ("30s", lambda r: r["file"].endswith("_30s.wav")),
                            ("syn", lambda r: "/syn/" in r["file"])]:
            v = sorted(r["ms"] for r in rows if r["engine"] == e and "ms" in r and r.get("retries", 0) == 0 and cond(r))
            if v:
                L[label] = {"n": len(v), "median": statistics.median(v), "p90": v[min(len(v) - 1, int(round(0.9 * (len(v) - 1))))]}
        L["errors_or_retries"] = sum(1 for r in rows if r["engine"] == e and ("error" in r or r.get("retries", 0) > 0))
        lat[e] = L

json.dump({"results": res, "latency": lat, "errors": errors, "outputs": outs}, open(f"{B}/out/results.json", "w"), ensure_ascii=False, indent=1)

pct = lambda x: f"{100 * x:.1f} %"
E = list(res)
print("| metrika | " + " | ".join(E) + " |")
print("|---|" + "---|" * len(E))
rows = [("Syntetika WER", lambda R: pct(R["syn"]["wer"])), ("Syntetika WER mimo formát čísel", lambda R: pct(R["syn_lex_wer"])), ("Šum WER mimo formát čísel", lambda R: pct(R["noisy_lex_wer"])),
        ("Syntetika CER", lambda R: pct(R["syn"]["cer"])),
        ("Syntetika WER bez diakritiky", lambda R: pct(R["syn"]["wer_nodia"])), ("Syntetika formát WER", lambda R: pct(R["syn_fmt_wer"])),
        ("Šum 20 dB WER", lambda R: pct(R["noisy"]["wer"])), ("Tytéž bez šumu", lambda R: pct(R["noisy_clean_same5"]["wer"])),
        ("Čísla WER", lambda R: pct(R["tag_numbers"]["wer"])), ("Tech WER", lambda R: pct(R["tag_tech"]["wer"])),
        ("Jména WER", lambda R: pct(R["tag_names"]["wer"])), ("Diakritika WER", lambda R: pct(R["tag_diacritics"]["wer"])),
        ("Termíny přesně", lambda R: f"{R['term_hits_total']}/{R['term_total']}"), ("Čísla přesně", lambda R: f"{R['num_hits_total']}/6"),
        ("Slovník navíc (syn)", lambda R: str(R["vocab_false_syn"])), ("KVIFF WER", lambda R: pct(R["kviff"]["wer"])),
        ("KVIFF CER", lambda R: pct(R["kviff"]["cer"])), ("KVIFF bez diakritiky", lambda R: pct(R["kviff"]["wer_nodia"])),
        ("KVIFF (S+D)/N bez vložek", lambda R: pct((R["kviff"]["S"] + R["kviff"]["D"]) / R["kviff"]["ref_words"])),
        ("KVIFF S/D/I", lambda R: f"{R['kviff']['S']}/{R['kviff']['D']}/{R['kviff']['I']}"), ("KVIFF slov", lambda R: str(R["kviff_hyp_words"])),
        ("KVIFF 'AI'", lambda R: str(R["kviff_AI"])), ("KVIFF kusů", lambda R: str(R["kviff_chunks"])),
        ("Velké písmeno", lambda R: pct(R["starts_upper"])), ("Končí .!?", lambda R: pct(R["ends_punct"])),
        ("Čárky/100 slov", lambda R: f"{R['commas_per_100w_syn']:.1f}"),
        ("Past +40 s ticha: slov navíc", lambda R: str(R["traps"]["pad40_extra_words"])),
        ("Ticho 8 s: slov", lambda R: str(R["traps"]["silence8_words"])), ("Šum 8 s: slov", lambda R: str(R["traps"]["pink8_words"]))]
for name, f in rows:
    print(f"| {name} | " + " | ".join(f(res[e]) for e in E) + " |")
print("\nKVIFF ref words:", len(norm(kref).split()), "ref AI:", len(re.findall(r"\bAI\b", kref)))
print("errors:", {e: v for e, v in errors.items() if v})
for e in E:
    if "gemini_cost" in res[e]:
        print(e, json.dumps(res[e]["gemini_cost"]))
    print(e, "terms", res[e]["term_hits"], "nums", res[e]["num_hits"], "kviff vocab extra", res[e]["vocab_extra_kviff"])
    print(e, "traps", json.dumps(res[e]["traps"], ensure_ascii=False))
print("\nlatency", json.dumps(lat, indent=1))
