#!/bin/bash
# Builds a distributable zip of speakEZ.app.
#
# With a "Developer ID Application" identity installed this signs properly
# and (with NOTARY_PROFILE set to a notarytool keychain profile) notarizes.
# Without one the zip retains the local build signature for testing only.
set -euo pipefail
cd "$(dirname "$0")/.."

./Scripts/bundle.sh release

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/speakEZ.app/Contents/Info.plist)
ZIP="build/speakEZ-${VERSION}.zip"

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}')
if [[ -n "${NOTARY_PROFILE:-}" && -z "$IDENTITY" ]]; then
    echo "Cannot notarize without a Developer ID Application signing identity." >&2
    exit 1
fi
if [[ -n "${IDENTITY}" ]]; then
    echo "Signing with: ${IDENTITY}"
    codesign --force --options runtime --timestamp \
        --entitlements Resources/speakEZ.entitlements \
        --sign "${IDENTITY}" build/speakEZ.app
fi

codesign --verify --strict build/speakEZ.app
ditto -c -k --keepParent build/speakEZ.app "$ZIP"

if [[ -n "${IDENTITY}" && -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple build/speakEZ.app
    xcrun stapler validate build/speakEZ.app
    spctl --assess --type execute build/speakEZ.app
    ditto -c -k --keepParent build/speakEZ.app "$ZIP"
else
    echo "Local candidate only. Notarize and staple the app before distributing this build." >&2
fi

echo "Release artifact: $ZIP"
shasum -a 256 "$ZIP"
