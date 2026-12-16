#!/bin/bash
# Put Sparkle.xcframework in Vendor/ (gitignored), which Package.swift needs before anything builds.
# make-app.sh and release.sh run this; run it yourself once before `swift build`/`swift test` on a fresh clone.
# `fetch-sparkle.sh <dir>` puts it in <dir> instead.
# Downloads the official Swift Package Manager zip and checks the checksum that Sparkle's own Package.swift pins
# for this version. Same version as CutGood for Mac and WriteGood, and as release.sh's sign_update tools.
set -euo pipefail
version="2.10.0"
checksum="17e28312b8e18ab7cdbbe09a6fb28cc55a5479ec6c371dbc07cdecd2a14fd959"
dest="${1:-$(cd "$(dirname "$0")/.." && pwd)/Vendor}"
stamp="$dest/Sparkle.xcframework/.version"
if [[ -f "$stamp" && "$(cat "$stamp")" == "$version" ]]; then exit 0; fi
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
echo "▸ Fetching Sparkle $version"
curl -fsSL -o "$tmp/sparkle.zip" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip"
got="$(shasum -a 256 "$tmp/sparkle.zip" | cut -d' ' -f1)"
if [[ "$got" != "$checksum" ]]; then echo "Sparkle checksum mismatch: $got" >&2; exit 1; fi
unzip -q "$tmp/sparkle.zip" "Sparkle.xcframework/*" -d "$tmp"
mkdir -p "$dest"
rm -rf "$dest/Sparkle.xcframework"
mv "$tmp/Sparkle.xcframework" "$dest/"
printf '%s\n' "$version" > "$stamp"
echo "✓ Sparkle $version in $dest"
