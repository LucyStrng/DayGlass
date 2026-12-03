#!/bin/zsh
# Builds DayGlass.app, installs it to /Applications and (re)starts it.
# Uses swiftc directly: SwiftPM in the current Command Line Tools is broken, and the newest SDK
# there is ahead of the compiler, so we pick the newest macOS 26 SDK explicitly.
set -e
cd "$(dirname "$0")"

SDK=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
[[ -z "$SDK" ]] && SDK=$(xcrun --show-sdk-path)

APP=build/DayGlass.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -parse-as-library \
    Sources/DayGlass/*.swift -o "$APP/Contents/MacOS/DayGlass"
cp Resources/Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"

pkill -x DayGlass 2>/dev/null || true
rm -rf /Applications/DayGlass.app
cp -R "$APP" /Applications/
open /Applications/DayGlass.app
echo "DayGlass installed to /Applications and started."
