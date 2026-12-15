#!/bin/bash
set -euo pipefail

client="$1"
archive="$2"
version="$3"
root="$4"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto -x -k "$archive" "$stage"
mkdir "$root"
stage_app() {
    local source="$1" id="$2"
    local app="$root/$(basename "$source")"
    ditto --norsrc --noextattr "$source" "$app"
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$id" ]]
    [[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]]
    codesign --verify --deep --strict "$app"
}
stage_app "$client" team.sloppy.client
stage_app "$stage/Sloppy Desktop Companion.app" team.sloppy.desktop-companion
stage_app "$stage/Sloppy Live.app" team.sloppy.live
for tool in whisper-cli llama-server; do
    helper="$root/Sloppy Desktop Companion.app/Contents/Helpers/$tool"
    lipo "$helper" -verify_arch arm64 x86_64
    codesign --verify --strict "$helper"
done
