import AppKit

/// VDHIDE slices 1 and 2, part of the settings-defaults selftest. The Deck is always a pinned fake, so no row
/// asks the real helper. Waits run the main run loop, which is where poll results and the observer land.
enum CaptureExclusionSelfTest {
    private static let key = "hideHUDFromCapture"

    /// What the pinned reader answers, plus what it saw. Locked: it is read on the poll queue.
    private final class FakeDeck {
        private let lock = NSLock()
        private var answer: DeckMicModel.Signal?
        private var calls = 0
        private var mainCalls = 0
        private var gates: [DispatchSemaphore] = []
        private var returns = 0
        private var times: [UInt64] = []

        func set(_ signal: DeckMicModel.Signal?) { lock.lock(); answer = signal; lock.unlock() }
        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }
        var mainCallCount: Int { lock.lock(); defer { lock.unlock() }; return mainCalls }
        /// Calls that have got past their gate and are handing back an answer.
        var returnCount: Int { lock.lock(); defer { lock.unlock() }; return returns }
        /// When each call began, in seconds of uptime.
        var callTimes: [Double] { lock.lock(); defer { lock.unlock() }; return times.map { Double($0) / 1e9 } }
        /// The next calls block in turn, one semaphore each.
        func block(_ semaphores: [DispatchSemaphore]) { lock.lock(); gates = semaphores; lock.unlock() }

