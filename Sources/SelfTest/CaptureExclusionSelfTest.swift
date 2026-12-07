import AppKit

/// VDHIDE slice 1, part of the settings-defaults selftest. The Deck is always a pinned fake, so no row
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

        func set(_ signal: DeckMicModel.Signal?) { lock.lock(); answer = signal; lock.unlock() }
        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }
        var mainCallCount: Int { lock.lock(); defer { lock.unlock() }; return mainCalls }
        /// The next calls block in turn, one semaphore each.
        func block(_ semaphores: [DispatchSemaphore]) { lock.lock(); gates = semaphores; lock.unlock() }

        func read() -> DeckMicModel.Signal? {
            lock.lock()
            calls += 1
            if Thread.isMainThread { mainCalls += 1 }
            let gate = gates.isEmpty ? nil : gates.removeFirst()
            let now = answer
            lock.unlock()
            // Bounded, and never on main, so a broken poll turns rows red instead of hanging the run.
            if let gate = gate, !Thread.isMainThread { _ = gate.wait(timeout: .now() + 10) }
            return now
        }
    }

    private final class Writes {
        var values: [NSWindow.SharingType] = []
    }

    private final class FakeWindow: CaptureExcludable {
        let writes: Writes
        var sharingType: NSWindow.SharingType = .readOnly {
            didSet { writes.values.append(sharingType) }
        }
        init(_ writes: Writes = Writes()) { self.writes = writes }
        var hidden: Bool { sharingType == NSWindow.SharingType.none }
        var visible: Bool { sharingType == NSWindow.SharingType.readOnly }
    }

    private static let on = DeckMicModel.Signal(on: true, since: nil)
    private static let off = DeckMicModel.Signal(on: false, since: nil)

    static func run(_ reporter: SelfTestReporter) {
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

        // Launch comes first: it must be the first `start()` of this process.
        checkLaunch(reporter, deck)
        checkSettingsPath(reporter, deck)
        checkDeckPath(reporter, deck)
        checkOldGeneration(reporter, deck)
        checkRelease(reporter)
        checkSourceShape(reporter)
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
        guard let suite = UserDefaults(suiteName: suiteName) else {
            reporter.record("hide capture: scratch suite opens", false)
            return
        }
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }
        // A suite also searches the app's own domain, so a stored value there must be out of the way.
        let standard = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier ?? AppIdentity.bundleID
        let prior = (standard.persistentDomain(forName: domain) ?? [:])[key]
        standard.removeObject(forKey: key)
        defer { if let prior = prior { standard.set(prior, forKey: key) } }

        Settings.registerDefaults(suite)
        reporter.record("hide capture: registered default is off",
                        suite.object(forKey: key) as? Bool == false)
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

        let generation = CaptureExclusion.generation
        for _ in 0..<5 { NotificationCenter.default.post(name: Settings.didChange, object: nil) }
        CaptureExclusion.start()
        reporter.record("hide capture: repeated didChange and start() leave the one timer running",
                        CaptureExclusion.livePollTimers == 1 && CaptureExclusion.generation == generation,
                        "timers=\(CaptureExclusion.livePollTimers)")
        pump(0.5)
        let before = deck.callCount
        pump(4.0)
        let calls = deck.callCount - before
        reporter.record("hide capture: the call rate stays one per tick", (1...3).contains(calls),
                        "calls in 4 s=\(calls)")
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

        Settings.hideHUDFromCapture = false
        pump(0.5)
        let stopped = deck.callCount
        pump(3)
        reporter.record("hide capture: switch off stops the poll and clears the flag",
                        deck.callCount == stopped && !CaptureExclusion.deckMicOn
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
        window.writes.values = []

        // The old read returns "on" while the new poll's first read is still held.
        releaseOld.signal()
        let newStarted = wait { deck.callCount == calls + 2 }
        pump(0.3)
        reporter.record("hide capture: a result from an older generation changes nothing",
                        blocked && newStarted && window.hidden && !CaptureExclusion.deckMicOn
                            && CaptureExclusion.appliedGeneration != first
                            && CaptureExclusion.appliedGeneration != second)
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

        let helper = code("Sources/App/CaptureExclusion.swift")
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
    }
}
