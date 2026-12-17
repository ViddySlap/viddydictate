#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SWIFTC=/home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc
FRESH="$(mktemp -d /tmp/vdtray-check.XXXXXX)"
trap 'rm -r "$FRESH"' EXIT
export HOME="$FRESH/home"
export TMPDIR="$FRESH/tmp"
mkdir -p "$HOME" "$TMPDIR"
"$SWIFTC" "$ROOT/Sources/App/PasteFallbackModel.swift" "$ROOT/Sources/App/ScreenshotWatcherModel.swift" "$ROOT/Sources/App/ScreenshotTrayModel.swift" "$ROOT/Sources/App/ScreenshotCleanupModel.swift" "$ROOT/Sources/App/ScreenshotFolder.swift" "$ROOT/Sources/App/ScreenshotTrayStateMachine.swift" "$ROOT/scripts/linux-check-tray-state.swift" "$ROOT/scripts/linux-check-tray-main.swift" -o "$FRESH/model-check"
"$FRESH/model-check"
"$SWIFTC" -parse "$ROOT/Sources/App/ScreenshotFolder.swift" "$ROOT/Sources/App/ScreenshotWatcher.swift" "$ROOT/Sources/App/ScreenshotTrayPanel.swift" "$ROOT/Sources/App/ScreenshotTrayController.swift"
"$SWIFTC" -parse "$ROOT/Sources/App/Settings.swift" "$ROOT/Sources/App/SettingsWindow.swift" "$ROOT/Sources/App/AppDelegate.swift"
printf '%s\n' 'PASS Swift parse: AppKit files and integrations'

"$SWIFTC" -parse "$ROOT/Sources/SelfTest/SettingsDefaultsSelfTest.swift"
printf '%s\n' 'PASS folder settings self-test parse'
