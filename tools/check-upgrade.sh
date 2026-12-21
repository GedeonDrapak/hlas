#!/bin/bash
# Check the signed app before shutting down a working copy. A visual
# fixture must never replace a user's installation.
set -euo pipefail
app=${1:?Pass the path to Hlas.app}
binary="$app/Contents/MacOS/Hlas"
codesign --verify --deep --strict "$app"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = com.gedeon.hlas
if ! strings "$binary" | grep -Fx -- '--verify-upgrade' >/dev/null; then
    echo "Missing upgrade check. Refusing to install this build." >&2
    exit 1
fi
expected=0
for account in gemini groq openai soniox fish hlascloud; do
    if security find-generic-password -s com.gedeon.hlas.api-keys -a "$account" >/dev/null 2>&1; then
        expected=$((expected+1))
    fi
done
# A verified legacy migration may increase the count.
result=$("$binary" --verify-upgrade)
if [[ "$result" =~ ^Hlas\ verified\ stored\ credentials:\ ([0-6])$ ]] && (( BASH_REMATCH[1] >= expected )); then
    echo "$result"
else
    echo "Could not verify the saved credentials. Installation stopped." >&2
    exit 1
fi
