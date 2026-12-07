import AppKit

/// Anything whose capture visibility this file controls. Real panels and test fakes share one registry.
protocol CaptureExcludable: AnyObject {
    var sharingType: NSWindow.SharingType { get set }
}

extension NSWindow: CaptureExcludable {}

/// Hides registered windows from screenshots and recordings while `Settings.hideHUDFromCapture` is on,
/// except while the Deck mic flag is on. This is the only file in `Sources/App` that writes `sharingType`.
///
/// Everything here is main-thread only, apart from the poll tick, which runs on `pollQueue`.
enum CaptureExclusion {
    static let pollInterval: TimeInterval = 2.0

    /// How the poll reads the Deck. Only tests and probes reassign it, to pin the Deck state.
    static var deckReader: () -> DeckMicModel.Signal? = DeckMicSignal.read

    /// The Deck mic flag as last seen. False before the first result and whenever the poll is stopped.
    private(set) static var deckMicOn = false
    /// Bumped each time the poll starts or stops, so a late result from an earlier poll is dropped.
    private(set) static var generation = 0
    /// The generation of the last result applied. Equal to `generation` once the current poll has reported.
    private(set) static var appliedGeneration = -1
    /// Test-only: poll timers created minus cancelled.
    private(set) static var livePollTimers = 0

    private static let windows = NSHashTable<AnyObject>.weakObjects()
    private static let pollQueue = DispatchQueue(label: "vdhide.deckpoll", qos: .utility)
    private static var timer: DispatchSourceTimer?
    private static var observer: NSObjectProtocol?

    static func sharingType(hidden: Bool, deckMicOn: Bool) -> NSWindow.SharingType {
        hidden && !deckMicOn ? .none : .readOnly
    }

    /// Test-only: how many registered objects are still alive.
    static var registeredCount: Int {
        autoreleasepool { windows.allObjects.count }
    }

    /// Adds `window` to the weak registry and applies the current value at once.
    static func register(_ window: CaptureExcludable) {
        windows.add(window)
        apply(window)
    }

    /// Called once at launch; safe to call again. A launch with the switch already saved as on starts the
    /// poll here, because registering defaults posts no `didChange`.
    static func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: Settings.didChange, object: nil, queue: .main
            ) { _ in
                syncPoll()
                applyAll()
            }
        }
        syncPoll()
    }

    /// The poll exists exactly while the switch is on.
    private static func syncPoll() {
        let wanted = Settings.hideHUDFromCapture
        if wanted && timer == nil {
            startPoll()
        } else if !wanted && timer != nil {
            stopPoll()
        }
    }

    private static func startPoll() {
        generation += 1
        let started = generation
        let source = DispatchSource.makeTimerSource(queue: pollQueue)
        source.schedule(deadline: .now(), repeating: pollInterval, leeway: .milliseconds(50))
        source.setEventHandler { tick(generation: started) }
        timer = source
        livePollTimers += 1
        source.resume()
    }

    private static func stopPoll() {
        timer?.cancel()
        timer = nil
        livePollTimers -= 1
        generation += 1
        deckMicOn = false
    }

    /// One read, off main. No answer of any kind counts as off.
    private static func tick(generation started: Int) {
        let on = deckReader()?.on == true
        DispatchQueue.main.async {
            guard started == generation else { return }
            appliedGeneration = started
            guard on != deckMicOn else { return }
            deckMicOn = on
            applyAll()
        }
    }

    private static func applyAll() {
        // The pool drops the strong references `allObjects` hands out, so the registry stays weak.
        autoreleasepool {
            for case let window as CaptureExcludable in windows.allObjects {
                apply(window)
            }
        }
    }

    private static func apply(_ window: CaptureExcludable) {
        window.sharingType = sharingType(hidden: Settings.hideHUDFromCapture, deckMicOn: deckMicOn)
    }
}
