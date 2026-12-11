"""Hallucination traps: the 6.1 s Czech fixture (windows/tests/fixtures/czech-48k.wav) alone and padded with 40 s of
digital silence, 8 s of digital silence, and 8 s of pink noise (peak 0.003, RMS about 0.0007). All 16 kHz mono PCM.
Hlas itself drops audio whose peak stays under 0.01 and trims a silent tail (AudioPreparation.padded), so those three
never reach an engine in the app. Two extra traps pass that guard: pink noise at peak 0.05 and the fixture twice with
a 20 s pause in between.
Usage: python make_traps.py FIXTURE.wav OUT_DIR"""
import os, subprocess, sys
import numpy as np, soundfile as sf

src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", src, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
                f"{out}/czech6.wav"], check=True)
subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", f"{out}/czech6.wav", "-af", "apad=pad_dur=40",
                "-c:a", "pcm_s16le", f"{out}/czech6_pad40.wav"], check=True)
sr, n = 16000, 8 * 16000
sf.write(f"{out}/silence8.wav", np.zeros(n), sr, subtype="PCM_16")
rng = np.random.default_rng(7)
X = np.fft.rfft(rng.standard_normal(n)); f = np.arange(len(X)); f[0] = 1
y = np.fft.irfft(X / np.sqrt(f), n); y = y / np.max(np.abs(y)) * 0.003
sf.write(f"{out}/pink8_a0003.wav", y, sr, subtype="PCM_16")
print("pink RMS", float(np.sqrt(np.mean(y ** 2))))
rng = np.random.default_rng(11)
X = np.fft.rfft(rng.standard_normal(n)); f = np.arange(len(X)); f[0] = 1
y = np.fft.irfft(X / np.sqrt(f), n); y = y / np.max(np.abs(y)) * 0.05
sf.write(f"{out}/pink8_a005.wav", y, sr, subtype="PCM_16")
x, _ = sf.read(f"{out}/czech6.wav")
sf.write(f"{out}/czech6_gap20_czech6.wav", np.concatenate([x, np.zeros(20 * sr), x]), sr, subtype="PCM_16")
