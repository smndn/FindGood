#!/bin/bash
# Builds FindGood.app (release configuration, Apple silicon) in the shared /tmp/xcode-dd/findgood-spm folder (or the
# lane's folder, $XCODE_DD, when run through /tmp/xcode-dd/xcode-lane.sh findgood-spm),
# with the `findgood` command-line tool inside it (Contents/Helpers/findgood) and beside it.
#
#   scripts/make-app.sh [--preview | --install]
#
#   --preview   app only, into the shared folder's branding-preview; the installed app and CLI are untouched
#   --install   also swap the build into /Applications/FindGood.app
#
# scripts/release.sh builds through this too, with FINDGOOD_APP_OUT (where the app goes), FINDGOOD_FEED (adds the
# Sparkle feed and key, so the app updates itself) and FINDGOOD_NO_SIGN=1 (it signs for distribution itself).
set -euo pipefail
FG_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # the FindGood repo root
cd "$FG_DIR"
mode=${1:-}
if [[ "$mode" != "" && "$mode" != "--install" && "$mode" != "--preview" ]]; then
  echo "Usage: $0 [--preview | --install]" >&2; exit 2
fi
# Preview builds never replace the installed app or the CLI used by active jobs.
# Inside /tmp/xcode-dd/xcode-lane.sh findgood-spm, the lane's own folder ($XCODE_DD); otherwise the shared one.
scratch=${XCODE_DD:-/tmp/xcode-dd/findgood-spm}
build_args=(-c release --jobs 2 --scratch-path "$scratch")
output=$scratch
if [[ "$mode" == "--preview" ]]; then
  output="$output/branding-preview"
fi
bash scripts/fetch-sparkle.sh
swift build "${build_args[@]}" --product FindGoodApp
if [[ "$mode" != "--preview" ]]; then swift build "${build_args[@]}" --product findgood; fi
bin=$(swift build "${build_args[@]}" --show-bin-path)
app=${FINDGOOD_APP_OUT:-$output/FindGood.app}
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin/FindGoodApp" "$app/Contents/MacOS/FindGood"
ditto "$bin/FindGood_FindGoodApp.bundle" "$app/Contents/Resources/FindGood_FindGoodApp.bundle"
# ClerkKit's resources (the optional Good Junk sign-in).
if [[ -d "$bin/Clerk_ClerkKit.bundle" ]]; then ditto "$bin/Clerk_ClerkKit.bundle" "$app/Contents/Resources/Clerk_ClerkKit.bundle"; fi
ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
if [[ "$mode" != "--preview" ]]; then
  mkdir -p "$app/Contents/Helpers"
  cp "$bin/findgood" "$app/Contents/Helpers/findgood"
  if [[ -z "${FINDGOOD_APP_OUT:-}" ]]; then
    cp "$bin/findgood" "$output/findgood.new" && mv -f "$output/findgood.new" "$output/findgood"  # atomic: a run may be using the old one
  fi
fi
# Standard macOS icon sizes, derived from the supplied artwork.
iconset="$(dirname "$app")/FindGood.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Sources/FindGoodApp/Resources/FindGoodIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" Sources/FindGoodApp/Resources/FindGoodIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/FindGood.icns"
rm -rf "$iconset"
# Version: VERSION. Build: this repo's commit count plus BUILD_OFFSET, so it only goes up. FindGood moved out of the
# CutGood monorepo at build 3383 (the last findgood-<build> on the live feed); the offset keeps every new build above it.
version=$(cat VERSION)
BUILD_OFFSET=3400
build=$(( $(git rev-list --count HEAD 2>/dev/null || echo 1) + BUILD_OFFSET ))
feed=""
if [[ -n "${FINDGOOD_FEED:-}" ]]; then
  # Same EdDSA key as CutGood for Mac (login Keychain, Sparkle account "cutgood").
  feed="  <key>SUFeedURL</key><string>$FINDGOOD_FEED</string>
  <key>SUPublicEDKey</key><string>N3ZC0aPbUXFFRmdyC4jAIgXR0OfsG/WnR4L47qIicfY=</string>
  <key>SUEnableAutomaticChecks</key><true/>"
fi
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>FindGood</string>
  <key>CFBundleDisplayName</key><string>FindGood</string>
  <key>CFBundleIdentifier</key><string>org.cutgood.findgood</string>
  <key>CFBundleExecutable</key><string>FindGood</string>
  <key>CFBundleIconFile</key><string>FindGood</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>org.cutgood.findgood.clerk</string>
    <key>CFBundleURLSchemes</key><array><string>org.cutgood.findgood</string></array>
  </dict></array>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsLocalNetworking</key><true/>
    <key>NSAllowsArbitraryLoadsForMedia</key><true/>
    <key>NSExceptionDomains</key><dict>
      <key>ts.net</key><dict>
        <key>NSIncludesSubdomains</key><true/>
        <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
      </dict>
    </dict>
  </dict>
$feed
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist" >/dev/null
if [[ "${FINDGOOD_NO_SIGN:-}" != "1" ]]; then
  # A real identity keeps the app's identity stable across builds, so macOS remembers its drive
  # permission; ad-hoc signing makes every build look like a new app. FINDGOOD_SIGN overrides.
  identity=${FINDGOOD_SIGN:-$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | sed -E 's/.*"(.*)"/\1/' || true)}
  sign() { codesign --force --timestamp=none --sign "${identity:--}" "$@" >/dev/null; }
  sign "$app/Contents/Frameworks/Sparkle.framework"   # inside out: nested code before the app
  [[ -f "$app/Contents/Helpers/findgood" ]] && sign "$app/Contents/Helpers/findgood"
  sign "$app"
fi
if [ "$mode" = "--install" ]; then
  # Swapped in whole, so a copy that is open keeps running and the new one starts next launch.
  rm -rf /Applications/FindGood.app.new /Applications/FindGood.app.old && cp -R "$app" /Applications/FindGood.app.new
  [ -d /Applications/FindGood.app ] && mv /Applications/FindGood.app /Applications/FindGood.app.old
  mv /Applications/FindGood.app.new /Applications/FindGood.app && rm -rf /Applications/FindGood.app.old && echo "Installed /Applications/FindGood.app"
fi
echo "Built $(cd "$(dirname "$app")" && pwd)/$(basename "$app") ($version, build $build)"
if [[ "$mode" == "--preview" ]]; then echo "Preview only: installed app and processing CLI untouched."; fi
