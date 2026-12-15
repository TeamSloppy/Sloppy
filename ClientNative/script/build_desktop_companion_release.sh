#!/usr/bin/env bash
set -euo pipefail

COMPANION_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPANION_ROOT="${SLOPPY_CLIENT_PROJECT_ROOT:-$(cd "$COMPANION_SCRIPT_DIR/.." && pwd)}"
COMPANION_VERSION="${1:-0.1.0}"
COMPANION_OUTPUT="${2:-$COMPANION_ROOT/dist}"
COMPANION_VERSION="${COMPANION_VERSION#v}"
COMPANION_DERIVED_DATA="${COMPANION_DERIVED_DATA:-$COMPANION_ROOT/.build/companion-release-derived-data}"
COMPANION_BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"

command -v xcodegen >/dev/null
command -v xcodebuildmcp >/dev/null
mkdir -p "$COMPANION_OUTPUT"
(cd "$COMPANION_ROOT" && xcodegen generate >&2)
xcodebuildmcp macos build \
    --project-path "$COMPANION_ROOT/SloppyClient.xcodeproj" \
    --scheme SloppyDesktopCompanion --configuration Release \
    --derived-data-path "$COMPANION_DERIVED_DATA" \
    --extra-args CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
      'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
      "MARKETING_VERSION=$COMPANION_VERSION" "CURRENT_PROJECT_VERSION=$COMPANION_BUILD_NUMBER" >&2

COMPANION_APP="$COMPANION_DERIVED_DATA/Build/Products/Release/Sloppy Desktop Companion.app"
# Build tools may exit successfully even when xcodebuild reports failure. Verify the result itself.
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$COMPANION_APP/Contents/Info.plist" | \
    /usr/bin/grep -qx 'team.sloppy.desktop-companion'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$COMPANION_APP/Contents/Info.plist")" == "$COMPANION_VERSION" ]]
lipo "$COMPANION_APP/Contents/MacOS/Sloppy Desktop Companion" -verify_arch arm64 x86_64
[[ -d "$COMPANION_APP/Contents/Frameworks/Sparkle.framework" ]]
"$COMPANION_SCRIPT_DIR/embed_live_engines.sh" "$COMPANION_APP" "$COMPANION_ROOT/.build/live-engines"
"$COMPANION_SCRIPT_DIR/sign_macos_app.sh" "$COMPANION_APP" "${COMPANION_SIGNING_IDENTITY:--}" >&2
LIVE_PRODUCTS="$(dirname "$COMPANION_APP")"
MACOS_SIGNING_IDENTITY="${COMPANION_SIGNING_IDENTITY:--}" "$COMPANION_SCRIPT_DIR/build_live_dock.sh" \
    "$LIVE_PRODUCTS" "$COMPANION_VERSION" "$COMPANION_BUILD_NUMBER" >&2
# Keep the Sparkle update a single app. The separate Live download contains
# both apps so users can install it without the main client.
LIVE_STAGE="$(mktemp -d)"
trap 'rm -rf "$LIVE_STAGE"' EXIT
for APP in "$COMPANION_APP" "$LIVE_PRODUCTS/Sloppy Live.app"; do
    ditto --norsrc --noextattr "$APP" "$LIVE_STAGE/$(basename "$APP")"
    codesign --verify --deep --strict "$LIVE_STAGE/$(basename "$APP")"
done
ditto -c -k --sequesterRsrc "$LIVE_STAGE" "$COMPANION_OUTPUT/SloppyLive-macos-universal-$COMPANION_VERSION.zip"
"$COMPANION_SCRIPT_DIR/package_sparkle_archive.sh" "$COMPANION_APP" "$COMPANION_VERSION" "$COMPANION_OUTPUT"
