#!/bin/bash
# Publish a FindGood release through Sparkle: build (make-app.sh) → Developer ID sign → notarise + staple → zip →
# EdDSA-sign → upload to R2 → prepend to FindGood's appcast. Every installed FindGood offers the update within
# 6 hours, or at once from FindGood → Check for Updates…
#
#   scripts/release.sh --notes "What changed" [--install] [--dry-run] [--allow-dirty]
#
#   --notes        release notes shown in Sparkle's update window (plain text, one paragraph per line)
#   --install      also put the build in /Applications/FindGood.app on this Mac
#   --dry-run      build, sign, notarise and write the appcast to the output folder, but upload nothing
#   --allow-dirty  release with uncommitted changes (the build number then isn't a clean commit)
#
# FindGood releases on its own schedule, separately from CutGood: its own feed
# (https://updates.cutgood.org/findgood/appcast.xml) and tags (findgood-<build>). It shares CutGood's signing
# identity, notary profile, Sparkle key and R2 bucket; see RELEASING.md.
set -euo pipefail

notes="" install=0 dry=0 dirty=0
while (( $# )); do
  case $1 in
    --notes) notes=${2:?--notes needs text}; shift 2 ;;
    --install) install=1; shift ;;
    --dry-run) dry=1; shift ;;
    --allow-dirty) dirty=1; shift ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$notes" ]] || { echo "--notes is required: say what changed." >&2; exit 2; }

FG_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # the FindGood repo root
REPO_DIR="$FG_DIR"
feed_base="https://updates.cutgood.org"
feed="$feed_base/findgood/appcast.xml"
bucket="cutgood-releases"
team="675L6GS923"
notary_profile="${CUTGOOD_NOTARY_PROFILE:-cutgood-notary}"
sparkle_account="cutgood"
sparkle_version="2.10.0"
sparkle_bin="${SPARKLE_BIN:-$HOME/Library/Application Support/CutGood/sparkle-$sparkle_version/bin}"

cd "$REPO_DIR"
if (( ! dirty )) && [[ -n "$(git status --porcelain)" ]]; then
  echo "The working tree has uncommitted changes. Commit first, or pass --allow-dirty." >&2
  exit 1
fi

identity="$(security find-identity -v -p codesigning | grep "Developer ID Application: .*($team)" | head -1 | sed -E 's/^ *[0-9]+\) ([0-9A-F]{40}) .*/\1/' || true)"
if [[ -z "$identity" ]]; then
  echo "No valid \"Developer ID Application … ($team)\" identity in the Keychain. See RELEASING.md." >&2
  exit 1
fi
if ! xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1; then
  echo "notarytool profile \"$notary_profile\" is missing or can't sign in. See RELEASING.md." >&2
  exit 1
fi

version="$(cat "$FG_DIR/VERSION")"
# Same rule as make-app.sh: commit count + BUILD_OFFSET, above the monorepo's live feed (3389) and HEAD (3411).
BUILD_OFFSET=3500
build=$(( $(git rev-list --count HEAD 2>/dev/null || echo 1) + BUILD_OFFSET ))
name="FindGood-$version-$build"
# On the build drive, as CutGood's releases are: never in the repo or on the internal disk.
out="${FINDGOOD_DIST_DIR:-/Volumes/SimonBotStudioSSD/dist/findgood-release}/$name"
rm -rf "$out" && mkdir -p "$out"
echo "▸ FindGood $version ($build) → $out"

# Sparkle's command-line tools (sign_update), outside the repo; shared with CutGood's releases.
if [[ ! -x "$sparkle_bin/sign_update" ]]; then
  echo "▸ Fetching Sparkle $sparkle_version tools"
  dir="$(dirname "$sparkle_bin")"
  mkdir -p "$dir"
  curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-$sparkle_version.tar.xz" | tar xJ -C "$dir"
fi

# The newest published build must be older than this one, or Sparkle won't offer it. Only a 404 (no releases
# yet) starts a fresh feed: any other failure would upload a feed missing every older release.
status="$(curl -sS -o "$out/appcast.live.xml" -w '%{http_code}' "$feed" || true)"
case "$status" in
  200) current="$(cat "$out/appcast.live.xml")" ;;
  404) current="" ;;
  *) echo "Couldn't read the live appcast ($feed, HTTP ${status:-none}). Not releasing." >&2; exit 1 ;;
esac
rm -f "$out/appcast.live.xml"
if [[ -n "$current" ]]; then
  latest="$(printf '%s' "$current" | grep -m1 -oE '<sparkle:version>[0-9]+' | grep -oE '[0-9]+$' || true)"
  if [[ -n "$latest" ]] && (( build <= latest )); then
    echo "Build $build isn't newer than the published build $latest. Commit something first." >&2
    exit 1
  fi
fi

echo "▸ Building (release, Apple silicon)"
app="$out/FindGood.app"
FINDGOOD_APP_OUT="$app" FINDGOOD_FEED="$feed" FINDGOOD_NO_SIGN=1 bash "$FG_DIR/scripts/make-app.sh"

