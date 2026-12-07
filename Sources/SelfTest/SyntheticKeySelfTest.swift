import Cocoa
import CoreGraphics

enum SyntheticKeySelfTest {
    static func run() -> Bool {
        print("[synthetic-key-selftest] running")
        let reporter = SelfTestReporter()

        // Row 1: the marker is stamped on events built by the one construction site.
        let made = SyntheticKeystroke.make(virtualKey: 8, keyDown: true, flags: .maskCommand)
        let markerSet = made?.getIntegerValueField(.eventSourceUserData) == SyntheticKeystroke.marker
        reporter.record("synthetic keys: the marker is set on an event made by SyntheticKeystroke.make", markerSet)

        // Row 2: source check of the repository copies (no live construction, no event posted).
        let repoRoot = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appDir = repoRoot.appendingPathComponent("Sources").appendingPathComponent("App")
        var swiftFiles: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: appDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                swiftFiles.append(url)
            }
        }
        var totalConstructors = 0
        var synthConstructors = 0
        var synthMarkerWrites = 0
        var targetConstructors = 0
        var targetMakes = 0
        for url in swiftFiles {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            totalConstructors += text.components(separatedBy: "CGEvent(keyboardEventSource").count - 1
            if url.lastPathComponent == "SyntheticKeystroke.swift" {
                synthConstructors = text.components(separatedBy: "CGEvent(keyboardEventSource").count - 1
                synthMarkerWrites = text.components(separatedBy: "setIntegerValueField(.eventSourceUserData").count - 1
            }
            if url.lastPathComponent == "TargetResolver.swift" {
                targetConstructors = text.components(separatedBy: "CGEvent(").count - 1
                targetMakes = text.components(separatedBy: "SyntheticKeystroke.make(").count - 1
            }
        }
        let sourceOK = totalConstructors == 1
            && synthConstructors == 1
            && synthMarkerWrites == 1
            && targetConstructors == 0
            && targetMakes == 8
        reporter.record("synthetic keys: TargetResolver builds every keystroke through SyntheticKeystroke.make", sourceOK)

        // Row 3: an own Cmd+C keyDown while the wakeup is held passes through and fires nothing.
        var countC = 0
        let monitorC = monitorWithChords([("c", 8), ("v", 9)])
        monitorC.onCustomCommand = { _ in countC += 1 }
        holdWakeup(monitorC)
        let ownC = SyntheticKeystroke.make(virtualKey: 8, keyDown: true, flags: .maskCommand)!
        let retC = monitorC.selfTestHandle(type: .keyDown, event: ownC)
        drain()
        reporter.record("synthetic keys: an own Cmd+C keyDown while the wakeup is held passes through and fires nothing",
            retC != nil && countC == 0)

        // Row 4: an own Cmd+V keyDown while the wakeup is held passes through and fires nothing.
        var countV = 0
        let monitorV = monitorWithChords([("c", 8), ("v", 9)])
        monitorV.onCustomCommand = { _ in countV += 1 }
        holdWakeup(monitorV)
        let ownV = SyntheticKeystroke.make(virtualKey: 9, keyDown: true, flags: .maskCommand)!
        let retV = monitorV.selfTestHandle(type: .keyDown, event: ownV)
        drain()
        reporter.record("synthetic keys: an own Cmd+V keyDown while the wakeup is held passes through and fires nothing",
            retV != nil && countV == 0)

        // Row 5: an unmarked C keyDown while the wakeup is held fires the bound custom chord exactly once and is swallowed.
        var countUnmarked = 0
        let monitorUnmarked = monitorWithChords([("c", 8)])
        monitorUnmarked.onCustomCommand = { _ in countUnmarked += 1 }
        holdWakeup(monitorUnmarked)
        let unmarkedC = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)!
        let retUnmarked = monitorUnmarked.selfTestHandle(type: .keyDown, event: unmarkedC)
        drain()
        reporter.record("synthetic keys: an unmarked C keyDown while the wakeup is held fires the bound custom chord exactly once and is swallowed",
            retUnmarked == nil && countUnmarked == 1)

        // Row 6: 50 own Cmd+C keyDowns in a row fire the custom chord zero times.
        var countBurst = 0
        let monitorBurst = monitorWithChords([("c", 8), ("v", 9)])
        monitorBurst.onCustomCommand = { _ in countBurst += 1 }
        holdWakeup(monitorBurst)
        for _ in 0..<50 {
            let ev = SyntheticKeystroke.make(virtualKey: 8, keyDown: true, flags: .maskCommand)!
            _ = monitorBurst.selfTestHandle(type: .keyDown, event: ev)
        }
        drain()
        reporter.record("synthetic keys: 50 own Cmd+C keyDowns in a row fire the custom chord zero times",
            countBurst == 0)

        // Row 7: an own keyUp passes through unchanged.
        let monitorUp = HotkeyMonitor()
        monitorUp.map.wakeup = .regular(keyCode: 42, label: "W")
        let latch = CGEvent(keyboardEventSource: nil, virtualKey: 42, keyDown: true)!
        _ = monitorUp.selfTestHandle(type: .keyDown, event: latch)
        let ownUp = SyntheticKeystroke.make(virtualKey: 42, keyDown: false, flags: [])!
        let retUp = monitorUp.selfTestHandle(type: .keyUp, event: ownUp)
        drain()
        reporter.record("synthetic keys: an own keyUp passes through unchanged", retUp != nil)

        // Row 8: an own keyDown during key capture is not captured and passes through.
        var captured = false
        let monitorCapture = HotkeyMonitor()
        monitorCapture.beginCapture(onCapture: { _ in captured = true }, onCancel: {})
        let ownCapture = SyntheticKeystroke.make(virtualKey: 8, keyDown: true, flags: .maskCommand)!
        let retCapture = monitorCapture.selfTestHandle(type: .keyDown, event: ownCapture)
        drain()
        reporter.record("synthetic keys: an own keyDown during key capture is not captured and passes through",
            retCapture != nil && captured == false)

        // Row 9: an own Cmd+V while paste-restore is armed still triggers the paste-restore observer once and passes through.
        var observed = 0
        let monitorPaste = HotkeyMonitor()
        monitorPaste.pasteRestoreArmed = true
        monitorPaste.onPasteWhileArmed = { observed += 1 }
        let ownPaste = SyntheticKeystroke.make(virtualKey: 9, keyDown: true, flags: .maskCommand)!
        let retPaste = monitorPaste.selfTestHandle(type: .keyDown, event: ownPaste)
        drain()
        reporter.record("synthetic keys: an own Cmd+V while paste-restore is armed still triggers the paste-restore observer once and passes through",
            retPaste != nil && observed == 1)

        // Rows 10 to 12 (VDHISTHK no-shift, reversed by VDLAND1): plain right-Option+H pops the Recent
        // dictations, right-Option+Shift+H opens Settings on the History tab, and Shift never falls back to the
        // plain-H chord. The existing Shift fallback for another command (Shift+P to Cleanup selection) is
        // unchanged.
        func chordFires(keyCode: Int64, shift: Bool) -> (HotkeyCommand?, Bool) {
            var fired: HotkeyCommand?
            let monitor = HotkeyMonitor()
            monitor.onCommand = { fired = $0 }
            holdWakeup(monitor)
            let ev = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
            if shift { ev.flags = .maskShift }
            let swallowed = monitor.selfTestHandle(type: .keyDown, event: ev) == nil
            drain()
            return (fired, swallowed)
        }
        let plainH = chordFires(keyCode: 4, shift: false)
        reporter.record("synthetic keys: plain right-Option+H fires the recent-dictations command and is swallowed",
            plainH.0 == .recentDictations && plainH.1)
        let shiftH = chordFires(keyCode: 4, shift: true)
        reporter.record("synthetic keys: right-Option+Shift+H opens Settings on the History tab and is swallowed",
            shiftH.0 == .history && shiftH.1)
        let shiftP = chordFires(keyCode: 35, shift: true)
        reporter.record("synthetic keys: right-Option+Shift+P still falls back to Cleanup selection",
            shiftP.0 == .cleanupSelection && shiftP.1)

        // VDLAND1 rows: the two H chords resolve through the monitor's real `resolveChord`, and a Shift chord
        // that nobody claims NEVER falls back onto the plain-H chord it would otherwise hit.
        let hRecent = chordFires(keyCode: 4, shift: false)
        reporter.record("land-hotkey-h-is-recent: plain right-Option+H resolves to the Recent dictations pop-up",
            hRecent.0 == .recentDictations && hRecent.1)
        let hHistory = chordFires(keyCode: 4, shift: true)
        reporter.record("land-hotkey-shift-h-is-history: right-Option+Shift+H resolves to History",
            hHistory.0 == .history && hHistory.1)
        var fallbackFired: HotkeyCommand?
        let monitorFallback = HotkeyMonitor()
        monitorFallback.map.bindings[HotkeyCommand.history.rawValue] = .regular(keyCode: 100, label: "F8")
        monitorFallback.onCommand = { fallbackFired = $0 }
        holdWakeup(monitorFallback)
        let shiftHFallbackEvent = CGEvent(keyboardEventSource: nil, virtualKey: 4, keyDown: true)!
        shiftHFallbackEvent.flags = .maskShift
        let shiftHFallbackRet = monitorFallback.selfTestHandle(type: .keyDown, event: shiftHFallbackEvent)
        drain()
        let monitorSource = (try? String(
            contentsOf: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent("Sources/App/HotkeyMonitor.swift", isDirectory: false),
            encoding: .utf8)) ?? ""
        reporter.record("land-shift-h-no-fallback-to-recent: with History off Shift, right-Option+Shift+H does not fall back to the plain-H Recent chord",
            fallbackFired == nil && shiftHFallbackRet != nil
                && monitorSource.contains("if shiftHeld && c == .recentDictations { return nil }")
                && !monitorSource.contains("c == .history"))

        // Row 13 (option-esc, was row 10): a plain Esc (keyCode 53, no modifiers) with a take active does NOT cancel and passes through.
        var plainCancel = 0
        let monitorPlainEsc = HotkeyMonitor()
        monitorPlainEsc.takeActive = true
        monitorPlainEsc.onCancelTake = { plainCancel += 1 }
        let plainEsc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
        let retPlainEsc = monitorPlainEsc.selfTestHandle(type: .keyDown, event: plainEsc)
        drain()
        reporter.record("synthetic keys: plain Esc with a take active does not cancel and passes through",
            retPlainEsc != nil && plainCancel == 0)

        // Row 14 on (VDONEKEY): only the CONFIGURED wakeup makes Esc a take cancel. Each row presses its keys through
        // the tap's own handler, then taps Esc with the flags that hardware would put on it.
        let rightOption = CGEventFlags.maskAlternate.rawValue | 0x40
        let leftOption = CGEventFlags.maskAlternate.rawValue | 0x20
        let rightCommand = CGEventFlags.maskCommand.rawValue | 0x10
        func escTap(wakeup: KeySpec? = nil, modifier: UInt64 = 0, regular: CGKeyCode? = nil,
                    releaseRegular: Bool = false, escFlags: UInt64? = nil) -> (cancels: Int, swallowed: Bool) {
            var cancels = 0
            let monitor = HotkeyMonitor()
            if let wakeup = wakeup { monitor.map.wakeup = wakeup }
            monitor.takeActive = true
            monitor.onCancelTake = { cancels += 1 }
            if modifier != 0 {
                let mod = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
                mod.flags = CGEventFlags(rawValue: modifier)
                _ = monitor.selfTestHandle(type: .flagsChanged, event: mod)
            }
            if let code = regular {
                let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
                _ = monitor.selfTestHandle(type: .keyDown, event: down)
                if releaseRegular {
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)!
                    _ = monitor.selfTestHandle(type: .keyUp, event: up)
                }
            }
            let esc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
            esc.flags = CGEventFlags(rawValue: escFlags ?? modifier)
            let swallowed = monitor.selfTestHandle(type: .keyDown, event: esc) == nil
            drain()
            return (cancels, swallowed)
        }
        let right = escTap(modifier: rightOption)
        reporter.record("synthetic keys: right Option (default wakeup) + Esc with a take active cancels and is swallowed",
            right.swallowed && right.cancels == 1)
        let left = escTap(modifier: leftOption)
        reporter.record("synthetic keys: left Option + Esc with a take active does not cancel and passes through",
            !left.swallowed && left.cancels == 0)
        let command = KeySpec.modifier(mask: 0x10, label: "right \u{2318}")
        let rebound = escTap(wakeup: command, modifier: rightCommand)
        reporter.record("synthetic keys: a rebound modifier wakeup + Esc cancels",
            rebound.swallowed && rebound.cancels == 1)
        let oldKey = escTap(wakeup: command, modifier: rightOption)
        reporter.record("synthetic keys: with a rebound wakeup, Option + Esc passes through",
            !oldKey.swallowed && oldKey.cancels == 0)
        let regularKey = KeySpec.regular(keyCode: 42, label: "W")
        let held = escTap(wakeup: regularKey, regular: 42)
        reporter.record("synthetic keys: a rebound regular-key wakeup held + Esc cancels",
            held.swallowed && held.cancels == 1)
        let released = escTap(wakeup: regularKey, regular: 42, releaseRegular: true)
        reporter.record("synthetic keys: after the regular-key wakeup is released Esc passes through",
            !released.swallowed && released.cancels == 0)
        let lost = escTap(modifier: rightOption, escFlags: 0)
        reporter.record("synthetic keys: a lost wakeup release does not turn a plain Esc into a cancel",
            !lost.swallowed && lost.cancels == 0)
        let untracked = escTap(escFlags: rightOption)
        reporter.record("synthetic keys: Esc flags alone, with the wakeup never seen going down, do not cancel",
            !untracked.swallowed && untracked.cancels == 0)

        // The same Esc on an ask card: the action the flow receives, which a voice answer in progress tells apart.
        func cardEsc(_ modifier: UInt64) -> AskBackKeyAction? {
            var got: AskBackKeyAction?
            let monitor = HotkeyMonitor()
            monitor.askCardActive = true
            monitor.onAskBackKey = { got = $0 }
            let mod = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
            mod.flags = CGEventFlags(rawValue: modifier)
            _ = monitor.selfTestHandle(type: .flagsChanged, event: mod)
            let esc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
            esc.flags = CGEventFlags(rawValue: modifier)
            _ = monitor.selfTestHandle(type: .keyDown, event: esc)
            drain()
            return got
        }
        reporter.record("synthetic keys: on an ask card the wakeup + Esc is wakeup+Esc", cardEsc(rightOption) == .wakeupEsc)
        reporter.record("synthetic keys: on an ask card left Option + Esc is not the card's and passes through",
            cardEsc(leftOption) == nil)
        reporter.record("synthetic keys: on an ask card plain Esc is still plain Esc", cardEsc(0) == .esc)
        var reviewActions: [AskBackKeyAction] = []
        let monitorReview = HotkeyMonitor()
        monitorReview.askReviewActive = true
        monitorReview.takeActive = true
        monitorReview.onAskBackKey = { reviewActions.append($0) }
        let leftEsc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
        leftEsc.flags = CGEventFlags(rawValue: leftOption)
        let retLeftReview = monitorReview.selfTestHandle(type: .keyDown, event: leftEsc)
        drain()
        reporter.record("synthetic keys: left Option + Esc during a review passes through and does not skip it",
            retLeftReview != nil && reviewActions.isEmpty)

        print(reporter.summaryLine(prefix: "[synthetic-key-selftest]"))
        return reporter.passed
    }

    private static func monitorWithChords(_ chords: [(String, Int64)]) -> HotkeyMonitor {
        let monitor = HotkeyMonitor()
        for (id, keyCode) in chords {
            monitor.selfTestInstallCustomChord(id: id, keyCode: keyCode)
        }
        return monitor
    }

    private static func holdWakeup(_ monitor: HotkeyMonitor) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        e.flags = CGEventFlags(rawValue: 0x40)
        _ = monitor.selfTestHandle(type: .flagsChanged, event: e)
    }

    private static func drain() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
}
