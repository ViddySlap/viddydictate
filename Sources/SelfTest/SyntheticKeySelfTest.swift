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
        func cardEsc(_ modifier: UInt64) -> (action: AskBackKeyAction?, passed: Bool) {
            var got: AskBackKeyAction?
            let monitor = HotkeyMonitor()
            monitor.askCardActive = true
            monitor.onAskBackKey = { got = $0 }
            let mod = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
            mod.flags = CGEventFlags(rawValue: modifier)
            _ = monitor.selfTestHandle(type: .flagsChanged, event: mod)
            let esc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
            esc.flags = CGEventFlags(rawValue: modifier)
            let passed = monitor.selfTestHandle(type: .keyDown, event: esc) != nil
            drain()
            return (got, passed)
        }
        reporter.record("synthetic keys: on an ask card the wakeup + Esc is wakeup+Esc", cardEsc(rightOption).action == .wakeupEsc)
        let foreignCardEsc = cardEsc(leftOption)
        reporter.record("synthetic keys: on an ask card left Option + Esc is not the card's and passes through",
            foreignCardEsc.action == nil && foreignCardEsc.passed)
        reporter.record("synthetic keys: on an ask card plain Esc is still plain Esc", cardEsc(0).action == .esc)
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

        heldStateRows(reporter)
        owedReleaseRows(reporter)
        deferredRebindRows(reporter)
        cardKeyWakeupRows(reporter)

        print(reporter.summaryLine(prefix: "[synthetic-key-selftest]"))
        return reporter.passed
    }

    @discardableResult
    private static func send(_ monitor: HotkeyMonitor, _ type: CGEventType, code: CGKeyCode = 0,
                             flags: UInt64 = 0, settle: Bool = true) -> Bool {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type != .keyUp)!
        e.flags = CGEventFlags(rawValue: flags)
        let swallowed = monitor.selfTestHandle(type: type, event: e) == nil
        if settle { drain() }   // a capture's callback (the rebind) is delivered on main, as in the app
        return swallowed
    }

    /// A monitor with a take active that logs wakeup presses, releases and take cancels.
    private final class Rig {
        let monitor = HotkeyMonitor()
        var log: [String] = []
        init(wakeup: KeySpec? = nil) {
            if let wakeup = wakeup { monitor.map.wakeup = wakeup }
            monitor.takeActive = true
            monitor.onRightOptionDown = { [unowned self] in log.append("down") }
            monitor.onRightOptionUp = { [unowned self] in log.append("up") }
            monitor.onCancelTake = { [unowned self] in log.append("cancel") }
        }
        /// Esc with `flags`: (swallowed, cancels it caused).
        func esc(_ flags: UInt64) -> (swallowed: Bool, cancels: Int) {
            let before = log.filter { $0 == "cancel" }.count
            let swallowed = send(monitor, .keyDown, code: 53, flags: flags)
            return (swallowed, log.filter { $0 == "cancel" }.count - before)
        }
        func capture(into assign: Bool = false) {
            monitor.beginCapture(onCapture: { [unowned self] in if assign { monitor.map.wakeup = $0 } },
                                 onCancel: {})
        }
    }

    /// The wakeup's held state: across a Settings key capture, with both Options down, and per modifier family.
    private static func heldStateRows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040, left: UInt64 = 0x80020, both: UInt64 = 0x80060

        let m1 = Rig()
        send(m1.monitor, .flagsChanged, flags: right)
        send(m1.monitor, .flagsChanged, flags: both)
        m1.capture()
        send(m1.monitor, .flagsChanged, flags: left)
        send(m1.monitor, .keyDown, code: 53, flags: left)
        send(m1.monitor, .keyUp, code: 53, flags: left)
        let m1Esc = m1.esc(left)
        reporter.record("capture-release: a wakeup released during a key capture is not held after it (left Option + Esc passes)",
            !m1Esc.swallowed && m1Esc.cancels == 0)

        let m4 = Rig()
        m4.capture()
        send(m4.monitor, .flagsChanged, flags: right)
        let m4Esc = m4.esc(right)
        reporter.record("capture-hold: a wakeup pressed during a key capture and still held + Esc cancels",
            m4Esc.swallowed && m4Esc.cancels == 1)
        send(m4.monitor, .flagsChanged, flags: 0)
        reporter.record("capture-quiet: a wakeup press taken by a capture sends no press and no release",
            m4.log == ["cancel"])
        send(m4.monitor, .flagsChanged, flags: right)
        send(m4.monitor, .flagsChanged, flags: 0)
        reporter.record("capture-quiet: the next wakeup press and release are sent as usual",
            m4.log == ["cancel", "down", "up"])

        let backslash = KeySpec.regular(keyCode: 42, label: "\\")
        let regularReleased = Rig(wakeup: backslash)
        send(regularReleased.monitor, .keyDown, code: 42)
        regularReleased.capture()
        send(regularReleased.monitor, .keyUp, code: 42)
        send(regularReleased.monitor, .keyDown, code: 53)
        let releasedEsc = regularReleased.esc(0)
        reporter.record("capture-release: a regular-key wakeup released during a capture is not held after it",
            !releasedEsc.swallowed && releasedEsc.cancels == 0)

        let rebound = Rig()
        rebound.capture(into: true)
        send(rebound.monitor, .keyDown, code: 40)
        let reboundEsc = rebound.esc(0)
        let repeatTaken = send(rebound.monitor, .keyDown, code: 40)
        let upTaken = send(rebound.monitor, .keyUp, code: 40)
        reporter.record("capture-rebind: a newly captured regular wakeup still held + Esc cancels",
            reboundEsc.swallowed && reboundEsc.cancels == 1)
        reporter.record("capture-rebind: the rest of that press never types and sends no press or release",
            repeatTaken && upTaken && rebound.log == ["cancel"])
        let afterUp = rebound.esc(0)
        reporter.record("capture-rebind: after its release Esc passes through",
            !afterUp.swallowed && afterUp.cancels == 0)

        let newModifier = Rig()
        newModifier.capture(into: true)
        let rightCommandHeld = CGEventFlags.maskCommand.rawValue | 0x10
        send(newModifier.monitor, .flagsChanged, flags: rightCommandHeld)
        let newModifierEsc = newModifier.esc(rightCommandHeld)
        send(newModifier.monitor, .flagsChanged, flags: 0)
        reporter.record("capture-rebind: a newly captured modifier wakeup still held + Esc cancels, and its release is not sent",
            newModifierEsc.swallowed && newModifierEsc.cancels == 1 && newModifier.log == ["cancel"])

        let letGo = Rig()
        letGo.capture(into: true)
        // No drain between the two: the key-up reaches the tap before the captured binding is applied.
        send(letGo.monitor, .keyDown, code: 40, settle: false)
        send(letGo.monitor, .keyUp, code: 40, settle: false)
        drain()
        let letGoEsc = letGo.esc(0)
        reporter.record("capture-rebind: a newly captured regular wakeup already released is not held",
            !letGoEsc.swallowed && letGoEsc.cancels == 0)

        for (order, first) in [("right then left", right), ("left then right", left)] {
            for (released, remaining, cancels) in [("left", right, true), ("right", left, false)] {
                let rig = Rig()
                send(rig.monitor, .flagsChanged, flags: first)
                send(rig.monitor, .flagsChanged, flags: both)
                let withBoth = rig.esc(both)
                send(rig.monitor, .flagsChanged, flags: remaining)
                let after = rig.esc(remaining)
                reporter.record("both-options: \(order), release \(released): Esc cancels with both and \(cancels ? "still cancels" : "then passes")",
                    withBoth.swallowed && withBoth.cancels == 1
                        && after.swallowed == cancels && after.cancels == (cancels ? 1 : 0))
            }
        }

        let option = CGEventFlags.maskAlternate.rawValue, command = CGEventFlags.maskCommand.rawValue
        let control = CGEventFlags.maskControl.rawValue, shift = CGEventFlags.maskShift.rawValue
        let fn = CGEventFlags.maskSecondaryFn.rawValue
        let families: [(String, Int64, UInt64)] = [
            ("right Option", 0x40, option), ("left Option", 0x20, option),
            ("right Command", 0x10, command), ("left Command", 0x08, command),
            ("right Control", 0x2000, control), ("left Control", 0x01, control),
            ("right Shift", 0x04, shift), ("left Shift", 0x02, shift), ("fn", 0x800000, fn)]
        for (name, mask, family) in families {
            let rig = Rig(wakeup: .modifier(mask: mask, label: name))
            let held = UInt64(mask) | family
            send(rig.monitor, .flagsChanged, flags: held)
            let present = rig.esc(held)
            let absent = rig.esc(0)
            let unrelated = rig.esc(family == command ? control : command)
            reporter.record("family: \(name) wakeup + Esc cancels only while the event carries its flag",
                present.swallowed && present.cancels == 1
                    && !absent.swallowed && absent.cancels == 0
                    && !unrelated.swallowed && unrelated.cancels == 0)
        }
    }

    /// A wakeup press that was sent on gets its release sent, whatever a capture or a rebind did meanwhile.
    private static func owedReleaseRows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040, left: UInt64 = 0x80020
        let shift = CGEventFlags.maskShift.rawValue | 0x04
        let backslash = KeySpec.regular(keyCode: 42, label: "\\")

        let rebound = Rig()
        send(rebound.monitor, .flagsChanged, flags: right)
        rebound.capture(into: true)
        send(rebound.monitor, .flagsChanged, flags: right | shift)
        send(rebound.monitor, .flagsChanged, flags: right)   // bare Shift is captured on its release
        let stillOwed = rebound.log == ["down"]
        send(rebound.monitor, .flagsChanged, flags: 0)
        reporter.record("owed-release: a take's modifier press sends its release after the wakeup is rebound under it",
            rebound.monitor.map.wakeup.code == 0x04 && stillOwed && rebound.log == ["down", "up"])

        let cancelled = Rig()
        send(cancelled.monitor, .flagsChanged, flags: right)
        cancelled.capture()
        send(cancelled.monitor, .flagsChanged, flags: 0)
        let sentAtOnce = cancelled.log == ["down", "up"]
        send(cancelled.monitor, .keyDown, code: 53)
        send(cancelled.monitor, .keyUp, code: 53)
        send(cancelled.monitor, .flagsChanged, flags: left)
        send(cancelled.monitor, .flagsChanged, flags: 0)
        reporter.record("owed-release: a take's press released during a capture sends its release then, and only once",
            sentAtOnce && cancelled.log == ["down", "up"])

        let regular = Rig(wakeup: backslash)
        send(regular.monitor, .keyDown, code: 42)
        regular.capture(into: true)
        send(regular.monitor, .keyDown, code: 40)
        send(regular.monitor, .keyUp, code: 40)
        let regularUpTaken = send(regular.monitor, .keyUp, code: 42)
        reporter.record("owed-release: a take's regular-key press sends its release after a rebind, and the key-up is swallowed",
            regularUpTaken && regular.log == ["down", "up"])

        let regularInCapture = Rig(wakeup: backslash)
        send(regularInCapture.monitor, .keyDown, code: 42)
        regularInCapture.capture()
        send(regularInCapture.monitor, .keyUp, code: 42)
        reporter.record("owed-release: a take's regular-key press released during a capture sends its release",
            regularInCapture.log == ["down", "up"])
    }

    /// A new wakeup applies only once the old one is up and no capture is in flight.
    private static func deferredRebindRows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040
        let shift = CGEventFlags.maskShift.rawValue | 0x04
        let shiftKey = KeySpec.modifier(mask: 0x04, label: "right Shift")
        let backslash = KeySpec.regular(keyCode: 42, label: "\\")
        let kay = KeySpec.regular(keyCode: 40, label: "K")

        let second = Rig()
        send(second.monitor, .flagsChanged, flags: right)
        second.monitor.map.wakeup = backslash
        let newPassed = !send(second.monitor, .keyDown, code: 42, flags: right)
            && !send(second.monitor, .keyUp, code: 42, flags: right)
        let oldOnly = second.log == ["down"]
        send(second.monitor, .flagsChanged, flags: 0)
        let ended = second.log == ["down", "up"]
        send(second.monitor, .keyDown, code: 42)
        send(second.monitor, .keyUp, code: 42)
        reporter.record("deferred: the new wakeup does nothing while the old one is held, and works after its release",
            newPassed && oldOnly && ended && second.log == ["down", "up", "down", "up"])

        let overlap = Rig()
        send(overlap.monitor, .flagsChanged, flags: right)
        let cancelled = overlap.esc(right)
        overlap.capture(into: true)
        send(overlap.monitor, .flagsChanged, flags: right | shift)
        send(overlap.monitor, .flagsChanged, flags: right)          // Shift captured
        send(overlap.monitor, .flagsChanged, flags: right | shift)  // and held again, to start a second take
        let noSecondTake = overlap.log == ["down", "cancel"]
        send(overlap.monitor, .flagsChanged, flags: shift)
        let firstReleased = overlap.log == ["down", "cancel", "up"]
        send(overlap.monitor, .flagsChanged, flags: 0)
        send(overlap.monitor, .flagsChanged, flags: shift)
        let started = overlap.log == ["down", "cancel", "up", "down"]
        send(overlap.monitor, .flagsChanged, flags: 0)
        reporter.record("deferred: after a cancelled take's key is still held, no later take can be ended by its release",
            cancelled.cancels == 1 && noSecondTake && firstReleased && started
                && overlap.log == ["down", "cancel", "up", "down", "up"])

        for (name, old, new) in [("modifier", HotkeyMap.defaultWakeup, backslash), ("regular-key", backslash, shiftKey)] {
            let rig = Rig(wakeup: old)
            func press(_ down: Bool) {
                if old.isModifier { send(rig.monitor, .flagsChanged, flags: down ? right : 0) }
                else { send(rig.monitor, down ? .keyDown : .keyUp, code: CGKeyCode(old.code)) }
            }
            press(true)
            rig.monitor.map.wakeup = new
            let waiting = rig.monitor.map.wakeup == old
            let oldCancels = rig.esc(old.isModifier ? right : 0)
            press(false)
            reporter.record("deferred: a rebind during a held \(name) wakeup keeps the old one, then applies at its release",
                waiting && oldCancels.swallowed && oldCancels.cancels == 1 && rig.monitor.map.wakeup == new
                    && rig.log == ["down", "cancel", "up"])
        }

        let idle = Rig()
        idle.monitor.map.wakeup = backslash
        let atOnce = idle.monitor.map.wakeup == backslash
        send(idle.monitor, .keyDown, code: 42)
        send(idle.monitor, .keyUp, code: 42)
        reporter.record("deferred: a rebind with nothing held applies immediately",
            atOnce && idle.log == ["down", "up"])

        let chords = Rig()
        send(chords.monitor, .flagsChanged, flags: right)
        var edited = chords.monitor.map
        edited.assign(.regular(keyCode: 18, label: "1"), to: .command(.cleanupToggle))
        chords.monitor.map = edited
        reporter.record("deferred: a change that keeps the wakeup applies immediately even while it is held",
            chords.monitor.map.key(for: .cleanupToggle).code == 18)

        let reverted = Rig()
        send(reverted.monitor, .flagsChanged, flags: right)
        reverted.monitor.map.wakeup = backslash
        reverted.monitor.map = HotkeyMap.defaults()
        send(reverted.monitor, .flagsChanged, flags: 0)
        reporter.record("deferred: a later map replaces the waiting one",
            reverted.monitor.map.wakeup == HotkeyMap.defaultWakeup)

        let inCapture = Rig()
        inCapture.capture()
        inCapture.monitor.map.wakeup = backslash
        let waitedForCapture = inCapture.monitor.map.wakeup == HotkeyMap.defaultWakeup
        inCapture.monitor.cancelCapture()
        reporter.record("deferred: a map set during a capture applies when the capture ends",
            waitedForCapture && inCapture.monitor.map.wakeup == backslash)

        let alreadyDown = Rig()
        send(alreadyDown.monitor, .flagsChanged, flags: right)
        alreadyDown.monitor.map.wakeup = kay
        send(alreadyDown.monitor, .keyDown, code: 40, flags: right)   // typed: K is not the wakeup yet
        send(alreadyDown.monitor, .flagsChanged, flags: 0)
        let repeatTaken = send(alreadyDown.monitor, .keyDown, code: 40)
        send(alreadyDown.monitor, .keyUp, code: 40)
        reporter.record("deferred: a new regular wakeup already down when it applies starts nothing by repeating",
            repeatTaken && alreadyDown.log == ["down", "up"])
    }

    /// A rebound wakeup that is also an ask-card key acts as the wakeup on a card.
    private static func cardKeyWakeupRows(_ reporter: SelfTestReporter) {
        for (name, code) in [("Return", 36), ("keypad Enter", 76), ("Up", 126), ("Down", 125), ("slash", 44)] {
            var got: [String] = []
            let monitor = HotkeyMonitor()
            monitor.map.wakeup = .regular(keyCode: Int64(code), label: name)
            monitor.askCardActive = true
            monitor.onAskCardOptionDown = { got.append("down") }
            monitor.onAskCardOptionUp = { got.append("up") }
            monitor.onAskBackKey = { got.append($0 == .wakeupEsc ? "wakeupEsc" : "card key") }
            monitor.onAskVoiceKey = { _ in got.append("voice") }
            let pressed = send(monitor, .keyDown, code: CGKeyCode(code))
            let escaped = send(monitor, .keyDown, code: 53)
            let lifted = send(monitor, .keyUp, code: CGKeyCode(code))
            reporter.record("card-wakeup: \(name) as the wakeup is a card press, wakeup+Esc and release, never its card key",
                pressed && escaped && lifted && got == ["down", "wakeupEsc", "up"])
        }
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
