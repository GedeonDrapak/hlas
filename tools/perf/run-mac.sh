#!/bin/bash
# Build and run a separate distribution-config benchmark. Never installs the
# app or enables hotkeys, updates, cloud requests or microphone capture.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
name=${1:-run}
case "$name" in ""|*[!A-Za-z0-9_-]*) exit 2;; esac
dir="$root/.build/perf/$name"
mkdir -p "$dir"/{home,.xcbuild}
for f in Sources Resources Vendor Widgets Packages project.yml Hlas.entitlements Info.plist; do
    if [[ -d "$f" ]]; then ditto "$f" "$dir/$f"; else cp "$f" "$dir/"; fi
done
if [[ -n ${HLAS_BENCH_LIB_DIR:-} ]]; then
    cp "$HLAS_BENCH_LIB_DIR"/*.a "$dir/Vendor/lib/"
fi
if [[ ! -d "$dir/.xcbuild/SourcePackages" && -d .xcbuild/SourcePackages ]]; then
    cp -cR .xcbuild/SourcePackages "$dir/.xcbuild/" || ditto .xcbuild/SourcePackages "$dir/.xcbuild/SourcePackages"
fi
cp tools/perf/OverlayBench.swift "$dir/Sources/Hlas/"
cd "$dir"
python3 - <<'PY'
from pathlib import Path
p=Path("project.yml")
p.write_text(p.read_text().replace("com.gedeon.hlas", "com.gedeon.hlas.bench"))
p=Path("Sources/Hlas/App.swift")
s=p.read_text()
needle="        // First-dictation latency:"
assert needle in s
p.write_text(s.replace(needle,"""        if env["HLAS_BENCH_MODE"] != nil {
            let bench = OverlayBench(overlay)
            Task { await bench.run() }
            return
        }

"""+needle))
p=Path("Sources/Hlas/OverlayPanel.swift")
s=p.read_text().replace("private var panel: NSPanel?", "private(set) var panel: NSPanel?")
needle="struct OverlayView: View {"
a=s.index(needle)
b=s.index("    var body: some View {",a)+len("    var body: some View {")
p.write_text(s[:b]+"\n        let _ = OverlayBench.countBody()"+s[b:])
p=Path("Sources/Hlas/KeychainStore.swift")
p.write_text("""enum KeychainStore {
    enum Read { case found(String), missing, unavailable }
    static func read(_ account: String) -> Read { .missing }
    static func string(for account: String) -> String? { nil }
    @discardableResult static func set(_ value: String, for account: String) -> Bool { false }
}
""")
PY
xcodegen generate >gen.log
xcodebuild -resolvePackageDependencies -project Hlas.xcodeproj -scheme Hlas -derivedDataPath .xcbuild -skipPackageUpdates >resolve.log 2>&1
team=$(security find-identity -v -p codesigning | awk '/Developer ID Application:/ && !printed {print;printed=1}' | grep -oE '[A-Z0-9]{10}\)' | tr -d ')')
xcodebuild -project Hlas.xcodeproj -scheme Hlas -configuration Distribution DEVELOPMENT_TEAM="$team" \
    -destination platform=macOS -derivedDataPath .xcbuild -disableAutomaticPackageResolution build >build.log 2>&1 || {
    grep 'error:' build.log | cut -c1-220 | head -15; exit 1;
}
app="$dir/.xcbuild/Build/Products/Distribution/Hlas.app"
codesign --verify --strict "$app"
if [[ ${HLAS_BENCH_BUILD_ONLY:-0} == 1 ]]; then exit 0; fi
export HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" HLAS_OPEN=benchmark
export HLAS_MODEL_PATH="${HLAS_MODEL_PATH:-$root/.build/whisper-q5.bin}"
export HLAS_CZECH_FIXTURE="$root/windows/tests/fixtures/czech-48k.wav"
export HLAS_BENCH_MODE="${HLAS_BENCH_MODE:-all}"
export HLAS_BENCH_START="$(python3 -c 'import time; print(time.time())')"
"$app/Contents/MacOS/Hlas" 2>stderr.log | tee metrics.jsonl
