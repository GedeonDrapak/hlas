#!/usr/bin/env bash
# Standalone Android SDK build, no network or production signing.
set -euo pipefail
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:?Set ANDROID_HOME}
tools="${ANDROID_BUILD_TOOLS:-$sdk/build-tools/34.0.0}"
jar="$sdk/platforms/android-34/android.jar"
out="../.build/android"
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/classes"
"$tools/aapt2" compile --dir res -o "$work/res.zip"
"$tools/aapt2" link -I "$jar" --manifest AndroidManifest.xml -o "$work/preview.apk" "$work/res.zip"
javac --release 8 -encoding UTF-8 -cp "$jar" -d "$work/classes" src/dev/hlas/recorder/*.java
"$tools/d8" --min-api 29 --lib "$jar" --output "$work" "$work"/classes/dev/hlas/recorder/*.class
(cd "$work"; zip -q preview.apk classes.dex)
"$tools/zipalign" -f 4 "$work/preview.apk" "$out/Hlas-unsigned.apk"
