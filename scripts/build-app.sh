#!/bin/sh
# Builds build/AudioBot.app, the menu bar app.
# Signs with your "Apple Development" certificate when there is one, so macOS keeps the app's
# permissions (microphone, screen and system audio recording) across rebuilds. Override with
# AUDIOBOT_SIGN_IDENTITY="<name>"; without any identity it is signed ad hoc.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product AudioBot
bin="$(swift build -c release --show-bin-path)/AudioBot"

app=build/AudioBot.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# SwiftPM stamps the binary with its deployment target as the SDK version, so macOS would run
# the app in its older look (on macOS 27 the toolbar's sidebar section there sits 2 pt left of
# the list's divider). Stamp the SDK it was really built with, for the current look.
minos="$(otool -l "$bin" | awk '/LC_BUILD_VERSION/ { found = 1 } found && $1 == "minos" { print $2; exit }')"
vtool -set-build-version macos "$minos" "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$app/Contents/MacOS/AudioBot" "$bin"
cp Sources/AudioBotApp/Info.plist "$app/Contents/Info.plist"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

identity="${AUDIOBOT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')}"
codesign --force --sign "${identity:--}" "$app"
echo "Built $app (signed with ${identity:-ad hoc})"
echo "Run it with: open $app"
