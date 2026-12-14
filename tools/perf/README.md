# Mac performance checks

Run from the root of a macOS checkout with Xcode, XcodeGen, the pinned Swift packages, Developer ID signing and the native libraries available. The runner builds an isolated Distribution app in `.build/perf/<name>` and uses a separate bundle identifier. It skips keyboard hooks, Keychain access, updates, microphone capture and network transcription. Never install the benchmark app.

```sh
make vendor WHISPER_DIR="$HOME/Dev/whisper.cpp"
HLAS_BENCH_MODE=ui tools/perf/run-mac.sh ui
HLAS_BENCH_MODE=render HLAS_RENDER_FRAMES=1200 tools/perf/run-mac.sh render
HLAS_BENCH_MODE=stt HLAS_MODEL_PATH=/path/to/ggml-large-v3-turbo-q5_0.bin tools/perf/run-mac.sh stt
HLAS_BENCH_MODE=soak HLAS_MODEL_PATH=/path/to/ggml-large-v3-turbo-q5_0.bin tools/perf/run-mac.sh soak
HLAS_BENCH_MODE=meetings tools/perf/run-mac.sh meetings
```

The optional single-pass encoder depends on whisper.cpp commit `d1be6fde11ac6e0407606b4e42fe72d34add8037`. The build applies the patch to an isolated local archive. Other revisions fall back to stock encoding. To compare with an existing archive, set `HLAS_BENCH_LIB_DIR` to its absolute library folder. Keep the same model, fixture and power conditions. Use a fresh name per build.

The output is JSON Lines. CPU is process time as a percentage of one core. Physical footprint and resident memory are different measures. The speech test times the local engine on a fixed Czech fixture, without capture, insertion or any text editing service. Run the separate mixed-language tests to verify content. A display-link callback is a scheduling sample. Zero callbacks on a sleeping display give no physical frame-rate evidence. The render test deliberately copies the test window into a bitmap at 120 deadlines per second. It measures drawing and scheduling cost, not displayed frames.

The soak run contains three sets of 24 takes with the actual 180 second model timeout and a settling period. The meetings mode captures only its own test windows. No microphone is opened.
