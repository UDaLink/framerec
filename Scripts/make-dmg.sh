#!/usr/bin/env bash
#
# Builds a distributable DMG from an archived app.
#
# Signing ladder, in order of preference:
#   1. Developer ID + notarisation, when the APPLE_ID/TEAM_ID/NOTARY_PASSWORD
#      environment variables are present (CI release job).
#   2. Developer ID signature only, when an identity is in the keychain.
#   3. Ad-hoc signature. The DMG still runs after the user clears the
#      quarantine attribute; the README documents the one-line command.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' "$root/project.yml")"
version="${version:-0.0.0}"
archive="${1:-$root/.build/xcode/FrameRec.xcarchive}"
app="$archive/Products/Applications/FrameRec.app"
dist="$root/dist"
dmg="$dist/FrameRec-$version.dmg"

[ -d "$app" ] || { echo "error: no app at $app (run 'make archive' first)"; exit 1; }

mkdir -p "$dist"
staging="$(mktemp -d)"
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"

identity="${SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi

if [ -n "$identity" ]; then
    echo "signing with: $identity"
    codesign --force --deep --options runtime --timestamp --sign "$identity" "$staging/FrameRec.app"
else
    echo "signing with: ad-hoc (no Developer ID found)"
    codesign --force --deep --sign - "$staging/FrameRec.app"
fi

rm -f "$dmg"
hdiutil create -volname "FrameRec" -srcfolder "$staging" -ov -format UDZO "$dmg" >/dev/null
rm -rf "$staging"

if [ -n "${APPLE_ID:-}" ] && [ -n "${TEAM_ID:-}" ] && [ -n "${NOTARY_PASSWORD:-}" ]; then
    echo "notarising…"
    xcrun notarytool submit "$dmg" \
        --apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$NOTARY_PASSWORD" --wait
    xcrun stapler staple "$dmg"
    echo "notarised: $dmg"
else
    echo "skipped notarisation (APPLE_ID / TEAM_ID / NOTARY_PASSWORD not set)"
fi

echo "$dmg"
