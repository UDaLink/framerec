#!/usr/bin/env bash
#
# Architectural guard: FrameRecCore must stay platform-neutral and
# FrameRecEngine must stay free of platform frameworks, so a future
# FrameRecPlatformWin can be dropped in behind the same protocols.
#
# This runs in CI and in `make lint`. A failing check is never "just a warning":
# the moment Core imports AppKit, the cross-platform seam is gone.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
fail=0

framework_pattern='^[[:space:]]*import[[:space:]]+(AppKit|SwiftUI|UIKit|AVFoundation|AVKit|AVFAudio|CoreMedia|CoreVideo|ScreenCaptureKit|Metal|MetalKit|VideoToolbox|AudioToolbox|CoreAudio|Carbon|ServiceManagement)\b'

for package in FrameRecCore FrameRecEngine; do
    dir="$root/Packages/$package/Sources"
    [ -d "$dir" ] || { echo "check-core-purity: missing $dir"; exit 1; }
    hits="$(grep -RInE "$framework_pattern" "$dir" || true)"
    if [ -n "$hits" ]; then
        echo "error: $package imports a platform framework:"
        echo "$hits"
        fail=1
    fi
done

# FrameRecEngine may only depend on FrameRecCore.
if grep -q 'FrameRecPlatformMac\|FrameRecUI' "$root/Packages/FrameRecEngine/Package.swift"; then
    echo "error: FrameRecEngine depends on a higher layer"
    fail=1
fi

# FrameRecCore must not depend on any other FrameRec package.
if grep -q 'FrameRecEngine\|FrameRecPlatformMac\|FrameRecUI' "$root/Packages/FrameRecCore/Package.swift"; then
    echo "error: FrameRecCore depends on a higher layer"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo ""
    echo "The layering rule is documented in docs/adr/0005-core-purity.md."
    exit 1
fi

echo "check-core-purity: ok"
