#!/bin/zsh
# Optional: builds the WhatsApp bridge DayGlass reads from (needs Go: `brew install go`).
# Source: https://github.com/verygoodplugins/whatsapp-mcp (MIT). Your messages stay on this Mac,
# in ~/Library/Application Support/DayGlass/whatsapp/store. Afterwards pair your phone in DayGlass:
# ⋯ › WhatsApp › "Mit dem Handy koppeln (QR-Code) …"
set -euo pipefail

COMMIT=b25040985b0e72d87d091d83d0bb64ff7d78eba8
WHATSMEOW=v0.0.0-20261127144454-3fe87b230cba
DEST="$HOME/Library/Application Support/DayGlass"

command -v go >/dev/null || { echo "Go is missing: brew install go"; exit 1; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

git init --quiet "$WORK/src"
cd "$WORK/src"
git fetch --quiet --depth 1 https://github.com/verygoodplugins/whatsapp-mcp.git "$COMMIT"
git checkout --quiet FETCH_HEAD
cd whatsapp-bridge
# WhatsApp rejects outdated clients, so use a newer whatsmeow than the bridge pins.
go get "go.mau.fi/whatsmeow@${WHATSMEOW_VERSION:-$WHATSMEOW}"
go mod tidy
# Same reason as in build.sh: the newest SDK can be ahead of the linker.
SDK=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1 || true)
[[ -n "$SDK" ]] && export SDKROOT="$SDK"
mkdir -p "$DEST/bin" "$DEST/whatsapp/store"
go build -o "$DEST/bin/whatsapp-bridge" .
echo "Installed. Pair your phone in DayGlass: ⋯ › WhatsApp › Mit dem Handy koppeln"
