#!/bin/bash
# Full run. Needs GEMINI_API_KEY and ELEVENLABS_API_KEY in the environment, whisper-cli, ffmpeg,
# and a venv with: jiwer numpy soundfile. Usage: run_all.sh BENCH_DIR VAULT_TRANSCRIPT.txt FIXTURE.wav
# KVIFF audio: put the debate mp3 at $B/audio/kviff.mp3 first (current link: see gemini-cs.md).
set -eu
B=$1; T=$2; F=$3; S=$(cd "$(dirname "$0")" && pwd); PY=$B/venv/bin/python
cd "$B"; mkdir -p out
$PY $S/tts_generate.py $S/references.json audio/syn          # about 2 600 ElevenLabs characters
$PY $S/prep_audio.py "$B" "$T"                                # noisy copies, kviff.wav, latency clips, reference text
$PY $S/chunk_long.py audio/kviff.wav audio/kchunks
$PY $S/make_traps.py "$F" audio/traps
ACC=(audio/syn/*.wav audio/noisy/*.wav audio/kchunks/*.wav audio/traps/*.wav)
( $PY $S/run_engines.py whisper out/whisper.jsonl "${ACC[@]}"; $PY $S/run_engines.py whisper_vocab out/whisper_vocab.jsonl "${ACC[@]}" ) &
for e in gemini gemini_vocab gemini_smart; do $PY $S/run_engines.py $e out/$e.jsonl --workers 3 "${ACC[@]}" & done
for e in scribe scribe_vocab scribe_digits; do $PY $S/run_engines.py $e out/$e.jsonl --workers 2 "${ACC[@]}" & done
wait
$PY $S/latency.py out/latency.jsonl 5 audio/clips/*.wav -- audio/syn/*.wav   # sequential, nothing else running
$PY $S/evaluate_gemini.py "$B" > out/eval.txt
$PY $S/show_examples.py "$B" k001 k014 k023 k028 > out/examples.txt
