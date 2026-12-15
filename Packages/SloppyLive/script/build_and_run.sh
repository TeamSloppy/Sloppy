#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-run}
case "$mode" in
    run|--verify|--debug|--logs|--telemetry) ;;
    *) echo "usage: $0 [--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
app="$PWD/.build/Sloppy Live.app"
binary="$app/Contents/MacOS/SloppyLivePreview"
swift build -c release --product sloppy-live
build=$(swift build -c release --show-bin-path)
# Only replace this package's demo, never a form session or the desktop companion.
for pid in $(pgrep -x SloppyLivePreview || true); do
    if [[ "$(ps -p "$pid" -o comm=)" == "$binary" ]]; then
        kill "$pid" || true
    fi
done
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp ../../ClientNative/Sources/SloppyClientUI/Resources/Bots/bot-square.png "$app/Contents/Resources/"
cp "$build/sloppy-live" "$binary"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Sloppy Live</string>
<key>CFBundleIdentifier</key><string>local.sloppy.LivePreview</string>
<key>CFBundleExecutable</key><string>SloppyLivePreview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
if [[ "$mode" == --debug ]]; then exec lldb -- "$binary" demo; fi
/usr/bin/open -n "$app"
case "$mode" in
    --verify) sleep 1; pgrep -x SloppyLivePreview ;;
    --logs|--telemetry) /usr/bin/log stream --info --style compact --predicate 'process == "SloppyLivePreview"' ;;
esac