plist="$app/Contents/Info.plist"
commit="$(git rev-parse HEAD)"
[[ -n "$(git status --porcelain --untracked-files=no)" ]] && commit="$commit-dirty"
plutil -replace FindGoodGitCommit -string "$commit" "$plist"
plutil -replace FindGoodBuildDate -string "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$plist"
plutil -lint "$plist" >/dev/null

echo "▸ Signing with Developer ID (hardened runtime)"
sign() { codesign --force --sign "$identity" --options runtime --timestamp "$@"; }
# Inside out: Sparkle's nested helpers in the order Sparkle documents (Downloader keeps its own
# entitlements), the framework, the bundled CLI, then the app. No App Sandbox: FindGood reads any drive
# and runs ffmpeg and the Claude Code and Codex CLIs.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign "$app/Contents/Helpers/findgood"
sign "$app"
codesign --verify --deep --strict "$app"

echo "▸ Notarising (a few minutes)"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/notarise.zip"
result="$(xcrun notarytool submit "$out/notarise.zip" --keychain-profile "$notary_profile" --wait 2>&1 | tee /dev/stderr)"
rm "$out/notarise.zip"
if ! grep -q "status: Accepted" <<<"$result"; then
  submission="$(grep -m1 -oE 'id: [0-9a-f-]{36}' <<<"$result" | cut -d' ' -f2 || true)"
  [[ -n "$submission" ]] && xcrun notarytool log "$submission" --keychain-profile "$notary_profile" || true
  echo "Notarisation failed; nothing was published." >&2
  exit 1
fi
xcrun stapler staple "$app"
spctl --assess --type execute --verbose=2 "$app"

echo "▸ Zipping and signing for Sparkle"
zip="$out/$name.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
edsig="$("$sparkle_bin/sign_update" --account "$sparkle_account" "$zip")"   # sparkle:edSignature="…" length="…"

echo "▸ Writing the appcast"
FEED_BASE="$feed_base" NAME="$name" VERSION="$version" BUILD="$build" EDSIG="$edsig" NOTES="$notes" \
MINIMUM="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")" CURRENT="$current" \
python3 - "$out/appcast.xml" <<'PY'
import os, sys, html, email.utils
e = os.environ
notes = "".join(f"<p>{html.escape(l)}</p>" for l in e["NOTES"].splitlines() if l.strip()) or "<p>Improvements and fixes.</p>"
item = f"""    <item>
      <title>Version {e['VERSION']} ({e['BUILD']})</title>
      <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{e['BUILD']}</sparkle:version>
      <sparkle:shortVersionString>{e['VERSION']}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{e['MINIMUM']}</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description><![CDATA[{notes}]]></description>
      <enclosure url="{e['FEED_BASE']}/findgood/{e['NAME']}.zip" type="application/octet-stream" {e['EDSIG']} />
    </item>
"""
cur = e.get("CURRENT", "")
marker = "<language>en</language>\n"  # newest first: insert right after the channel header
if marker in cur:
    feed = cur.replace(marker, marker + item, 1)
else:
    feed = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>FindGood</title>
    <link>{e['FEED_BASE']}/findgood/appcast.xml</link>
    <language>en</language>
{item}  </channel>
</rss>
"""
open(sys.argv[1], "w").write(feed)
PY

if (( dry )); then
  echo "✓ Dry run: $zip and $out/appcast.xml are ready; nothing uploaded."
else
  echo "▸ Uploading to R2 ($bucket/findgood)"
  set -a; . "$HOME/.cloudflare/personal.env"; set +a
  wrangler="$(command -v wrangler || echo "npx -y wrangler@4")"
  $wrangler r2 object put "$bucket/findgood/$name.zip" --file "$zip" --content-type application/zip --remote
  $wrangler r2 object put "$bucket/findgood/appcast.xml" --file "$out/appcast.xml" --content-type "application/rss+xml; charset=utf-8" --remote
  echo "✓ Published FindGood $version ($build): Developer ID, notarised"
  if (( ! dirty )); then   # what's shipped: git log $(git describe --tags --match 'findgood-*' --abbrev=0)..HEAD
    git tag -f "findgood-$build" HEAD >/dev/null && git push -q origin "refs/tags/findgood-$build" || echo "  (couldn't push tag findgood-$build)"
  fi
  echo "  Feed: $feed · Download: $feed_base/findgood/latest"
fi

if (( install )); then
  echo "▸ Installing to /Applications"
  osascript -e 'tell application id "org.cutgood.findgood" to quit' 2>/dev/null || true
  osascript -e 'tell application id "com.cutgood.findgood" to quit' 2>/dev/null || true
  sleep 1
  rm -rf /Applications/FindGood.app
  ditto "$app" /Applications/FindGood.app
  echo "✓ Installed /Applications/FindGood.app"
fi
