#!/bin/zsh
# Runs DayGlass with made-up tasks: no permissions, nothing read, nothing saved.
set -e
cd "$(dirname "$0")"
SDK=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
[[ -z "$SDK" ]] && SDK=$(xcrun --show-sdk-path)
mkdir -p build
swiftc -O -D DEMO -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -parse-as-library \
    Sources/DayGlass/*.swift Demo/*.swift -o build/DayGlassDemo
exec build/DayGlassDemo "$@"
