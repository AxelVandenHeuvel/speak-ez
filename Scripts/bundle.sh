#!/bin/bash
# Builds a local app by default. Scripts/release.sh supplies the signing identity
# and public update key when creating a distributable build.
# Usage: Scripts/bundle.sh [debug|release] [output-path.app]
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "$*" >&2; exit 1; }

CONF="${1:-release}"
[[ "$CONF" == debug || "$CONF" == release ]] || fail "Expected debug or release."

VERSION=$(cat VERSION)
# Reserve two digits each for minor and patch, so 0.1.10 sorts after 0.1.9.
[[ "$VERSION" =~ ^(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$ ]] \
    || fail "VERSION must contain major.minor.patch with minor and patch under 100."
BUILD=$((BASH_REMATCH[1] * 10000 + BASH_REMATCH[2] * 100 + BASH_REMATCH[3]))
(( BUILD > 0 )) || fail "The build version must be positive."

IDENTITY="${SPEAKEZ_SIGN_IDENTITY:-}"
PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
FEED="${SPARKLE_FEED_URL:-https://speakez.live/appcast.xml}"
if [[ -n "$IDENTITY" || -n "$PUBLIC_KEY" ]]; then
    [[ -n "$IDENTITY" && "$CONF" == release ]] || fail "Update-enabled builds require a release signing identity."
    [[ "$PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "Expected a base64-encoded Sparkle public key."
    [[ "$FEED" =~ ^https://[a-zA-Z0-9.-]+/[^[:space:]]+$ ]] || fail "Sparkle requires an HTTPS appcast URL."
    NAME="speakEZ"
    BUNDLE_ID="dev.speakez.SpeakEz"
    SCHEME="speakez"
else
    # A local signing certificate cannot satisfy the release's saved privacy
    # grants. Give source builds their own entry and URL handler.
    NAME="speakEZ Dev"
    BUNDLE_ID="dev.speakez.SpeakEz.dev"
    SCHEME="speakez-dev"
fi

OUTPUT="${2:-build/$NAME.app}"
[[ $# -le 2 && "$(basename "$OUTPUT")" == "$NAME.app" ]] || fail "Expected an output path ending in $NAME.app."
if [[ -e "$OUTPUT" && ! -f "$OUTPUT/Contents/MacOS/speakEZ" ]]; then
    fail "Refusing to replace a directory that is not a speakEZ build."
fi

swift build -c "$CONF" --arch arm64
BIN_PATH=$(swift build -c "$CONF" --arch arm64 --show-bin-path)

# Finish and verify the entire bundle before replacing an existing build.
mkdir -p "$(dirname "$OUTPUT")"
STAGE=$(mktemp -d "$(dirname "$OUTPUT")/.bundle.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
mkdir -p "$APP/Contents/"{MacOS,Frameworks,Resources}
EXECUTABLE="$APP/Contents/MacOS/speakEZ"
cp "$BIN_PATH/SpeakEz" "$EXECUTABLE"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"

# SwiftPM's command-line build also searches the local build directory.
# A distributed app must resolve Sparkle from its own Frameworks folder.
codesign --remove-signature "$EXECUTABLE"
while IFS= read -r path; do
    case "$path" in
        @executable_path/../Frameworks|/usr/lib/swift) ;;
        *) install_name_tool -delete_rpath "$path" "$EXECUTABLE" ;;
    esac
done < <(otool -l "$EXECUTABLE" | awk '
    /cmd LC_RPATH/ {
        getline; getline
        sub(/^ *path /, "")
        sub(/ \(offset [0-9]+\)$/, "")
        print
    }')

FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$BIN_PATH/Sparkle.framework" "$FRAMEWORK"
# This non-sandboxed app uses Sparkle's direct installer and downloader.
for folder in XPCServices Headers PrivateHeaders Modules; do
    rm -rf "$FRAMEWORK/$folder" "$FRAMEWORK/Versions/Current/$folder"
done

PLIST="$APP/Contents/Info.plist"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>${BUNDLE_ID}</string>
	<key>CFBundleName</key>
	<string>${NAME}</string>
	<key>CFBundleDisplayName</key>
	<string>${NAME}</string>
	<key>CFBundleExecutable</key>
	<string>speakEZ</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${BUILD}</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLName</key>
			<string>${BUNDLE_ID}</string>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>${SCHEME}</string>
			</array>
		</dict>
	</array>
	<key>NSMicrophoneUsageDescription</key>
	<string>speakEZ records your voice while the trigger key is held so it can transcribe it into text. Audio never leaves this Mac.</string>
	<key>NSHumanReadableCopyright</key>
	<string>MIT licensed open source software.</string>
</dict>
</plist>
PLIST

if [[ -n "$IDENTITY" ]]; then
    plutil -insert SUFeedURL -string "$FEED" "$PLIST"
    plutil -insert SUPublicEDKey -string "$PUBLIC_KEY" "$PLIST"
    for option in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
        plutil -insert "$option" -bool YES "$PLIST"
    done
    for option in SUEnableAutomaticChecks SUAutomaticallyUpdate SUEnableSystemProfiling SUAllowsPackageUpdates; do
        plutil -insert "$option" -bool NO "$PLIST"
    done
    SIGN=(--force --sign "$IDENTITY" --options runtime --timestamp)
    codesign "${SIGN[@]}" "$FRAMEWORK/Versions/Current/Autoupdate"
    codesign "${SIGN[@]}" "$FRAMEWORK/Versions/Current/Updater.app"
    codesign "${SIGN[@]}" "$FRAMEWORK"
    codesign "${SIGN[@]}" --entitlements Resources/speakEZ.entitlements "$APP"
else
    # Keep local permission grants stable when a development identity exists.
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '
        /"speakEZ Dev"/ {local = $2}
        /"Apple Development:/ && !apple {apple = $2}
        END {print local ? local : apple}')
    if [[ -z "$IDENTITY" ]]; then
        echo "Using ad-hoc signing. macOS may re-ask for permissions after each rebuild."
        IDENTITY=-
    fi
    codesign --force --sign "$IDENTITY" "$FRAMEWORK"
    codesign --force --sign "$IDENTITY" "$APP"
fi

codesign --verify --deep --strict "$APP"
if [[ -e "$OUTPUT" ]]; then
    mv "$OUTPUT" "$STAGE/previous.app"
fi
mv "$APP" "$OUTPUT"
echo "Built $OUTPUT ($VERSION, build $BUILD)"
