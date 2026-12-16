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
            retUnmarked == nil && countUnmarked == 1
                && monitorUnmarked.map.key(for: .recentClipboard) == nil
                && monitorUnmarked.map.unbound.contains(HotkeyCommand.recentClipboard.rawValue))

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
        FakeKeyboard().install(on: monitorCapture)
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
                && monitorSource.contains("if shiftHeld && (c == .recentDictations || c == .recentClipboard) { return nil }")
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
        immediateRebindRows(reporter)
        captureGateRows(reporter)
        captureKeyRows(reporter)
        judgeRound4Rows(reporter)
        judgeRound5Rows(reporter)
        judgeRound6Rows(reporter)
        cardKeyWakeupRows(reporter)

        print(reporter.summaryLine(prefix: "[synthetic-key-selftest]"))
        return reporter.passed
    }

    /// The system keyboard the capture gate reads. `send` keeps it in step with the events; a row moves it by
    /// hand for a release the tap never got.
    private final class FakeKeyboard {
        var keys: Set<CGKeyCode> = []
        var flags: UInt64 = 0
        func install(on monitor: HotkeyMonitor) {
            monitor.readKeyDown = { self.keys.contains($0) }
            monitor.readModifierFlags = { CGEventFlags(rawValue: self.flags) }
        }
    }
    private static var keyboard = FakeKeyboard()

    @discardableResult
    private static func send(_ monitor: HotkeyMonitor, _ type: CGEventType, code: CGKeyCode = 0,
                             flags: UInt64 = 0, autorepeat: Bool = false, settle: Bool = true) -> Bool {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type != .keyUp)!
        e.flags = CGEventFlags(rawValue: flags)
        if autorepeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        if type == .keyDown { keyboard.keys.insert(code) }
        if type == .keyUp { keyboard.keys.remove(code) }
        if type == .flagsChanged { keyboard.flags = flags }
        let swallowed = monitor.selfTestHandle(type: type, event: e) == nil
        if settle { drain() }   // a capture's callback (the rebind) is delivered on main, as in the app
        return swallowed
    }

    /// A monitor with a take active that logs wakeup presses, releases and take cancels.
    private final class Rig {
        let monitor = HotkeyMonitor()
        var log: [String] = []
        var waiting: [Bool] = []
        var captured: [KeySpec] = []
        var captureCancels = 0
        init(wakeup: KeySpec? = nil, take: Bool = true) {
            keyboard = FakeKeyboard()
            keyboard.install(on: monitor)
            if let wakeup = wakeup { monitor.map.wakeup = wakeup }
            monitor.takeActive = take
            monitor.onRightOptionDown = { [unowned self] in log.append("down") }
            monitor.onRightOptionUp = { [unowned self] in log.append("up") }
            monitor.onCancelTake = { [unowned self] in log.append("cancel") }
        }
        /// Esc with `flags`: (swallowed, cancels it caused).
        @discardableResult
        func esc(_ flags: UInt64) -> (swallowed: Bool, cancels: Int) {
            let before = log.filter { $0 == "cancel" }.count
            let swallowed = send(monitor, .keyDown, code: 53, flags: flags)
            send(monitor, .keyUp, code: 53, flags: flags)
            return (swallowed, log.filter { $0 == "cancel" }.count - before)
        }
        func capture(into assign: Bool = false) {
            monitor.beginCapture(onWaiting: { [unowned self] in waiting.append($0) },
                                 onCapture: { [unowned self] in
                                     captured.append($0)
                                     if assign { monitor.map.wakeup = $0 }
                                 },
                                 onCancel: { [unowned self] in captureCancels += 1 })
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
        let quiet = Rig(take: false)
        quiet.capture()
        send(quiet.monitor, .flagsChanged, flags: right)
        send(quiet.monitor, .flagsChanged, flags: 0)
        reporter.record("capture-quiet: a wakeup press taken by an armed recording sends no press and no release",
            quiet.captured == [HotkeyMap.defaultWakeup] && quiet.log.isEmpty)
        send(quiet.monitor, .flagsChanged, flags: right)
        send(quiet.monitor, .flagsChanged, flags: 0)
        reporter.record("capture-quiet: the next wakeup press and release are sent as usual",
            quiet.log == ["down", "up"])

        let backslash = KeySpec.regular(keyCode: 42, label: "\\")
        let regularReleased = Rig(wakeup: backslash)
        send(regularReleased.monitor, .keyDown, code: 42)
        regularReleased.capture()
        send(regularReleased.monitor, .keyUp, code: 42)
        send(regularReleased.monitor, .keyDown, code: 53)
        let releasedEsc = regularReleased.esc(0)
        reporter.record("capture-release: a regular-key wakeup released during a capture is not held after it",
            !releasedEsc.swallowed && releasedEsc.cancels == 0)

        let kay = KeySpec.regular(keyCode: 40, label: "key40")
        let rebound = Rig(take: false)
        rebound.capture(into: true)
        send(rebound.monitor, .keyDown, code: 40)
        let notYet = rebound.captured.isEmpty && rebound.monitor.map.wakeup == HotkeyMap.defaultWakeup
        let repeatTaken = send(rebound.monitor, .keyDown, code: 40, autorepeat: true)
        let upTaken = send(rebound.monitor, .keyUp, code: 40)
        reporter.record("capture-rebind: a newly captured regular key still held has not been applied yet", notYet)
        reporter.record("capture-rebind: the rest of that press never types and sends no press or release",
            repeatTaken && upTaken && rebound.log.isEmpty && rebound.monitor.map.wakeup.code == kay.code)
        rebound.monitor.takeActive = true
        let afterUp = rebound.esc(0)
        reporter.record("capture-rebind: after its release Esc passes through",
            !afterUp.swallowed && afterUp.cancels == 0)

        let newModifier = Rig(take: false)
        newModifier.capture(into: true)
        let rightCommandHeld = CGEventFlags.maskCommand.rawValue | 0x10
        send(newModifier.monitor, .flagsChanged, flags: rightCommandHeld)
        let modifierNotYet = newModifier.monitor.map.wakeup == HotkeyMap.defaultWakeup
        send(newModifier.monitor, .flagsChanged, flags: 0)
        reporter.record("capture-rebind: a newly captured modifier applies at its release, which is not sent",
            modifierNotYet && newModifier.monitor.map.wakeup.code == 0x10 && newModifier.log.isEmpty)

        let letGo = Rig(take: false)
        letGo.capture(into: true)
        // No drain between the two: the key-up reaches the tap before the captured binding is applied.
        send(letGo.monitor, .keyDown, code: 40, settle: false)
        send(letGo.monitor, .keyUp, code: 40, settle: false)
        drain()
        letGo.monitor.takeActive = true
        let letGoEsc = letGo.esc(0)
        reporter.record("capture-rebind: a newly captured regular wakeup already released is not held",
            letGo.monitor.map.wakeup.code == 40 && !letGoEsc.swallowed && letGoEsc.cancels == 0)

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
        send(rebound.monitor, .flagsChanged, flags: right)
        let unarmed = rebound.captured.isEmpty && !rebound.monitor.captureActive && rebound.log == ["down"]
        send(rebound.monitor, .flagsChanged, flags: 0)
        let ended = rebound.log == ["down", "up"]
        rebound.monitor.takeActive = false
        drain()
        send(rebound.monitor, .flagsChanged, flags: shift)
        send(rebound.monitor, .flagsChanged, flags: 0)
        reporter.record("owed-release: a take's modifier press sends its release before the wakeup can be rebound",
            unarmed && ended && rebound.monitor.map.wakeup.code == 0x04 && rebound.log == ["down", "up"])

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
        let otherPassed = !send(regular.monitor, .keyDown, code: 40) && !send(regular.monitor, .keyUp, code: 40)
        let regularUpTaken = send(regular.monitor, .keyUp, code: 42)
        regular.monitor.takeActive = false
        drain()
        send(regular.monitor, .keyDown, code: 40)
        send(regular.monitor, .keyUp, code: 40)
        reporter.record("owed-release: a take's regular-key press sends its release, key-up swallowed, before any rebind",
            otherPassed && regularUpTaken && regular.monitor.map.wakeup.code == 40 && regular.log == ["down", "up"])

        let regularInCapture = Rig(wakeup: backslash)
        send(regularInCapture.monitor, .keyDown, code: 42)
        regularInCapture.capture()
        send(regularInCapture.monitor, .keyUp, code: 42)
        reporter.record("owed-release: a take's regular-key press released during a capture sends its release",
            regularInCapture.log == ["down", "up"])
    }

    /// A map assigned with nothing held takes effect at once.
    private static func immediateRebindRows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040
        let backslash = KeySpec.regular(keyCode: 42, label: "\\")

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
            chords.monitor.map.key(for: .cleanupToggle)?.code == 18)
    }

    /// Recording arms, and a restore runs, only with no key down and no take or card active.
    private static func captureGateRows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040
        let blockers: [(String, (HotkeyMonitor) -> Void, (HotkeyMonitor) -> Void)] = [
            ("a held regular key", { send($0, .keyDown, code: 6) }, { send($0, .keyUp, code: 6) }),
            ("a held modifier", { send($0, .flagsChanged, flags: right) }, { send($0, .flagsChanged) }),
            ("a running take", { $0.takeActive = true }, { $0.takeActive = false }),
            ("an open ask card", { $0.askCardActive = true }, { $0.askCardActive = false }),
            ("a review wait", { $0.askReviewActive = true }, { $0.askReviewActive = false })]
        for (name, block, clear) in blockers {
            let rig = Rig(take: false)
            block(rig.monitor)
            rig.capture(into: true)
            drain()
            let passed = !send(rig.monitor, .keyDown, code: 40) && !send(rig.monitor, .keyUp, code: 40)
            let unarmed = rig.waiting == [true] && !rig.monitor.captureActive && rig.captured.isEmpty
            clear(rig.monitor)
            drain()
            let armed = rig.waiting == [true, false] && rig.monitor.captureActive
            send(rig.monitor, .keyDown, code: 40)
            send(rig.monitor, .keyUp, code: 40)
            reporter.record("gate: \(name) keeps recording unarmed, and it arms by itself once clear",
                passed && unarmed && armed && rig.monitor.map.wakeup.code == 40)
        }

        let clear = Rig(take: false)
        keyboard.flags = 0x10000          // Caps Lock on
        keyboard.keys = [57]
        clear.capture()
        reporter.record("gate: with nothing held it arms at once, Caps Lock or not",
            clear.waiting == [false] && clear.monitor.captureActive)

        let lost = Rig(take: false)
        send(lost.monitor, .keyDown, code: 6)
        lost.capture()
        keyboard.keys = []                // released, and the tap never got it
        drain()
        reporter.record("gate: a release the tap never got still arms it", lost.monitor.captureActive)

        let during = Rig()
        during.capture()
        send(during.monitor, .flagsChanged, flags: right)
        let abort = during.esc(right)
        reporter.record("gate: wakeup+Esc while waiting still cancels the take, and the recording keeps waiting",
            abort.swallowed && abort.cancels == 1 && during.captureCancels == 0)

        let armedEsc = Rig(take: false)
        armedEsc.capture()
        let escaped = armedEsc.esc(0)
        reporter.record("gate: Esc while recording cancels it",
            escaped.swallowed && armedEsc.captureCancels == 1 && !armedEsc.monitor.captureActive)

        let restore = Rig(take: false)
        var ran = 0, waited = 0, dropped = 0
        func ask() { restore.monitor.whenClear(onWaiting: { waited += 1 }, onCancel: { dropped += 1 }) { ran += 1 } }
        ask()
        let atOnce = ran == 1 && waited == 0
        send(restore.monitor, .flagsChanged, flags: right)
        ask()
        let held = ran == 1 && waited == 1
        send(restore.monitor, .flagsChanged)
        let released = ran == 2
        restore.monitor.takeActive = true
        ask()
        restore.monitor.cancelCapture()   // closing the window
        restore.monitor.takeActive = false
        drain()
        reporter.record("gate: a restore runs at once when clear, waits out a held key, and a cancel drops it",
            atOnce && held && released && ran == 2 && dropped == 0)
    }

    /// Judge round 5: a wait only watches, and a press that began inside a capture ends inside it.
    private static func judgeRound5Rows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040, left: UInt64 = 0x80020
        let shift = CGEventFlags.maskShift.rawValue | 0x04

        // M10, M11: Esc while a restore or a recording waits goes where it goes with nothing asked.
        let owners: [(String, UInt64, (HotkeyMonitor) -> Void, Bool, [String])] = [
            ("left Option on a take", left, { $0.takeActive = true }, false, []),
            ("a take", 0, { $0.takeActive = true }, false, []),
            ("an ask card", 0, { $0.askCardActive = true }, true, ["esc"]),
            ("a review", 0, { $0.askReviewActive = true }, true, ["skipReview"]),
            ("an A/B pick", 0, { $0.takeActive = true; $0.abPickerActive = true }, true, ["pickerCancel"])]
        for (index, kind) in ["restore", "recording"].enumerated() {
            for (name, flags, block, taken, expected) in owners {
                let rig = Rig(take: false)
                var actions: [String] = [], restored = 0, dropped = 0
                rig.monitor.onAskBackKey = { actions.append(String(describing: $0)) }
                rig.monitor.onABCancel = { actions.append("pickerCancel") }
                block(rig.monitor)
                if flags != 0 { send(rig.monitor, .flagsChanged, flags: flags) }
                if index == 0 {
                    rig.monitor.whenClear(onWaiting: {}, onCancel: { dropped += 1 }) { restored += 1 }
                } else {
                    rig.capture()
                }
                let down = send(rig.monitor, .keyDown, code: 53, flags: flags)
                let up = send(rig.monitor, .keyUp, code: 53, flags: flags)
                let routed = down == taken && !up && actions == expected && !rig.log.contains("cancel")
                if flags != 0 { send(rig.monitor, .flagsChanged) }
                rig.monitor.takeActive = false
                rig.monitor.askCardActive = false
                rig.monitor.askReviewActive = false
                rig.monitor.abPickerActive = false
                drain()
                let stillAsked = index == 0 ? restored == 1 && dropped == 0
                                            : rig.monitor.captureActive && rig.captureCancels == 0
                reporter.record("M1\(index): a waiting \(kind) leaves Esc to \(name), and keeps waiting",
                    routed && stillAsked)
            }
        }

        // M12: Settings closes while a press that began inside the recording is still down.
        let modifier = Rig(take: false)
        modifier.capture(into: true)
        send(modifier.monitor, .flagsChanged, flags: right)
        modifier.monitor.cancelCapture()
        send(modifier.monitor, .flagsChanged, flags: right | shift)
        send(modifier.monitor, .flagsChanged, flags: right)
        let heldEsc = modifier.esc(right)
        send(modifier.monitor, .flagsChanged)
        let quiet = modifier.log.isEmpty && !heldEsc.swallowed
        send(modifier.monitor, .flagsChanged, flags: right)
        send(modifier.monitor, .flagsChanged)
        reporter.record("M12: closing mid-press on right Option sends no wakeup for it, and the next press is normal",
            quiet && modifier.log == ["down", "up"] && modifier.captured.isEmpty)

        let joined = Rig(take: false)
        joined.capture()
        send(joined.monitor, .flagsChanged, flags: shift)
        send(joined.monitor, .keyDown, code: 40, flags: shift)
        send(joined.monitor, .flagsChanged, flags: shift | right)      // joins after the capture
        joined.monitor.cancelCapture()
        send(joined.monitor, .flagsChanged, flags: right)
        let joinedUp = send(joined.monitor, .keyUp, code: 40, flags: right)
        send(joined.monitor, .flagsChanged)
        reporter.record("M12: closing mid-press covers a modifier that joined the captured key",
            joinedUp && joined.log.isEmpty)

        let escape = Rig(take: false)
        escape.capture()
        let escDown = send(escape.monitor, .keyDown, code: 53)
        let escUp = send(escape.monitor, .keyUp, code: 53)
        let plain = Rig(wakeup: .regular(keyCode: 42, label: "\\"), take: false)
        plain.capture()
        send(plain.monitor, .keyDown, code: 42)
        plain.monitor.cancelCapture()
        let plainUp = send(plain.monitor, .keyUp, code: 42)
        let nextUp = send(plain.monitor, .keyDown, code: 6) || send(plain.monitor, .keyUp, code: 6)
        reporter.record("M12: a plain key taken by a cancelled recording keeps its key-up, and only its own",
            escDown && escUp && plainUp && !nextUp && plain.log.isEmpty)

        let lost = Rig(take: false)
        lost.capture()
        send(lost.monitor, .flagsChanged, flags: right)
        lost.monitor.cancelCapture()
        send(lost.monitor, .tapDisabledByTimeout)
        keyboard.flags = 0
        send(lost.monitor, .tapDisabledByTimeout)
        send(lost.monitor, .flagsChanged, flags: right)
        send(lost.monitor, .flagsChanged)
        reporter.record("M12: a captured modifier whose release was lost does not eat the next press",
            lost.log == ["down", "up"])

        // S8: one wait, two requests.
        let replaced = Rig()
        var obsolete = 0
        replaced.monitor.whenClear(onWaiting: {}, onCancel: {}) { obsolete += 1 }
        replaced.capture(into: true)
        replaced.monitor.takeActive = false
        drain()
        send(replaced.monitor, .keyDown, code: 40)
        send(replaced.monitor, .keyUp, code: 40)
        reporter.record("replacement: a later recording replaces a waiting restore",
            obsolete == 0 && replaced.captured.map { $0.code } == [40])

        let overtaken = Rig()
        var later = 0
        overtaken.capture(into: true)
        overtaken.monitor.whenClear(onWaiting: {}, onCancel: {}) { later += 1 }
        overtaken.monitor.takeActive = false
        drain()
        reporter.record("replacement: a later restore replaces a waiting recording",
            later == 1 && !overtaken.monitor.captureActive)

        // S11: two restores in one wait.
        let two = Rig()
        var restored: [String] = []
        for binding in ["wakeup", "cleanupToggle"] {
            two.monitor.whenClear(onWaiting: {}, onCancel: {}) { restored.append(binding) }
        }
        let none = restored.isEmpty
        two.monitor.takeActive = false
        drain()
        two.monitor.whenClear(onWaiting: {}, onCancel: {}) { restored.append("history") }
        reporter.record("restores: two asked during one wait both apply, once each and in order",
            none && restored == ["wakeup", "cleanupToggle", "history"])

        // S9: the gate sees the release before the tap does.
        let early = Rig(take: false)
        let appDown = !send(early.monitor, .keyDown, code: 6)
        early.capture(into: true)
        keyboard.keys = []
        drain()
        let armed = early.monitor.captureActive
        let appUp = !send(early.monitor, .keyUp, code: 6)
        send(early.monitor, .keyDown, code: 40)
        send(early.monitor, .keyUp, code: 40)
        reporter.record("early-arm: the app gets both edges of its key, and the next press is recorded",
            appDown && armed && appUp && early.captured.map { $0.code } == [40])

        let owed = Rig(wakeup: .regular(keyCode: 42, label: "\\"), take: false)
        let wakeTaken = send(owed.monitor, .keyDown, code: 42)
        owed.capture()
        keyboard.keys = []
        drain()
        let wakeUpTaken = send(owed.monitor, .keyUp, code: 42)
        reporter.record("early-arm: a swallowed wakeup press keeps its key-up swallowed",
            wakeTaken && wakeUpTaken && owed.log == ["down", "up"])

        let voice = Rig(take: false)
        voice.monitor.askCardActive = true
        let slashTaken = send(voice.monitor, .keyDown, code: 44)
        voice.monitor.askCardActive = false
        voice.capture()
        keyboard.keys = []
        drain()
        let slashUpTaken = send(voice.monitor, .keyUp, code: 44)
        reporter.record("early-arm: a swallowed `/` press keeps its key-up swallowed",
            slashTaken && slashUpTaken && voice.monitor.captureActive)

        // S10: one cancelled take, its wakeup still down, through the request, the next binding and the release.
        let overlap = Rig()
        send(overlap.monitor, .flagsChanged, flags: right)
        let aborted = overlap.esc(right)
        overlap.monitor.takeActive = false
        overlap.capture(into: true)
        drain()
        send(overlap.monitor, .flagsChanged, flags: right | shift)
        send(overlap.monitor, .flagsChanged, flags: right)
        let blocked = overlap.waiting == [true] && !overlap.monitor.captureActive && overlap.captured.isEmpty
            && overlap.log == ["down", "cancel"]
        send(overlap.monitor, .flagsChanged)
        reporter.record("overlap: a cancelled take's held wakeup keeps recording waiting until its release",
            aborted.cancels == 1 && blocked && overlap.log == ["down", "cancel", "up"]
                && overlap.monitor.captureActive)
    }

    private static func judgeRound6Rows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040
        let shift = CGEventFlags.maskShift.rawValue | 0x02

        /// Right Option goes down inside a recording, which is then closed.
        func closedOnRight() -> Rig {
            let rig = Rig(take: false)
            rig.capture()
            send(rig.monitor, .flagsChanged, flags: right)
            rig.monitor.cancelCapture()
            return rig
        }

        // M13: the release is lost with the tap; a later event shows Option up.
        let evidence: [(String, (HotkeyMonitor) -> Bool)] = [
            ("a plain key press", { !send($0, .keyDown, code: 6) }),
            ("a key release", { !send($0, .keyUp, code: 6) }),
            ("another modifier", { !send($0, .flagsChanged, flags: shift) })]
        for (name, event) in evidence {
            let rig = closedOnRight()
            send(rig.monitor, .tapDisabledByTimeout)
            keyboard.flags = 0
            let passed = event(rig.monitor)
            rig.monitor.takeActive = true
            send(rig.monitor, .flagsChanged, flags: right)
            let esc = rig.esc(right)
            send(rig.monitor, .flagsChanged)
            reporter.record("M13: after a lost release, \(name) showing Option up lets the next press work",
                passed && esc.swallowed && esc.cancels == 1 && rig.log == ["down", "cancel", "up"])
        }

        // S14: still held across one timeout, the press stays forgotten.
        let held = closedOnRight()
        send(held.monitor, .tapDisabledByTimeout)
        send(held.monitor, .keyDown, code: 6, flags: right)
        send(held.monitor, .keyUp, code: 6, flags: right)
        send(held.monitor, .flagsChanged, flags: right | shift)
        send(held.monitor, .flagsChanged, flags: right)
        send(held.monitor, .flagsChanged)
        reporter.record("S14: a captured Option still held through a tap timeout sends no wakeup", held.log.isEmpty)

        // Our own keystroke carries only the flags we gave it.
        let own = closedOnRight()
        let paste = SyntheticKeystroke.make(virtualKey: 9, keyDown: true, flags: .maskCommand)!
        _ = own.monitor.selfTestHandle(type: .keyDown, event: paste)
        send(own.monitor, .flagsChanged, flags: right | shift)
        send(own.monitor, .flagsChanged)
        reporter.record("M13: our own keystroke is no evidence that a held Option is up", own.log.isEmpty)

        // S13: AppKit does not run headless, so this reads the sources.
        let app = URL(fileURLWithPath: #file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App")
        func body(_ file: String, _ signature: String) -> String {
            let text = (try? String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)) ?? ""
            guard let start = text.range(of: signature),
                  let end = text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex) else { return "" }
            return String(text[start.upperBound..<end.lowerBound])
        }
        let window = "SettingsWindow.swift", view = "HotkeysSettingsView.swift"
        reporter.record("S13: closing Settings ends the recording and removes its click-away monitor",
            body(window, "func windowWillClose(").contains("hotkeysView?.endCapture()")
                && body(window, "func buildHotkeysContent()").contains("hotkeysView = v")
                && body(view, "func endCapture()").contains("cancelActiveCapture()")
                && body(view, "func cancelActiveCapture()").contains("stopWatchingForClickAway()"))
    }

    /// The first press is the capture, and it applies only once everything is up.
    private static func captureKeyRows(_ reporter: SelfTestReporter) {
        let command = CGEventFlags.maskCommand.rawValue | 0x10
        let shift = CGEventFlags.maskShift.rawValue | 0x04

        let second = Rig(take: false)
        second.capture(into: true)
        send(second.monitor, .keyDown, code: 40)
        let taken = send(second.monitor, .keyDown, code: 38)
        send(second.monitor, .flagsChanged, flags: command)
        send(second.monitor, .flagsChanged)
        let firstUp = send(second.monitor, .keyUp, code: 40)
        let stillWaiting = second.captured.isEmpty
        let secondUp = send(second.monitor, .keyUp, code: 38)
        reporter.record("record: a second key and a modifier pressed before the release change nothing",
            taken && firstUp && stillWaiting && secondUp && second.captured.map { $0.code } == [40]
                && second.log.isEmpty)

        let modifierFirst = Rig(take: false)
        modifierFirst.capture(into: true)
        send(modifierFirst.monitor, .flagsChanged, flags: command)
        let typed = send(modifierFirst.monitor, .keyDown, code: 40, flags: command)
        send(modifierFirst.monitor, .flagsChanged)
        send(modifierFirst.monitor, .keyUp, code: 40)
        reporter.record("record: a key pressed after a captured modifier does not replace it",
            typed && modifierFirst.captured.map { $0.code } == [0x10])

        let shifted = Rig(take: false)
        shifted.capture()
        send(shifted.monitor, .flagsChanged, flags: shift)
        send(shifted.monitor, .keyDown, code: 40, flags: shift)
        send(shifted.monitor, .keyUp, code: 40, flags: shift)
        let shiftStillHeld = shifted.captured.isEmpty
        send(shifted.monitor, .flagsChanged)
        reporter.record("record: Shift+key applies only once Shift is up too",
            shiftStillHeld && shifted.captured.map { $0.code } == [40] && shifted.captured.first?.shift == true)

        let bareShift = Rig(take: false)
        bareShift.capture()
        send(bareShift.monitor, .flagsChanged, flags: shift)
        send(bareShift.monitor, .flagsChanged, flags: shift | command)
        send(bareShift.monitor, .flagsChanged)
        reporter.record("record: Shift pressed first stays the capture when another modifier follows",
            bareShift.captured.map { $0.code } == [0x04])

        let lost = Rig(take: false)
        lost.capture()
        send(lost.monitor, .keyDown, code: 40)
        keyboard.keys = []
        drain()
        reporter.record("record: a captured key whose release the tap never got still applies",
            lost.captured.map { $0.code } == [40])

        let dropped = Rig(take: false)
        dropped.capture()
        send(dropped.monitor, .keyDown, code: 40)
        dropped.monitor.cancelCapture()
        let repeatTaken = send(dropped.monitor, .keyDown, code: 40, autorepeat: true)
        let upTaken = send(dropped.monitor, .keyUp, code: 40)
        let nextTyped = !send(dropped.monitor, .keyDown, code: 40)
        reporter.record("record: after a cancel the held captured key never types, and its next press does",
            repeatTaken && upTaken && nextTyped && dropped.captured.isEmpty)

        let held = Rig(wakeup: .regular(keyCode: 42, label: "\\"))
        send(held.monitor, .keyDown, code: 42)
        let marked = send(held.monitor, .keyDown, code: 42, autorepeat: true)
        reporter.record("repeat: a held regular wakeup's autorepeat is consumed and sends no new press",
            marked && held.log == ["down"])

        let fresh = Rig(take: false)
        fresh.capture(into: true)
        send(fresh.monitor, .keyDown, code: 40)
        let capturedRepeat = send(fresh.monitor, .keyDown, code: 40, autorepeat: true)
        let unchanged = fresh.monitor.map.wakeup == HotkeyMap.defaultWakeup
        send(fresh.monitor, .keyUp, code: 40)
        send(fresh.monitor, .keyDown, code: 40)
        let usedRepeat = send(fresh.monitor, .keyDown, code: 40, autorepeat: true)
        reporter.record("repeat: a newly captured key repeating is consumed and starts nothing, then or once it is the wakeup",
            capturedRepeat && unchanged && usedRepeat && fresh.log == ["down"])
    }

    /// Judge round 4's three scenarios, each now stopped at the gate.
    private static func judgeRound4Rows(_ reporter: SelfTestReporter) {
        let right: UInt64 = 0x80040

        // M7: on a card, K held, slash recorded and then used for a voice answer.
        let m7 = Rig(take: false)
        var actions: [AskBackKeyAction] = [], voice: [Bool] = []
        m7.monitor.onAskBackKey = { actions.append($0) }
        m7.monitor.onAskVoiceKey = { voice.append($0) }
        m7.capture(into: true)
        send(m7.monitor, .keyDown, code: 40)
        let heldBack = m7.captured.isEmpty && m7.monitor.map.wakeup == HotkeyMap.defaultWakeup
        send(m7.monitor, .keyUp, code: 40)
        m7.monitor.askCardActive = true
        send(m7.monitor, .keyDown, code: 40)
        m7.capture(into: true)
        send(m7.monitor, .keyDown, code: 44)
        send(m7.monitor, .keyUp, code: 44)
        send(m7.monitor, .keyUp, code: 40)
        let cardWaits = !m7.monitor.captureActive && m7.monitor.map.wakeup.code == 40
        m7.monitor.askCardActive = false
        drain()
        send(m7.monitor, .keyDown, code: 44)
        send(m7.monitor, .keyUp, code: 44)
        m7.monitor.askCardActive = true
        m7.esc(0)
        reporter.record("M7: a card holds the recording, and with every key up plain Esc is plain Esc",
            heldBack && cardWaits && m7.monitor.map.wakeup.code == 44 && voice == [true, false]
                && actions == [.esc] && !m7.monitor.wakeupHeld)

        // M8: record backslash while holding right Option.
        let m8 = Rig(take: false)
        send(m8.monitor, .flagsChanged, flags: right)
        m8.capture(into: true)
        let typedDown = !send(m8.monitor, .keyDown, code: 42, flags: right)
        let typedUp = !send(m8.monitor, .keyUp, code: 42, flags: right)
        send(m8.monitor, .flagsChanged)
        let takenDown = send(m8.monitor, .keyDown, code: 42)
        let takenUp = send(m8.monitor, .keyUp, code: 42)
        reporter.record("M8: with Option held nothing is recorded, and the app gets both edges of what it typed",
            typedDown && typedUp && takenDown && takenUp && m8.monitor.map.wakeup.code == 42)

        // M9: Option released while the tap was disabled, then backslash recorded.
        let m9 = Rig(take: false)
        send(m9.monitor, .flagsChanged, flags: right)
        send(m9.monitor, .tapDisabledByTimeout)
        keyboard.flags = 0
        m9.capture(into: true)
        send(m9.monitor, .keyDown, code: 42)
        send(m9.monitor, .keyUp, code: 42)
        let applied = m9.monitor.map.wakeup.code == 42
        m9.monitor.takeActive = true
        send(m9.monitor, .keyDown, code: 42)
        let abort = m9.esc(0)
        send(m9.monitor, .keyUp, code: 42)
        reporter.record("M9: a stale Option latch does not hold the recording, and the new wakeup+Esc cancels",
            applied && abort.swallowed && abort.cancels == 1 && m9.log == ["down", "up", "down", "cancel", "up"])

        // The same for the card's `/`: its release lost with the tap must not eat the new `/` wakeup's release.
        let slash = Rig(take: false)
        slash.monitor.askCardActive = true
        send(slash.monitor, .keyDown, code: 44)
        send(slash.monitor, .tapDisabledByTimeout)
        keyboard.keys = []
        slash.monitor.askCardActive = false
        slash.capture(into: true)
        send(slash.monitor, .keyDown, code: 44)
        send(slash.monitor, .keyUp, code: 44)
        send(slash.monitor, .keyDown, code: 44)
        send(slash.monitor, .keyUp, code: 44)
        reporter.record("M9: a stale / latch does not swallow the release of a newly recorded / wakeup",
            slash.log == ["down", "up"] && !slash.monitor.wakeupHeld)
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
        // Use the same ownership-aware upgrade as DictationController.reloadHotkeys.
        // The new default C command must yield to an existing custom mode.
        monitor.map.upgradeRecentClipboard(customKeys: monitor.customChords.map { $0.spec })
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
