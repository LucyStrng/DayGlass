#!/bin/zsh
# Runs DayGlass with made-up tasks: no permissions, nothing read, nothing saved.
set -e
cd "$(dirname "$0")"
[[ $(uname -m) == arm64 ]] || { echo "DayGlass needs a Mac with Apple silicon."; exit 1; }
(( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || { echo "DayGlass needs macOS 26 or newer."; exit 1; }
xcrun --find swiftc >/dev/null 2>&1 || { echo "Install the Command Line Tools first: xcode-select --install"; exit 1; }
sdks=(/Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk(Nn))
SDK=${sdks[-1]:-$(xcrun --show-sdk-path)}
SDK_VERSION=$(xcrun --sdk "$SDK" --show-sdk-version 2>/dev/null || echo 0)
(( ${SDK_VERSION%%.*} >= 26 )) || { echo "Your Command Line Tools are too old (SDK $SDK_VERSION). Update them in System Settings › Software Update."; exit 1; }
mkdir -p build
swiftc -O -D DEMO -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -parse-as-library \
    Sources/DayGlass/*.swift Demo/*.swift -o build/DayGlassDemo
exec build/DayGlassDemo "$@"
