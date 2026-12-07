import Foundation

/// The chord keyboard on the tour pages, without AppKit: where it sits in the KEYS card, which frame it shows, and
/// when its timer runs. `FeatureTourPageView` draws from this and `--feature-tour-selftest` holds it.

/// `.live` plays the page's chords on a timer. `.fixed` is one frame with no timer, whatever the Mac's motion setting
/// (the render gate's captures).
enum FeatureTourPlaybackMode: Equatable {
    case live
    case fixed(item: Int, phase: FeatureTourKeyboard.Phase)
}

/// What the page's window and the app are doing, read when the page decides whether to play.
struct FeatureTourHostState: Equatable {
    var windowVisible: Bool
    var miniaturized: Bool
    var occlusionVisible: Bool
    var appHidden: Bool
}

/// Every event on which the page decides again (`updatePlayback`).
enum FeatureTourPlaybackTrigger: CaseIterable {
    case installed, movedToWindow, movingToWindow, occlusionChanged, miniaturized, deminiaturized, windowClosing,
         appHidden, appUnhidden, reduceMotionChanged
}

struct FeatureTourPlaybackFacts: Equatable {
    /// This is the controller's installed page.
    var installed: Bool
    /// Nil when the page has no window.
    var host: FeatureTourHostState?

    /// Whether the keyboard may move. The app need not be active. A closing window still reads visible, so the
    /// trigger says it.
    func eligible(on trigger: FeatureTourPlaybackTrigger) -> Bool {
        guard trigger != .windowClosing, installed, let host else { return false }
        return host.windowVisible && !host.miniaturized && host.occlusionVisible && !host.appHidden
    }
}

/// Which item and phase the keyboard shows.
struct FeatureTourPlaybackState: Equatable {
    private static let cycle: [FeatureTourKeyboard.Phase] = [.idle, .hold, .tap, .letGo]

    let count: Int
    let mode: FeatureTourPlaybackMode
    private(set) var item: Int
    private(set) var phase: FeatureTourKeyboard.Phase
    private(set) var reduceMotion: Bool

    init(count: Int, mode: FeatureTourPlaybackMode, reduceMotion: Bool) {
        self.count = count
        self.mode = mode
        switch mode {
        case .live:
            item = 0
            phase = reduceMotion ? FeatureTourKeyboard.stillPhase : .idle
            self.reduceMotion = reduceMotion
        case .fixed(let fixedItem, let fixedPhase):
            item = max(0, min(fixedItem, count - 1))
            phase = fixedPhase
            self.reduceMotion = false
        }
    }

    var wantsTimer: Bool { mode == .live && !reduceMotion && count > 0 }

    /// One timer tick: the next phase, and after letting go the next item, wrapping after the last.
    mutating func step() {
        guard wantsTimer, let at = Self.cycle.firstIndex(of: phase) else { return }
        if at + 1 < Self.cycle.count {
            phase = Self.cycle[at + 1]
        } else {
            item = (item + 1) % count
            phase = Self.cycle[0]
        }
    }

    /// A row click: that item from `hold`, or still with Reduce Motion on.
    mutating func select(_ target: Int) {
        guard mode == .live, target >= 0, target < count else { return }
        item = target
        phase = reduceMotion ? FeatureTourKeyboard.stillPhase : .hold
    }

    /// A change keeps the item: the still frame going on, the item's start coming off.
    mutating func setReduceMotion(_ on: Bool) {
        guard mode == .live, on != reduceMotion else { return }
        reduceMotion = on
        phase = on ? FeatureTourKeyboard.stillPhase : .idle
    }
}

/// One page's playback: the state and the one timer that steps it. The timer holds the player weakly, so a page that
/// is replaced or closed is released with its player.
final class FeatureTourPlayer {
    static let phaseSeconds: TimeInterval = 0.7

    private(set) var state: FeatureTourPlaybackState
    /// Called after the shown frame may have changed. Capture the view weakly.
    var onChange: (() -> Void)?
    /// How many timers this player has ever made (a self-test seam).
    private(set) var timersMade = 0
    private var timer: Timer?

    init(count: Int, mode: FeatureTourPlaybackMode, reduceMotion: Bool) {
        state = FeatureTourPlaybackState(count: count, mode: mode, reduceMotion: reduceMotion)
    }

    deinit { timer?.invalidate() }

    var isRunning: Bool { timer?.isValid == true }

    /// Idempotent: starts the timer if the page may play and has none, stops it if the page may not.
    func update(on trigger: FeatureTourPlaybackTrigger, facts: FeatureTourPlaybackFacts, reduceMotion: Bool) {
        let before = state
        state.setReduceMotion(reduceMotion)
        if facts.eligible(on: trigger) && state.wantsTimer {
            start()
        } else {
            stop()
        }
        if state != before { onChange?() }
    }

    func select(_ item: Int) {
        state.select(item)
        // The clicked chord's `hold` gets a whole beat, not what was left of the last one.
        if let timer, timer.isValid { timer.fireDate = Date(timeIntervalSinceNow: Self.phaseSeconds) }
        onChange?()
    }

    /// Fires the running timer by hand (a self-test seam). False when no timer runs.
    @discardableResult
    func fireTimer() -> Bool {
        guard let timer, timer.isValid else { return false }
        timer.fire()
        return true
    }

    private func start() {
        guard !isRunning else { return }
        let next = Timer(timeInterval: Self.phaseSeconds, repeats: true) { [weak self] _ in self?.tick() }
        // Common modes, so scrolling or a held button does not freeze the keyboard.
        RunLoop.main.add(next, forMode: .common)
        timer = next
        timersMade += 1
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        state.step()
        onChange?()
    }
}

/// The KEYS card with the keyboard in it: a keyboard column with the caption under it, a gutter, and the chord list,
/// across the card's 544 pt of content.
enum FeatureTourKeysLayout {
    static let keyboardColumn: CGFloat = 340
    static let gutter: CGFloat = 12
    static let listColumn: CGFloat = 192
    /// The key chips; the row labels have the rest of the list and wrap in it.
    static let chipColumn: CGFloat = 86
    static var labelColumn: CGFloat { listColumn - chipColumn }
    static let captionHeight: CGFloat = 32
    static let minimumRowHeight: CGFloat = 19
    /// The tallest a page may be at its natural height without scrolling.
    static let pageCap: CGFloat = 760

    static func boardHeight(unit: CGFloat) -> CGFloat { FeatureTourKeyboard.size(unit: unit).height.rounded(.up) + captionHeight }

    /// A row is as tall as the taller of its chip and its label.
    static func rowHeight(chip: CGFloat, label: CGFloat) -> CGFloat { max(minimumRowHeight, chip, label) }

    /// The card's content is as tall as the taller of its two columns.
    static func contentHeight(rows: [CGFloat], unit: CGFloat) -> CGFloat {
        max(rows.reduce(0, +), boardHeight(unit: unit))
    }

    static func fits(_ naturalHeight: CGFloat) -> Bool { naturalHeight <= pageCap }

    /// The key unit a page draws at: the usual one, and the small one only when the page would not fit with it.
    static func unit(naturalHeightAtFullScale height: CGFloat) -> CGFloat {
        fits(height) ? FeatureTourKeyboard.unit : FeatureTourKeyboard.smallUnit
    }
}
