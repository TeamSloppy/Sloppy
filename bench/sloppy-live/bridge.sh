#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O -swift-version 6 -module-cache-path "$work/cache" -emit-module -emit-library -module-name Protocols \
    Sources/Protocols/JSONValue{,+Accessors}.swift -o "$work/libProtocols.dylib"
swiftc -O -swift-version 6 -module-cache-path "$work/cache" -I "$work" -L "$work" -lProtocols \
    Sources/sloppy/Utils/PlatformContinuation.swift Sources/sloppy/Tools/DesktopComputerBridgeService.swift \
    bench/sloppy-live/BridgeBenchmark.swift -o "$work/bridge"
"$work/bridge"