        func read() -> DeckMicModel.Signal? {
            lock.lock()
            calls += 1
            times.append(DispatchTime.now().uptimeNanoseconds)
            if Thread.isMainThread { mainCalls += 1 }
            let gate = gates.isEmpty ? nil : gates.removeFirst()
            let now = answer
            lock.unlock()
            // Bounded, and never on main, so a broken poll turns rows red instead of hanging the run.
            if let gate = gate, !Thread.isMainThread { _ = gate.wait(timeout: .now() + 10) }
            lock.lock(); returns += 1; lock.unlock()
            return now
        }
    }

    /// Every `sharingType` write, and how many came from off main. Locked: a broken helper writes off main.
    private final class Writes {
        private let lock = NSLock()
        private var seen: [NSWindow.SharingType] = []
        private var offMain = 0

        func record(_ value: NSWindow.SharingType) {
            lock.lock(); defer { lock.unlock() }
            seen.append(value)
            if !Thread.isMainThread { offMain += 1 }
        }
        func clear() { lock.lock(); seen = []; offMain = 0; lock.unlock() }
        var values: [NSWindow.SharingType] { lock.lock(); defer { lock.unlock() }; return seen }
        var offMainCount: Int { lock.lock(); defer { lock.unlock() }; return offMain }
    }

    private final class FakeWindow: CaptureExcludable {
        let writes: Writes
        var sharingType: NSWindow.SharingType = .readOnly {
            didSet { writes.record(sharingType) }
        }
        init(_ writes: Writes = Writes()) { self.writes = writes }
        var hidden: Bool { sharingType == NSWindow.SharingType.none }
        var visible: Bool { sharingType == NSWindow.SharingType.readOnly }
    }

    private static let on = DeckMicModel.Signal(on: true, since: nil)
    private static let off = DeckMicModel.Signal(on: false, since: nil)

    /// Set only in the child process that `checkColdLaunchOff` starts.
    private static let coldOffChild = "VDHIDE_COLD_OFF_CHILD"
    private static let coldOffPassed = "hide capture cold-off child: passed"

    /// Records what registration hands its target, then passes it on to the suite.
    private final class RecordingDefaults: UserDefaults {
        private(set) var received: [[String: Any]] = []
        override func register(defaults registrationDictionary: [String: Any]) {
            received.append(registrationDictionary)
            super.register(defaults: registrationDictionary)
        }
    }

    static func run(_ reporter: SelfTestReporter) {
        // The child ends here: it must run the cold arm and nothing that follows.
        if ProcessInfo.processInfo.environment[coldOffChild] != nil { exit(runColdOffChild() ? 0 : 1) }
        print("--- hide HUD from captures: setting, mapping, Deck poll ---")
        checkDefault(reporter)
        checkMapping(reporter)

        let deck = FakeDeck()
        let defaults = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier ?? AppIdentity.bundleID
        let prior = (defaults.persistentDomain(forName: domain) ?? [:])[key]
        let priorReader = CaptureExclusion.deckReader
        CaptureExclusion.deckReader = { deck.read() }
        defer {
            Settings.hideHUDFromCapture = false
            if let prior = prior { defaults.set(prior, forKey: key) } else { defaults.removeObject(forKey: key) }
            pump(0.3)
            CaptureExclusion.deckReader = priorReader
        }

        checkColdLaunchOff(reporter)
        // Launch comes first: it must be the first `start()` of this process.
        checkLaunch(reporter, deck)
        checkSettingsPath(reporter, deck)
        checkDeckPath(reporter, deck)
        checkOldGeneration(reporter, deck)
        checkResultAfterStop(reporter, deck)
        checkRelease(reporter)
        checkSourceShape(reporter)
        CaptureProbeCoreSelfTest.run(reporter)
    }

    private static func pump(_ seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    private static func wait(_ seconds: TimeInterval = 3, until condition: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            if Date() >= end { return false }
            pump(0.02)
        }
        return true
    }

    private static func currentApplied() -> Bool {
        wait { CaptureExclusion.appliedGeneration == CaptureExclusion.generation }
    }

    private static func checkDefault(_ reporter: SelfTestReporter) {
        let suiteName = "test.viddydictate.selftest.settings-hide-capture"
        guard let suite = RecordingDefaults(suiteName: suiteName) else {
            reporter.record("hide capture: scratch suite opens", false)
            return
        }
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }

        let standard = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier ?? AppIdentity.bundleID
        // Synchronized first: Linux Foundation leaves unflushed writes out of `persistentDomain`.
        func stored() -> [String: Any] {
            standard.synchronize()
            return standard.persistentDomain(forName: domain) ?? [:]
        }
        let retiredScale = "hudScale"
        let retiredMode = "power" + "Mode"
        let touched = [key, "hudUIScale", "hudLowPowerScale", retiredScale, retiredMode]
        let prior = stored()
        defer {
            for name in touched {
                if let value = prior[name] { standard.set(value, forKey: name) }
                else { standard.removeObject(forKey: name) }
            }
        }
        standard.set(true, forKey: key)
        standard.removeObject(forKey: "hudUIScale")
        standard.removeObject(forKey: "hudLowPowerScale")   // it would outrank the seeded scale
        standard.set(1.25, forKey: retiredScale)
        standard.set("retired", forKey: retiredMode)

        let before = stored()
        Settings.registerDefaults(suite, migrate: false)
        reporter.record("hide capture: registered default is off",
                        suite.received.count == 1 && suite.received.first?[key] as? Bool == false)
        reporter.record("hide capture: scratch registration leaves the standard domain as it was",
                        before[retiredScale] != nil && before[retiredMode] != nil
                            && NSDictionary(dictionary: before) == NSDictionary(dictionary: stored()))

        Settings.registerDefaults()
        let after = stored()
        reporter.record("hide capture: the app's own registration still runs both migrations",
                        after["hudUIScale"] as? Double == 1.25 && after[retiredScale] == nil
                            && after[retiredMode] == nil && after[key] as? Bool == true)
    }

    /// A launch with the switch saved off needs a process that has never called `start()`, so this one
    /// starts the test binary again with the same arguments.
    private static func checkColdLaunchOff(_ reporter: SelfTestReporter) {
        let name = "hide capture: a cold launch with the switch saved off reads nothing, then follows the setter"
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("vdhide-cold-off-\(ProcessInfo.processInfo.processIdentifier).log")
        defer { try? FileManager.default.removeItem(at: log) }
        guard let executable = Bundle.main.executableURL,
              FileManager.default.createFile(atPath: log.path, contents: nil),
              let output = try? FileHandle(forWritingTo: log) else {
            reporter.record(name, false, "no executable or log file")
            return
        }
        let child = Process()
        child.executableURL = executable
        child.arguments = Array(CommandLine.arguments.dropFirst())
        child.environment = ProcessInfo.processInfo.environment.merging([coldOffChild: "1"]) { _, new in new }
        child.standardOutput = output
        child.standardError = output
        do { try child.run() } catch {
            reporter.record(name, false, String(describing: error))
            return
        }
        let exited = wait(120) { !child.isRunning }
        if !exited { child.terminate() }
        child.waitUntilExit()
        try? output.close()
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let verdict = text.split(separator: "\n").last { $0.hasPrefix("hide capture cold-off child:") }
        reporter.record(name, exited && child.terminationStatus == 0 && verdict.map(String.init) == coldOffPassed,
                        verdict.map(String.init) ?? "no verdict from the child, exit \(child.terminationStatus)")
    }

    private static func runColdOffChild() -> Bool {
        let deck = FakeDeck()
        deck.set(on)
        CaptureExclusion.deckReader = { deck.read() }
        UserDefaults.standard.set(false, forKey: key)
        CaptureExclusion.start()
        let window = FakeWindow()
        CaptureExclusion.register(window)
        pump(CaptureExclusion.pollInterval + 0.5)
        let quiet = deck.callCount == 0 && CaptureExclusion.livePollTimers == 0
        Settings.hideHUDFromCapture = true
        let followed = currentApplied() && wait { window.visible } && CaptureExclusion.deckMicOn
            && deck.callCount >= 1
        Settings.hideHUDFromCapture = false
        pump(0.1)
        let passed = quiet && followed
        print(passed ? coldOffPassed : "hide capture cold-off child: failed quiet=\(quiet) followed=\(followed)")
        return passed
    }

    private static func checkMapping(_ reporter: SelfTestReporter) {
        let table: [(hidden: Bool, deck: Bool, expected: NSWindow.SharingType)] = [
            (false, false, .readOnly),
            (false, true, .readOnly),
            (true, false, NSWindow.SharingType.none),
            (true, true, .readOnly),
        ]
        for row in table {
            reporter.record("hide capture: mapping hidden=\(row.hidden) deckMicOn=\(row.deck)",
                            CaptureExclusion.sharingType(hidden: row.hidden, deckMicOn: row.deck) == row.expected)
        }
    }

    private static func checkLaunch(_ reporter: SelfTestReporter, _ deck: FakeDeck) {
        deck.set(on)
        UserDefaults.standard.set(true, forKey: key)   // stored, with no `didChange`
        CaptureExclusion.start()
        let window = FakeWindow()
        CaptureExclusion.register(window)
        reporter.record("hide capture: launch with the switch saved on polls and shows for Deck on",
                        currentApplied() && wait { window.visible } && CaptureExclusion.deckMicOn)
        deck.set(off)
        reporter.record("hide capture: launch poll hides for Deck off", wait { window.hidden })

        let second = FakeWindow()
        CaptureExclusion.register(second)
        let generation = CaptureExclusion.generation
        for _ in 0..<5 { NotificationCenter.default.post(name: Settings.didChange, object: nil) }
        CaptureExclusion.start()
        reporter.record("hide capture: repeated didChange and start() leave the one timer running",
                        CaptureExclusion.livePollTimers == 1 && CaptureExclusion.generation == generation,
                        "timers=\(CaptureExclusion.livePollTimers)")
        // The Deck stays off, so the poll writes nothing and one post is one write per window.
        pump(0.1)
        let writes = [window, second].map { $0.writes.values.count }
        NotificationCenter.default.post(name: Settings.didChange, object: nil)
        pump(0.1)
        let added = zip([window, second], writes).map { $0.writes.values.count - $1 }
        reporter.record("hide capture: after two start() calls one didChange writes each window once",
                        added == [1, 1], "writes added=\(added)")

        let before = deck.callTimes.count
        let three = wait(9) { deck.callTimes.count >= before + 3 }
        let times = Array(deck.callTimes.dropFirst(before).prefix(3))
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        let mean = gaps.reduce(0, +) / Double(max(gaps.count, 1))
        // The mean over two gaps absorbs a late tick; the floor catches a second timer.
        reporter.record("hide capture: the call rate stays one per tick",
                        three && gaps.allSatisfy { $0 > 1.4 } && (1.7...2.4).contains(mean),
                        "gaps=\(gaps.map { ($0 * 100).rounded() / 100 })")
        Settings.hideHUDFromCapture = false
        pump(0.1)
    }

    private static func checkSettingsPath(_ reporter: SelfTestReporter, _ deck: FakeDeck) {
        deck.set(nil)
        Settings.hideHUDFromCapture = false
        let early = FakeWindow()
        CaptureExclusion.register(early)
        Settings.hideHUDFromCapture = true
        let wentHidden = wait(1) { early.hidden }
        let late = FakeWindow()
        CaptureExclusion.register(late)
        let lateHiddenAtOnce = late.hidden
        Settings.hideHUDFromCapture = false
        let cameBack = wait(1) { early.visible && late.visible }
        reporter.record("hide capture: the real setter hides then shows a registered window",
                        wentHidden && cameBack)
        reporter.record("hide capture: a window registered while on is hidden at once", lateHiddenAtOnce)
    }

    private static func checkDeckPath(_ reporter: SelfTestReporter, _ deck: FakeDeck) {
        let window = FakeWindow()
        CaptureExclusion.register(window)
        deck.set(on)
        Settings.hideHUDFromCapture = true
        reporter.record("hide capture: Deck on shows the window",
                        currentApplied() && wait { window.visible } && CaptureExclusion.deckMicOn)

        deck.set(nil)
        reporter.record("hide capture: no answer clears a prior on",
                        currentApplied() && wait { window.hidden } && !CaptureExclusion.deckMicOn)
        deck.set(on)
        let onAgain = wait { window.visible }
        deck.set(off)
        reporter.record("hide capture: Deck off clears a prior on",
                        onAgain && currentApplied() && wait { window.hidden })

        window.writes.clear()
        deck.set(on)   // no setter and no post: only a poll result can write now
        let shownByPoll = wait { window.visible }
        reporter.record("hide capture: a poll result writes the window on main",
                        shownByPoll && !window.writes.values.isEmpty && window.writes.offMainCount == 0,
                        "off main=\(window.writes.offMainCount)")
        deck.set(off)
        _ = wait { window.hidden }

        deck.set(on)
        let onBeforeBad = wait { window.visible }
        let bad = DeckMicModel.parse(Data("{\"on\":true,\"since\":-1}".utf8))
        deck.set(bad)
        reporter.record("hide capture: a bad since counts as off",
                        bad == nil && onBeforeBad && currentApplied() && wait { window.hidden })
        let good = DeckMicModel.parse(Data("{\"on\":true,\"since\":5}".utf8))
        deck.set(good)
        // The poll takes `Signal.on` alone; the source rows below pin that no device is consulted.
        reporter.record("hide capture: a good since shows the window, with no device consulted",
                        good != nil && currentApplied() && wait { window.visible })

        let before = deck.callCount
        pump(3)
        reporter.record("hide capture: the poll keeps reading while on", deck.callCount - before >= 1)
        reporter.record("hide capture: every read ran off main",
                        deck.callCount > 0 && deck.mainCallCount == 0,
                        "on main=\(deck.mainCallCount)")

        // Start just after a tick with the flag on, so the next scheduled read is well over a second away.
        let seen = deck.callCount
        let ticked = wait { deck.callCount > seen }
        pump(0.3)
        let settledOn = ticked && CaptureExclusion.deckMicOn && window.visible
        let stopped = deck.callCount
        Settings.hideHUDFromCapture = false
        pump(3)
        reporter.record("hide capture: switch off stops the poll and clears the flag",
                        settledOn && deck.callCount == stopped && !CaptureExclusion.deckMicOn
                            && CaptureExclusion.livePollTimers == 0 && window.visible)
    }

    private static func checkOldGeneration(_ reporter: SelfTestReporter, _ deck: FakeDeck) {
        let window = FakeWindow()
        CaptureExclusion.register(window)
        let releaseOld = DispatchSemaphore(value: 0)
        let releaseNew = DispatchSemaphore(value: 0)
        deck.set(on)
        deck.block([releaseOld, releaseNew])
        let calls = deck.callCount
        Settings.hideHUDFromCapture = true
        let first = CaptureExclusion.generation
        let blocked = wait { deck.callCount == calls + 1 }
        Settings.hideHUDFromCapture = false
        deck.set(off)
        Settings.hideHUDFromCapture = true
        let second = CaptureExclusion.generation
        window.writes.clear()

        // The old read returns "on" while the new poll's first read is still held.
        let appliedBefore = CaptureExclusion.appliedGeneration
        releaseOld.signal()
        let newStarted = wait { deck.callCount == calls + 2 }
        pump(0.3)
        reporter.record("hide capture: a result from an older generation changes nothing",
                        blocked && newStarted && window.hidden && !CaptureExclusion.deckMicOn
                            && appliedBefore >= 0 && appliedBefore != first && appliedBefore != second
                            && CaptureExclusion.appliedGeneration == appliedBefore)
        releaseNew.signal()
        let applied = wait { CaptureExclusion.appliedGeneration == second }
        pump(3)
        reporter.record("hide capture: the current generation applies and the window never showed",
                        applied && second > first && CaptureExclusion.appliedGeneration == second
                            && !CaptureExclusion.deckMicOn
                            && !window.writes.values.contains(.readOnly))
        deck.block([])
        Settings.hideHUDFromCapture = false
    }

    private static func checkResultAfterStop(_ reporter: SelfTestReporter, _ deck: FakeDeck) {
        let window = FakeWindow()
        CaptureExclusion.register(window)
        let release = DispatchSemaphore(value: 0)
        deck.set(on)
        deck.block([release])
        let calls = deck.callCount
        let returns = deck.returnCount
        Settings.hideHUDFromCapture = true
        let blocked = wait { deck.callCount == calls + 1 }
        Settings.hideHUDFromCapture = false
        pump(0.1)
        let writes = window.writes.values.count
        let applied = CaptureExclusion.appliedGeneration

        // The held read returns "on" with the switch still off.
        release.signal()
        let returned = wait { deck.returnCount == returns + 1 }
        pump(0.3)
        reporter.record("hide capture: a result arriving after switch off changes nothing",
                        blocked && returned && !CaptureExclusion.deckMicOn
                            && window.writes.values.count == writes
                            && CaptureExclusion.appliedGeneration == applied)
        deck.block([])
    }

    private static func checkRelease(_ reporter: SelfTestReporter) {
        let writes = Writes()
        let count = CaptureExclusion.registeredCount
        weak var dropped: FakeWindow?
        autoreleasepool {
            let window = FakeWindow(writes)
            dropped = window
            CaptureExclusion.register(window)
        }
        let seen = writes.values.count
        let gone = dropped == nil && CaptureExclusion.registeredCount <= count
        Settings.hideHUDFromCapture = true
        pump(0.1)
        Settings.hideHUDFromCapture = false
        pump(0.1)
        reporter.record("hide capture: a dropped window leaves the registry and is not touched again",
                        seen == 1 && gone && writes.values.count == seen)
    }

    private static func checkSourceShape(_ reporter: SelfTestReporter) {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        // Comments removed, so prose cannot satisfy or break a row.
        func code(_ path: String) -> String {
            ((try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "")
                .replacingOccurrences(of: "(?s)/\\*.*?\\*/", with: "", options: .regularExpression)
                .replacingOccurrences(of: "(?m)(^|[ \\t])//.*$", with: "$1", options: .regularExpression)
        }
        func slice(_ text: String, from: String, to: String) -> String {
            guard let start = text.range(of: from),
                  let end = text.range(of: to, range: start.upperBound..<text.endIndex) else { return "" }
            return String(text[start.upperBound..<end.lowerBound])
        }
        func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

        let launch = slice(code("Sources/App/AppDelegate.swift"),
                           from: "func applicationDidFinishLaunching(",
                           to: "private var featureTourState")
        reporter.record("hide capture: launch calls CaptureExclusion.start()",
                        count("CaptureExclusion.start()", in: launch) == 1)

        let signal = code("Sources/App/DeckMicSignal.swift")
        let recorder = code("Sources/App/AudioRecorder.swift")
        let micReader = slice(code("Sources/App/SettingsWindow.swift"),
                              from: "private func refreshMicNote() {", to: "@objc private func resetDefaults")
        reporter.record("hide capture: the take read and the Settings mic reader do not touch it",
                        [signal, recorder, micReader].allSatisfy {
                            !$0.isEmpty && !$0.contains("CaptureExclusion")
                        })

        // Every product source, as Swift tokens: comments and string text are inert wherever they sit.
        let sources = root.appendingPathComponent("Sources")
        let product = (FileManager.default.enumerator(atPath: sources.path)?.compactMap { $0 as? String } ?? [])
            .filter { $0.hasSuffix(".swift") && !$0.hasPrefix("SelfTest/") }.sorted()
        // One call in the shared panel helper and one in each of the nine inline setups. Where each call
        // sits, and which variable it names, is `CaptureInventorySelfTest`'s job.
        let registering = ["App/DictionaryAddPanel.swift", "App/HUDPanel.swift", "App/InfoPill.swift",
                           "App/ModeBadge.swift", "App/PasteTargetMarker.swift", "App/Phosphor.swift",
                           "App/RecentClipboardPanel.swift", "App/RecentDictationsPanel.swift",
                           "App/ScreenshotTrayPanel.swift", "App/ScreenshotTrayPanel.swift"]
        var registrations: [String] = []
        var reassigning: [String] = []
        var expirySeam: [String] = []
        var unread = 0
        for path in product {
            guard let text = try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8) else {
                unread += 1
                continue
            }
            let tokens = CaptureInventorySelfTest.tokenize(text)
            let words = tokens.map(\.text)
            for i in words.indices {
                if words[i] == "CaptureExclusion" && i + 2 < words.count && words[i + 1] == "."
                    && words[i + 2] == "register" {
                    registrations.append(path)
                }
                if words[i] == "deckReader" && CaptureInventorySelfTest.assigns(tokens, i) {
                    reassigning.append(path)
                }
                if words[i] == "suspendExpiryForTesting" && !(i > 0 && words[i - 1] == "func") {
                    expirySeam.append(path)
                }
            }
        }
        reporter.record("hide capture: product registers exactly the ten setups and never reassigns deckReader",
                        product.contains("App/CaptureExclusion.swift") && product.contains("App/AppDelegate.swift")
                            && unread == 0 && registrations == registering && reassigning.isEmpty,
                        "files=\(product.count) registrations=\(registrations) reassigning=\(reassigning)")
        reporter.record("hide capture: no product code calls the badge's expiry seam",
                        product.contains("App/ModeBadge.swift") && unread == 0 && expirySeam.isEmpty,
                        "callers=\(expirySeam)")

        let helper = code("Sources/App/CaptureExclusion.swift")
        reporter.record("hide capture: the poll repeats on the 2 s pollInterval",
                        CaptureExclusion.pollInterval == 2.0
                            && count("source.schedule(", in: helper) == 1
                            && helper.contains("source.schedule(deadline: .now(), repeating: pollInterval,"))
        let tick = slice(helper, from: "private static func tick(", to: "private static func applyAll()")
        reporter.record("hide capture: deckReader is called only from the poll tick",
                        count("deckReader()", in: helper) == 1 && count("deckReader()", in: tick) == 1
                            && count("tick(generation", in: helper) == 2
                            && helper.contains("source.setEventHandler { tick(generation: started) }"))
        reporter.record("hide capture: DeckMicSignal.read is only the deckReader default",
                        count("DeckMicSignal", in: helper) == 1
                            && helper.contains(
                                "static var deckReader: () -> DeckMicModel.Signal? = DeckMicSignal.read\n"))
        reporter.record("hide capture: the helper consults no audio device",
                        !helper.isEmpty && !helper.contains("AudioDevices") && !helper.contains(".choose("))

        // The Appearance switch (slice 3).
        let appearance = slice(code("Sources/App/SettingsWindow.swift"),
                               from: "private final class AppearanceSettingsView",
                               to: "enum CodexDeviceCodePresentation")
        let action = slice(appearance, from: "@objc private func toggleHideHUDFromCapture() {", to: "\n    }")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        reporter.record("hide capture: the Appearance switch action writes Settings.hideHUDFromCapture and logs it",
                        action == [
                            "Settings.hideHUDFromCapture = (hideCaptureSwitch.state == .on)",
                            #"Log.write("settings: hide-hud-from-capture -> \(Settings.hideHUDFromCapture ? "ON" : "OFF")")"#,
                        ]
                            && count("hideCaptureSwitch.target = self\n", in: appearance) == 1
                            && count("hideCaptureSwitch.action = #selector(toggleHideHUDFromCapture)\n",
                                     in: appearance) == 1
                            && count("captureCard.addSubview(hideCaptureSwitch)\n", in: appearance) == 1)
        reporter.record("hide capture: the Appearance switch label and hint are the design's text",
                        count(#"plainLabel("Hide HUD from screenshots and recordings","#, in: appearance) == 1
                            && count(#"let captureHint = hint("Hidden from screenshots and recordings. "#
                                     + #"Still shown while you're in RustDesk on the Steam Deck.","#,
                                     in: appearance) == 1
                            && count("captureCard.addSubview(captureHint)\n", in: appearance) == 1)
        reporter.record("hide capture: the Appearance switch starts from Settings.hideHUDFromCapture",
                        count("hideCaptureSwitch.state = ", in: appearance) == 1
                            && count("hideCaptureSwitch.state = Settings.hideHUDFromCapture ? .on : .off\n",
                                     in: appearance) == 1)

        CaptureInventorySelfTest.run(reporter, root: root)
    }
}
