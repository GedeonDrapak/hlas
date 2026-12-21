#!/bin/bash
# After a Distribution build run "bash tools/localize-mac.sh de fr" or
# "--all" for installed language models. Review drafts in Xcode before release.
set -euo pipefail
cd "$(dirname "$0")/.."
catalog=Resources/Localization/Localizable.xcstrings
dir=.xcbuild/Build/Intermediates.noindex/Hlas.build/Distribution/Hlas.build/Objects-normal/arm64
if [[ ! -f "$dir/SettingsWindow.stringsdata" ]]; then
    echo "Build Hlas (Distribution, arm64, DerivedData .xcbuild) before syncing labels." >&2
    exit 1
fi
xcrun xcstringstool sync "$catalog" --stringsdata "$dir"/*.stringsdata --skip-marking-strings-stale
if (( $# > 0 )); then swift tools/translate-ui.swift "$@"; fi
temp=$(mktemp -d)
trap 'rmdir "$temp" 2>/dev/null || true' EXIT
xcrun xcstringstool compile "$catalog" --dry-run --output-directory "$temp" >/dev/null
