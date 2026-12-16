#!/bin/bash
# Exercise the actual menu in a temporary app, without prompting or downloading updates.
set -euo pipefail
cd "$(dirname "$0")/.."

SPARKLE=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64"
if [[ ! -d "$SPARKLE" ]]; then swift package resolve; fi

mkdir -p build
WORK=$(mktemp -d "$PWD/build/.updates.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/UpdaterSmoke.app"
PLIST="$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/"{MacOS,Frameworks}
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
swiftc -swift-version 6 -target arm64-apple-macosx14.0 \
    -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/SpeakEz/AppUpdates.swift Tests/UpdaterSmoke/main.swift \
    -o "$APP/Contents/MacOS/UpdaterSmoke"

# A unique bundle ID isolates Sparkle's saved preferences from the user's app.
plutil -create xml1 "$PLIST"
plutil -insert CFBundleIdentifier -string "dev.speakez.UpdaterSmoke.$(uuidgen)" "$PLIST"
plutil -insert CFBundleExecutable -string UpdaterSmoke "$PLIST"
plutil -insert CFBundlePackageType -string APPL "$PLIST"
plutil -insert CFBundleShortVersionString -string 1.0.0 "$PLIST"
plutil -insert CFBundleVersion -string 10000 "$PLIST"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/UpdaterSmoke" local

plutil -insert SUFeedURL -string https://example.invalid/appcast.xml "$PLIST"
plutil -insert SUPublicEDKey -string "$(cat Resources/SparklePublicKey.txt)" "$PLIST"
plutil -insert SUEnableAutomaticChecks -bool NO "$PLIST"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/UpdaterSmoke" installed

mkdir "$WORK/AppTranslocation"
mv "$APP" "$WORK/AppTranslocation/"
"$WORK/AppTranslocation/UpdaterSmoke.app/Contents/MacOS/UpdaterSmoke" translocated
