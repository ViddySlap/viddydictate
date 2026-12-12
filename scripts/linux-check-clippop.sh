#!/bin/bash
set -euo pipefail
SWIFTC=/home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d /tmp/vdclippop-check.XXXXXX)"
trap 'rm -r "$OUT"' EXIT
export HOME="$OUT/home" TMPDIR="$OUT/home" XDG_CONFIG_HOME="$OUT/home/.config" XDG_DATA_HOME="$OUT/home/.local/share" XDG_CACHE_HOME="$OUT/home/.cache"; mkdir -p "$HOME"
cp "$ROOT/scripts/linux-check-clippop-main.swift" "$OUT/main.swift"
"$SWIFTC" "$ROOT/Sources/App/HotkeyMap.swift" "$ROOT/Sources/App/RecentClipboardModel.swift" "$OUT/main.swift" -module-cache-path "$OUT/module-cache" -o "$OUT/check"
"$OUT/check"
