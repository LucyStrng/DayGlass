#!/bin/zsh
# Builds DayGlass.app, installs it to /Applications and (re)starts it.
# Uses swiftc directly: SwiftPM in the current Command Line Tools is broken, and the newest SDK
# there is ahead of the compiler, so we pick the newest macOS 26 SDK explicitly.
set -e
cd "$(dirname "$0")"

[[ $(uname -m) == arm64 ]] || { echo "DayGlass needs a Mac with Apple silicon."; exit 1; }
(( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || { echo "DayGlass needs macOS 26 or newer."; exit 1; }
xcrun --find swiftc >/dev/null 2>&1 || { echo "Install the Command Line Tools first: xcode-select --install"; exit 1; }
sdks=(/Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk(Nn))
SDK=${sdks[-1]:-$(xcrun --show-sdk-path)}
SDK_VERSION=$(xcrun --sdk "$SDK" --show-sdk-version 2>/dev/null || echo 0)
(( ${SDK_VERSION%%.*} >= 26 )) || { echo "Your Command Line Tools are too old (SDK $SDK_VERSION). Update them in System Settings › Software Update."; exit 1; }

BUILD_DIR="${TMPDIR:-/tmp}/DayGlass-build"
APP="$BUILD_DIR/DayGlass.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -parse-as-library \
    Sources/DayGlass/*.swift -o "$APP/Contents/MacOS/DayGlass"
cp Resources/Info.plist "$APP/Contents/"
mkdir -p "$APP/Contents/Resources"
cp scripts/install-whatsapp.sh "$APP/Contents/Resources/"
xattr -cr "$APP"
codesign --force --sign - "$APP"

pkill -x DayGlass 2>/dev/null || true
rm -rf /Applications/DayGlass.app
ditto --norsrc "$APP" /Applications/DayGlass.app
open /Applications/DayGlass.app
echo "DayGlass installed to /Applications and started."
