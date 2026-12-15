#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
root="${SLOPPY_CLIENT_PROJECT_ROOT:-$(cd "$script_dir/.." && pwd)}"
products="${1:?expected a products directory}"
version="${2:?expected a version}"
build_number="${3:-1}"
identity="${MACOS_SIGNING_IDENTITY:--}"
app="$products/Sloppy Live.app"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
[[ "$version" =~ ^[0-9A-Za-z.+-]+$ && "$build_number" =~ ^[0-9]+$ ]]
if [[ "$identity" == "auto" ]]; then
    team="$(awk '/DEVELOPMENT_TEAM:/ { print $2; exit }' "$root/project.yml")"
    identity="$(security find-identity -v -p codesigning | awk -v team="$team" '/"Developer ID Application:/ && index($0, "(" team ")") {print $2; exit}')"
    identity="${identity:--}"
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
parts=()
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 6 -target "$arch-apple-macosx26.0" \
        "$root/Sources/SloppyLiveDock/main.swift" -o "$scratch/$arch"
    parts+=("$scratch/$arch")
done
xcrun lipo -create "${parts[@]}" -output "$app/Contents/MacOS/SloppyLive"
cp "$root/SupportingFiles/SloppyLive/Live.icns" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Sloppy Live</string>
<key>CFBundleDisplayName</key><string>Sloppy Live</string>
<key>CFBundleIdentifier</key><string>team.sloppy.live</string>
<key>CFBundleExecutable</key><string>SloppyLive</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Live.icns</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build_number</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
PLIST
options=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
    options+=(--options runtime)
    if [[ "${LIVE_LOCAL_SIGNING:-0}" == 1 ]]; then options+=(--timestamp=none); else options+=(--timestamp); fi
fi
codesign "${options[@]}" "$app"
codesign --verify --strict "$app"
xcrun lipo "$app/Contents/MacOS/SloppyLive" -verify_arch arm64 x86_64
echo "$app"
