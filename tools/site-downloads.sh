#!/bin/zsh
# Puts the installers and update feeds on hlas.dev (web/download/, not in git)
# and deploys the site. Downloads and updates then work without GitHub.
#
#   tools/site-downloads.sh                    Mac files from dist/, Windows installer
#                                              and Linux files from this version's release
#   tools/site-downloads.sh path/to/setup.exe  Windows installer from a local file
#                                              (Linux files still come from the release;
#                                              if it cannot be listed, the Linux files
#                                              already in web/download/ stay as they are)
#
# Writes web/download/:
#   Hlas-mac-arm64.dmg, Hlas-<version>-arm64.dmg   Mac installer (the stable name
#                                                  is what the site links to)
#   appcast.xml                                    Sparkle feed for Mac updates
#   Hlas-windows-x64-setup.exe                     Windows installer
#   Hlas-linux-x64.deb, Hlas-linux-x64.AppImage     Linux CPU packages (optional)
#   Hlas-linux-x64-vulkan.tar.gz                   Experimental Linux GPU build (optional)
#   Hlas-linux-SHA256SUMS.txt                      Linux checksums (optional)
#   latest.json                                    version the Windows app compares with
# Linux assets over the Workers static asset limit stay on the GitHub release.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
VERSION="$(awk '/CFBundleShortVersionString:/ {print $2; exit}' project.yml)"
OUT=web/download

DMG="dist/Hlas-$VERSION-arm64.dmg"
for f in "$DMG" dist/appcast.xml; do
  [[ -f "$f" ]] || { print -u2 "Missing $f. Run make release first."; exit 1; }
done
grep -q "<sparkle:shortVersionString>$VERSION<" dist/appcast.xml || { print -u2 'dist/appcast.xml is for another version.'; exit 1; }
grep -q 'url="https://hlas.dev/download/' dist/appcast.xml || { print -u2 'dist/appcast.xml points outside hlas.dev. Rebuild it with tools/appcast.py.'; exit 1; }
LINUX_STATUS=0
LISTED=1
RELEASE_ASSETS="$(gh release view "v$VERSION" --json assets --jq '.assets[].name')" || {
  echo "Could not list assets on release v$VERSION. Leaving the Linux files in $OUT unchanged." >&2
  RELEASE_ASSETS=""
  LISTED=0
  # Only a failure when the release is also the source of the Windows installer.
  if [[ -z "${1:-}" ]]; then LINUX_STATUS=1; fi
}
DOWNLOAD_TMP="$(mktemp -d)"
trap 'rm -rf "$DOWNLOAD_TMP"' EXIT

WIN="${1:-}"
if [[ -z "$WIN" ]]; then
  WIN="$DOWNLOAD_TMP/Hlas-windows-x64-setup.exe"
  gh release download "v$VERSION" -p Hlas-windows-x64-setup.exe -O "$WIN" \
    || { print -u2 "Could not download the Windows installer from v$VERSION. Pass a local file instead."; exit 1; }
fi
[[ -f "$WIN" ]] || { print -u2 "Missing Windows installer: $WIN"; exit 1; }

SUMS=Hlas-linux-SHA256SUMS.txt
LINUX_FILES=(Hlas-linux-x64.deb Hlas-linux-x64.AppImage Hlas-linux-x64-vulkan.tar.gz "$SUMS")
for f in "${LINUX_FILES[@]}"; do
  (( LISTED )) || break
  if grep -Fxq -- "$f" <<< "$RELEASE_ASSETS"; then
    if gh release download "v$VERSION" -p "$f" -O "$DOWNLOAD_TMP/$f.part"; then
      mv "$DOWNLOAD_TMP/$f.part" "$DOWNLOAD_TMP/$f"
    else
      echo "Could not download $f from v$VERSION." >&2
      LINUX_STATUS=1
    fi
  else
    echo "Note: $f is not on release v$VERSION (yet), so hlas.dev will not serve it." >&2
  fi
done

mkdir -p "$OUT"
cp "$DMG" "$OUT/"
cp "$DMG" "$OUT/Hlas-mac-arm64.dmg"
cp dist/appcast.xml "$OUT/appcast.xml"
cp "$WIN" "$OUT/Hlas-windows-x64-setup.exe"

MAX_ASSET_BYTES=$((25 * 1024 * 1024))
# Perl shasum ships with macOS and reads the check list from stdin. The macOS
# /sbin/sha256sum rejects --check, so it is not used here.
check=(shasum -a 256 --check)
published=(Hlas-mac-arm64.dmg appcast.xml Hlas-windows-x64-setup.exe latest.json)
linux_packages=0
for f in "${LINUX_FILES[@]}"; do
  if (( ! LISTED )); then
    # The release could not be read: keep what the last run published.
    if [[ -f "$OUT/$f" ]]; then published+=("$f"); fi
    continue
  fi
  # Clear the stable name even if the current release has no usable replacement.
  rm -f "$OUT/$f"
  [[ -f "$DOWNLOAD_TMP/$f" ]] || continue
  if [[ "$f" != "$SUMS" ]]; then
    # Pass only the requested basename and its single digest to the checker.
    if ! (cd "$DOWNLOAD_TMP" && awk -v file="$f" '
      NF == 2 && ($2 == file || $2 == "*" file) { print $1 "  " file; count++ }
      END { if (count != 1) exit 1 }
    ' "$SUMS" | "${check[@]}"); then
      echo "SHA-256 verification failed for $f on v$VERSION. Skipping this package." >&2
      LINUX_STATUS=1
      continue
    fi
  fi
  size="$(wc -c < "$DOWNLOAD_TMP/$f")"
  if (( size > MAX_ASSET_BYTES )); then
    echo "$f ($size bytes) exceeds the 25 MiB static asset limit. Keeping it on GitHub only." >&2
    continue
  fi
  if [[ "$f" == "$SUMS" ]] && (( linux_packages == 0 )); then
    echo "No Linux package is on hlas.dev, so $SUMS stays on GitHub only." >&2
    continue
  fi
  if [[ "$f" != "$SUMS" ]]; then linux_packages=$((linux_packages + 1)); fi
  cp "$DOWNLOAD_TMP/$f" "$OUT/$f"
  published+=("$f")
done
print -r -- "{\"version\": \"$VERSION\", \"page\": \"https://hlas.dev/#download\"}" > "$OUT/latest.json"

(cd web && node _src/build.mjs >/dev/null && ../cloud/node_modules/.bin/wrangler deploy)
for f in "${published[@]}"; do
  code="$(curl -s -o /dev/null -w '%{http_code}' "https://hlas.dev/download/$f")"
  echo "$code https://hlas.dev/download/$f"
done
exit "$LINUX_STATUS"
