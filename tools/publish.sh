#!/bin/zsh
# Publishes one GitHub release for all platforms from the files tools/release.sh
# left in dist/. Publishing triggers .github/workflows/windows.yml, which
# builds Hlas for Windows and Linux from the same tag and attaches the packages.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
VERSION="$(awk '/CFBundleShortVersionString:/ {print $2; exit}' project.yml)"
WIN_VERSION="$(awk -F'"' '/^version = / {print $2; exit}' windows/Cargo.toml)"
if [[ "$VERSION" != "$WIN_VERSION" ]]; then
  print -u2 "macOS is $VERSION but windows/Cargo.toml is $WIN_VERSION. One version for both apps."
  exit 1
fi

DMG="dist/Hlas-$VERSION-arm64.dmg"
for f in "$DMG" "$DMG.sha256" dist/Hlas-mac-arm64.dmg dist/appcast.xml; do
  [[ -f "$f" ]] || { print -u2 "Missing $f. Run tools/release.sh first."; exit 1; }
done
grep -q "<sparkle:shortVersionString>$VERSION<" dist/appcast.xml || { print -u2 'dist/appcast.xml is for another version.'; exit 1; }

section() { awk -v v="$2" '$0 ~ "^## "v"( |$)" {on=1; next} /^## / {on=0} on' "$1"; }
# Both changelogs need a section for this version, or the notes ship without
# the macOS or the Windows and Linux changes.
for log in CHANGELOG.md windows/CHANGELOG.md; do
  if [[ -z "$(section "$log" "$VERSION" | tr -d '[:space:]')" ]]; then
    print -u2 "$log has no '## $VERSION' section. Rename '## Unreleased' to '## $VERSION - <date>' first."
    exit 1
  fi
done
NOTES="$(mktemp)"
trap 'rm -f "$NOTES"' EXIT
# Linux CI attaches assets after these notes are published. Tag-specific links
# also work for packages that exceed the site's static asset limit.
if REPO_URL="$(gh repo view --json url --jq .url)"; then
  LINUX_DOWNLOAD="$REPO_URL/releases/download/v$VERSION"
  LINUX_PACKAGES="[.deb]($LINUX_DOWNLOAD/Hlas-linux-x64.deb) or [AppImage]($LINUX_DOWNLOAD/Hlas-linux-x64.AppImage)"
else
  print -u2 "Could not resolve the repository URL for Linux download links."
  LINUX_PACKAGES="See the .deb and AppImage in this release's assets"
fi
{
  print "## Download\n"
  print "| | |\n|---|---|"
  print "| **macOS** (Apple Silicon, macOS 15+) | [Hlas-mac-arm64.dmg](https://hlas.dev/download/Hlas-mac-arm64.dmg) |"
  print "| **Windows** (x64, 10 and 11) | [Hlas-windows-x64-setup.exe](https://hlas.dev/download/Hlas-windows-x64-setup.exe) (on hlas.dev a few minutes after publishing) |"
  print "| **Linux** (x64, Ubuntu 22.04+ and Debian 12+) | $LINUX_PACKAGES. GNOME needs the AppIndicator extension for the tray. Packages follow from CI. |\n"
  print "## macOS\n"
  section CHANGELOG.md "$VERSION"
  # windows/CHANGELOG.md is the changelog of the Rust app, which ships for both.
  WIN="$(section windows/CHANGELOG.md "$VERSION")"
  if [[ -n "$WIN" ]]; then print "\n## Windows and Linux\n"; print -r -- "$WIN"; fi
} > "$NOTES"

gh release create "v$VERSION" --target "$(git rev-parse HEAD)" --title "Hlas $VERSION" --notes-file "$NOTES" \
  "$DMG" "$DMG.sha256" dist/Hlas-mac-arm64.dmg dist/appcast.xml
print "Published v$VERSION. Windows and Linux files follow from GitHub Actions."
print "Once the packages are attached, run tools/site-downloads.sh to put the installers and update feeds on hlas.dev."
