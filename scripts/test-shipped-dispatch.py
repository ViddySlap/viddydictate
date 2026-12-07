#!/usr/bin/env python3
"""The shipped app's startup dispatch must reject a test-only flag before it touches anything.

Python 3 standard library plus `swiftc`; no AppKit, no app build, no real defaults or Keychain. It compiles
the real `Sources/App/main.swift`, without SELFTEST, against stand-ins that print every defaults, Keychain,
theme and app call, then runs it with each argument list. Every row is named `shipped-dispatch:`.

usage: test-shipped-dispatch.py [path/to/main.swift]
"""

import os
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROBE = "--capture-exclusion-probe"
THEME = "--emit-theme-css"

STAND = r'''import Foundation
func touch(_ what: String) { print("TOUCH \(what)"); fflush(stdout) }
struct StubException {
    struct Name { let rawValue = "" }
    let name = Name()
    let reason: String? = nil
    let callStackSymbols: [String] = []
}
func NSSetUncaughtExceptionHandler(_ handler: (StubException) -> Void) {}
enum Log {
    static func rotateIfNeeded() {}
    static func write(_ message: String) {}
}
enum Settings {
    static func registerDefaults() { touch("defaults-register") }
    static func migrateLegacyDefaultsDomainIfNeeded() { touch("defaults-migrate") }
}
enum SecretStore {
    enum Key { case geminiAPIKey }
    static func migrateLegacyItemsIfNeeded() { touch("keychain-migrate") }
    static func runSetFromStdin(_ key: Key) -> Int32 { touch("key-set"); return 0 }
    static func runStatus(_ key: Key) -> Int32 { touch("key-status"); return 0 }
    static func runClear(_ key: Key) -> Int32 { touch("key-clear"); return 0 }
}
enum Phosphor { static func emitThemeCSS() -> String { "theme-css" } }
final class AppDelegate {}
final class NSApplication {
    enum ActivationPolicy { case accessory }
    static let shared = NSApplication()
    var delegate: AppDelegate?
    func setActivationPolicy(_ policy: ActivationPolicy) {}
    func run() { touch("app-run") }
}
'''

MIGRATED = ["defaults-migrate", "keychain-migrate", "defaults-register"]


def main():
    source = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "Sources", "App", "main.swift")
    swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not swiftc:
        print("shipped-dispatch: FAIL no swiftc (set SWIFTC)")
        return 1
    failed = 0
    with tempfile.TemporaryDirectory(prefix="vd-shipped-dispatch-") as work:
        text = open(source, encoding="utf-8").read()
        if text.count("import Cocoa\n") != 1:
            print("shipped-dispatch: FAIL main.swift no longer imports Cocoa exactly once")
            return 1
        with open(os.path.join(work, "main.swift"), "w", encoding="utf-8") as out:
            out.write(text.replace("import Cocoa\n", "import Foundation\n"))
        with open(os.path.join(work, "Stand.swift"), "w", encoding="utf-8") as out:
            out.write(STAND)
        binary = os.path.join(work, "dispatch")
        built = subprocess.run(
            [swiftc, "-swift-version", "5", "-module-cache-path", os.path.join(work, "cache"),
             os.path.join(work, "main.swift"), os.path.join(work, "Stand.swift"), "-o", binary],
            capture_output=True, text=True)
        if built.returncode != 0:
            print("shipped-dispatch: FAIL does not compile\n" + built.stderr)
            return 1

        def row(name, args, code, touched, rejected=None):
            nonlocal failed
            ran = subprocess.run([binary] + args, capture_output=True, text=True, timeout=60,
                                 stdin=subprocess.DEVNULL)
            seen = [line[6:] for line in ran.stdout.splitlines() if line.startswith("TOUCH ")]
            message = ("" if rejected is None else
                       "[viddydictate] %s: this test/probe flag moved to build/ViddyDictateTests.app "
                       "— run it there, not the shipped app\n" % rejected)
            ok = ran.returncode == code and seen == touched and ran.stderr == message
            if rejected is not None:
                ok = ok and ran.stdout == ""
            failed += not ok
            print("  [%s] shipped-dispatch: %s: exit=%d touched=%s" %
                  ("ok " if ok else "FAIL", name, ran.returncode, seen))

        probe = [PROBE, "unused-dir", "--real-hud", "--deck", "off"]
        row("the probe flag is rejected and writes nothing", probe, 2, [], PROBE)
        row("the probe flag before the theme flag is rejected", probe + [THEME], 2, [], PROBE)
        row("the probe flag after the theme flag is rejected", [THEME] + probe, 2, [], PROBE)
        for flag in ["--list-selftest-flags", "--history-selftest", "--audio-retention-deadlock-child",
                     "--cloud-drain-deadlock-child", "--hang-watchdog-abort-proof"]:
            row("%s with a maintenance flag is rejected" % flag, ["--set-gemini-key", flag], 2, [], flag)
        row("the theme flag alone only registers defaults and prints", [THEME], 0, ["defaults-register"])
        row("a normal launch migrates, registers and runs", [], 0, MIGRATED + ["app-run"])
        for flag, call in [("--set-gemini-key", "key-set"), ("--gemini-key-status", "key-status"),
                           ("--clear-gemini-key", "key-clear")]:
            row("%s behaves as before" % flag, [flag], 0, MIGRATED + [call])
    print("shipped-dispatch ok=%s failed=%d" % (str(failed == 0).lower(), failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
