#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d /private/tmp/scapare-pin-tests.XXXXXX)
trap 'rm -rf "$work"' EXIT
sources=(PinManager PinStore ImageInputs Helpers ClipboardText InteractionState Annotation PixelRaster ScrollMatcher ScrollRegistration ScrollFixedSidebar)
inputs=()
for name in "${sources[@]}"; do inputs+=("Scapare/$name.swift"); done
xcrun swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
    -target "$(uname -m)-apple-macos14.0" -module-cache-path /private/tmp/scapare-regression-module-cache \
    "${inputs[@]}" Tests/PinRollover/*.swift -o "$work/PinRolloverTests"
"$work/PinRolloverTests" "$work"
