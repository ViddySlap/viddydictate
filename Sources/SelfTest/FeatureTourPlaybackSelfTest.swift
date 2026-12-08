import Foundation

/// The chord keyboard on the pages, the pure half (part of `--feature-tour-selftest`): the playback state, when the
/// timer runs, the KEYS card's layout arithmetic, and the verdict of the render gate's pixel check. No window; the
/// timer is fired by hand. The AppKit half is `--feature-tour-render`.
enum FeatureTourPlaybackSelfTest {
    private typealias Phase = FeatureTourKeyboard.Phase

    static func check(_ r: SelfTestReporter) {
        checkState(r)
        checkEligibility(r)
        checkPlayer(r)
        checkLayout(r)
        checkPixelVerdict(r)
    }

    // MARK: - state

    private static func at(_ state: FeatureTourPlaybackState, _ item: Int, _ phase: Phase) -> Bool {
        state.item == item && state.phase == phase
    }

    private static func frame(_ state: FeatureTourPlaybackState) -> String { "\(state.item):\(state.phase)" }

    private static func stepped(_ state: inout FeatureTourPlaybackState, _ times: Int) {
        for _ in 0..<times { state.step() }
    }

    private static func checkState(_ r: SelfTestReporter) {
        var state = FeatureTourPlaybackState(count: 7, mode: .live, reduceMotion: false)
        var seen = [frame(state)]
        for _ in 0..<4 {
            state.step()
            seen.append(frame(state))
        }
        r.record("playback: idle, hold, tap, let go, then the next item",
                 seen == ["0:idle", "0:hold", "0:tap", "0:letGo", "1:idle"], seen.joined(separator: " "))
        r.record("playback: each phase lasts 0.7 s", FeatureTourPlayer.phaseSeconds == 0.7)

        state = FeatureTourPlaybackState(count: 7, mode: .live, reduceMotion: false)
        stepped(&state, 6)
        state.select(3)
        r.record("playback: a click on row 3 mid-cycle shows item 3 at hold", at(state, 3, .hold), frame(state))
        stepped(&state, 3)
        r.record("playback: and carries on to item 4", at(state, 4, .idle), frame(state))
        stepped(&state, 11)
        let last = frame(state)
        state.step()
        r.record("playback: through the last item and back to item 0", last == "6:letGo" && at(state, 0, .idle),
                 "\(last) then \(frame(state))")
        state.select(7)
        state.select(-1)
        r.record("playback: a row that is not there changes nothing", at(state, 0, .idle), frame(state))

        var still = FeatureTourPlaybackState(count: 7, mode: .live, reduceMotion: true)
        let first = frame(still)
        still.step()
        r.record("reduce motion: the first item, still at tap, and no timer wanted",
                 first == "0:tap" && at(still, 0, .tap) && !still.wantsTimer, frame(still))
        still.select(2)
        r.record("reduce motion: a click shows that item still", at(still, 2, .tap) && !still.wantsTimer,
                 frame(still))
        still.setReduceMotion(false)
        r.record("reduce motion switched off: playback resumes from that item", at(still, 2, .idle) && still.wantsTimer,
                 frame(still))
        stepped(&still, 5)
        still.setReduceMotion(true)
        r.record("reduce motion switched on mid-cycle: that item, still at tap",
                 at(still, 3, .tap) && !still.wantsTimer, frame(still))

        var fixed = FeatureTourPlaybackState(count: 7, mode: .fixed(item: 1, phase: .letGo), reduceMotion: true)
        fixed.setReduceMotion(true)
        fixed.step()
        fixed.select(3)
        r.record("a fixed frame ignores the motion setting, ticks and clicks",
                 at(fixed, 1, .letGo) && !fixed.wantsTimer, frame(fixed))
        let past = FeatureTourPlaybackState(count: 1, mode: .fixed(item: 4, phase: .tap), reduceMotion: false)
        r.record("a fixed item past the end is the last one", at(past, 0, .tap), frame(past))
    }

    // MARK: - eligibility

    private static let shown = FeatureTourHostState(windowVisible: true, miniaturized: false, occlusionVisible: true,
                                                    appHidden: false)
    private static let notYetShown = FeatureTourHostState(windowVisible: false, miniaturized: false,
                                                          occlusionVisible: false, appHidden: false)

    private static func facts(_ host: FeatureTourHostState?, installed: Bool = true) -> FeatureTourPlaybackFacts {
        FeatureTourPlaybackFacts(installed: installed, host: host)
    }

    private static func checkEligibility(_ r: SelfTestReporter) {
        let eligible = FeatureTourPlaybackTrigger.allCases.filter { facts(shown).eligible(on: $0) }
        r.record("an installed page in a shown window may play on every event but the window closing",
                 eligible == FeatureTourPlaybackTrigger.allCases.filter { $0 != .windowClosing },
                 "\(eligible.count) triggers")
        var hidden = shown, mini = shown, occluded = shown, away = shown
        hidden.windowVisible = false
        mini.miniaturized = true
        occluded.occlusionVisible = false
        away.appHidden = true
        let blocked = [facts(shown, installed: false), facts(nil), facts(hidden), facts(mini), facts(occluded),
                       facts(away)]
        r.record("not installed, no window, not visible, miniaturized, occluded and app hidden each stop it",
                 blocked.allSatisfy { !$0.eligible(on: .occlusionChanged) })
    }

    // MARK: - the player

    private static func live(_ count: Int = 7, reduceMotion: Bool = false) -> FeatureTourPlayer {
        FeatureTourPlayer(count: count, mode: .live, reduceMotion: reduceMotion)
    }

    private static func checkPlayer(_ r: SelfTestReporter) {
        // A first show, in the order the controller and AppKit make it.
        let player = live()
        player.update(on: .movedToWindow, facts: facts(notYetShown, installed: false), reduceMotion: false)
        player.update(on: .installed, facts: facts(notYetShown), reduceMotion: false)
        let before = player.isRunning
        player.update(on: .occlusionChanged, facts: facts(shown), reduceMotion: false)
        r.record("first show: no timer until the window is ordered front, then one on its occlusion change",
                 !before && player.isRunning && player.timersMade == 1, "before \(before), after \(player.isRunning)")
        player.update(on: .occlusionChanged, facts: facts(shown), reduceMotion: false)
        player.update(on: .installed, facts: facts(shown), reduceMotion: false)
        r.record("deciding twice makes no second timer", player.isRunning && player.timersMade == 1,
                 "\(player.timersMade) timer(s)")

        var changes = 0
        player.onChange = { changes += 1 }
        let fired = player.fireTimer()
        r.record("the timer's own firing steps the keyboard and says so",
                 fired && player.state.phase == .hold && changes == 1, "\(player.state.phase)")
        player.select(3)
        r.record("a click on a playing page restarts that item at hold on the same timer",
                 player.state.item == 3 && player.state.phase == .hold && player.isRunning && player.timersMade == 1
                    && changes == 2)

        var miniature = shown, away = shown
        miniature.miniaturized = true
        away.appHidden = true
        let pairs: [(String, FeatureTourPlaybackTrigger, FeatureTourHostState, FeatureTourPlaybackTrigger)] = [
            ("hide and unhide", .appHidden, away, .appUnhidden),
            ("miniaturize and back", .miniaturized, miniature, .deminiaturized),
            ("close and reopen", .windowClosing, shown, .occlusionChanged),
        ]
        for (name, off, host, on) in pairs {
            player.update(on: off, facts: facts(host), reduceMotion: false)
            let stopped = !player.isRunning && !player.fireTimer()
            player.update(on: on, facts: facts(shown), reduceMotion: false)
            r.record("\(name): the timer stops, then runs again", stopped && player.isRunning)
        }
        player.update(on: .installed, facts: facts(shown, installed: false), reduceMotion: false)
        r.record("a replaced page stops", !player.isRunning)

        player.update(on: .installed, facts: facts(shown), reduceMotion: false)
        player.update(on: .reduceMotionChanged, facts: facts(shown), reduceMotion: true)
        let still = !player.isRunning && player.state.phase == .tap && player.state.item == 3
        player.update(on: .reduceMotionChanged, facts: facts(shown), reduceMotion: false)
        r.record("reduce motion changing while shown stops playback, then resumes from that item",
                 still && player.isRunning && player.state.item == 3)

        let measured = live()
        measured.update(on: .movedToWindow, facts: facts(shown, installed: false), reduceMotion: false)
        measured.update(on: .occlusionChanged, facts: facts(shown, installed: false), reduceMotion: false)
        r.record("a page that was never installed never makes a timer", measured.timersMade == 0)

        weak var released: FeatureTourPlayer?
        var ran = false
        do {
            let dropped = live()
            dropped.update(on: .installed, facts: facts(shown), reduceMotion: false)
            ran = dropped.isRunning
            released = dropped
        }
        r.record("a dropped player is released although its timer was running", ran && released == nil)
    }

    // MARK: - layout

    private static func checkLayout(_ r: SelfTestReporter) {
        typealias Layout = FeatureTourKeysLayout
        r.record("keys card: 340 keyboard, 12 gutter and 192 list fill 544, with an 86 chip column",
                 Layout.keyboardColumn + Layout.gutter + Layout.listColumn == 544 && Layout.chipColumn == 86
                    && Layout.labelColumn == 106 && Layout.captionHeight == 32)
        r.record("both keyboard sizes fit the keyboard column",
                 FeatureTourKeyboard.size(unit: FeatureTourKeyboard.unit).width <= Layout.keyboardColumn
                    && FeatureTourKeyboard.size(unit: FeatureTourKeyboard.smallUnit).width <= Layout.keyboardColumn)
        let full = Layout.boardHeight(unit: FeatureTourKeyboard.unit)
        let small = Layout.boardHeight(unit: FeatureTourKeyboard.smallUnit)
        r.record("the keyboard and its caption are 183 pt, 157 at the small scale", full == 183 && small == 157,
                 "\(full), \(small)")
        r.record("a row is as tall as the taller of its chip and label, and at least 19",
                 Layout.rowHeight(chip: 17, label: 17) == 19 && Layout.rowHeight(chip: 17, label: 32) == 32
                    && Layout.rowHeight(chip: 33, label: 17) == 33)
        r.record("the card is as tall as the taller column",
                 Layout.contentHeight(rows: [32, 19], unit: FeatureTourKeyboard.unit) == 183
                    && Layout.contentHeight(rows: Array(repeating: 32, count: 7), unit: FeatureTourKeyboard.unit) == 224)
        r.record("a page of 760 fits and one over it does not",
                 Layout.pageCap == 760 && Layout.fits(760) && !Layout.fits(760.5) && !Layout.fits(761))
        r.record("only a page over 760 at full size takes the small keyboard",
                 Layout.unit(naturalHeightAtFullScale: 760) == 23 && Layout.unit(naturalHeightAtFullScale: 761) == 19)

        var map = HotkeyMap.defaults()
        let usual = FeatureTour.cancelChipLabel(map: map)
        map.assign(.regular(keyCode: 40, label: "\u{21E7}K", shift: true), to: .wakeup)
        let rebound = FeatureTour.cancelChipLabel(map: map)
        r.record("the Cancel row's chip is the wakeup as held, then Esc",
                 usual == "right \u{2325} Esc" && rebound == "K Esc", "\(usual), \(rebound)")
    }

    // MARK: - the pixel check's verdict

    /// A stand-in capture built from a paint: each cap is wholly its lit colour.
    private static func verdict(_ paint: KeyboardPaint, unit: CGFloat, letGo: Bool,
                                missing: CGRect? = nil) -> [String] {
        let rects = FeatureTourKeyboard.keyRects(unit: unit)
        func lit(_ tint: FeatureTourKeyboardPixelCheck.Tint) -> [KeyPlace] {
            tint == .tap ? paint.tapLit : paint.holdLit.filter { !paint.tapLit.contains($0) }
        }
        return FeatureTourKeyboardPixelCheck.problems(unit: unit, letGo: letGo, share: { area, tint in
            if let missing, area == FeatureTourKeyboardPixelCheck.inside(missing, unit: unit) { return nil }
            let covered = lit(tint).compactMap { rects[$0]?.intersection(area) }
                .filter { !$0.isNull }.map { $0.width * $0.height }.reduce(0, +)
            return Double(covered / (area.width * area.height))
        }, anywhere: { lit($0).isEmpty ? 0 : 0.01 })
    }

    private static func checkPixelVerdict(_ r: SelfTestReporter) {
        var map = HotkeyMap.defaults()
        map.assign(.regular(keyCode: 40, label: "K"), to: .command(.lock))
        guard let page = FeatureTour.pages.first(where: { $0.id == "dictation" }) else {
            r.record("pixel check: there is a Dictation page", false)
            return
        }
        let items = FeatureTour.chordItems(page: page, map: map)
        guard items.count > 1, items[1].id == "lock" else {
            r.record("pixel check: Dictation's item 1 is Lock", false)
            return
        }
        var passes: [String] = []
        var swapped: [Bool] = []
        for unit in [FeatureTourKeyboard.unit, FeatureTourKeyboard.smallUnit] {
            let tap = FeatureTourKeyboard.paint(item: items[1], phase: .tap)
            passes += verdict(tap, unit: unit, letGo: false)
            passes += verdict(FeatureTourKeyboard.paint(item: items[1], phase: .letGo), unit: unit, letGo: true)
            var wrong = tap
            wrong.tapLit = [.space]
            swapped.append(!verdict(wrong, unit: unit, letGo: false).isEmpty)
            swapped.append(!verdict(tap, unit: unit, letGo: true).isEmpty)
        }
        r.record("pixel check: Lock on K passes at tap and let go, at both scales", passes.isEmpty,
                 passes.joined(separator: "; "))
        r.record("pixel check: Space painted for K, or a cap still lit at let go, is caught",
                 swapped.count == 4 && swapped.allSatisfy { $0 })
        checkPixelPredicates(items[1], r)
    }

    /// One thing wrong at a time, everything else painted right: each predicate has to catch its own.
    private static func checkPixelPredicates(_ lock: ChordItem, _ r: SelfTestReporter) {
        typealias Check = FeatureTourKeyboardPixelCheck
        let tap = FeatureTourKeyboard.paint(item: lock, phase: .tap)
        let released = FeatureTourKeyboard.paint(item: lock, phase: .letGo)
        var noK = tap, spaceToo = tap, noHold = tap, stray = released
        noK.tapLit = []
        spaceToo.tapLit.append(.space)
        noHold.holdLit = []
        stray.holdLit = [.a]
        let cases: [(String, KeyboardPaint, Bool, String)] = [
            ("K without its amber", noK, false, "K lacks the tap colour"),
            ("amber on Space as well", spaceToo, false, "Space carries the tap colour"),
            ("Right Option not held", noHold, false, "Right Option lacks the hold colour"),
            ("an unrelated cap lit at let go", stray, true, "a cap carries the hold colour"),
        ]
        for (name, paint, letGo, expected) in cases {
            let found = [FeatureTourKeyboard.unit, FeatureTourKeyboard.smallUnit].map {
                verdict(paint, unit: $0, letGo: letGo)
            }
            r.record("pixel check: \(name), alone, is caught",
                     found.allSatisfy { $0.count == 1 && $0[0].hasPrefix(expected) },
                     found.map { $0.joined(separator: "; ") }.joined(separator: " | "))
        }

        let unit = FeatureTourKeyboard.unit
        let gone = [Check.k, Check.space, Check.rightOption].map {
            verdict(released, unit: unit, letGo: true, missing: $0)
        }
        r.record("pixel check: a cap with no sample at let go is a failure, not an unlit cap",
                 gone.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.hasSuffix("no sample") } },
                 gone.map { "\($0.count)" }.joined(separator: ","))
        let board = Check.problems(unit: unit, letGo: true, share: { _, _ in 0 }, anywhere: { _ in nil })
        r.record("pixel check: no sample of the whole keyboard is a failure", !board.isEmpty)

        var wrong = tap
        wrong.tapLit = [.space]
        let swap = verdict(wrong, unit: unit, letGo: false)
        let others = [[], ["no capture"], verdict(noK, unit: unit, letGo: false),
                      verdict(spaceToo, unit: unit, letGo: false), swap + ["Right Option lacks the hold colour (0%)"],
                      verdict(wrong, unit: unit, letGo: false, missing: Check.k)]
        r.record("pixel check: only the wrong-cap verdict satisfies the swap control",
                 Check.isSwapVerdict(swap) && !others.contains(where: Check.isSwapVerdict),
                 swap.joined(separator: "; "))
    }
}

/// The render gate's pixel check: which caps carry which colour. The cap rects and colours are written out here from
/// the layout constants and the mock-up, never read from `FeatureTourKeyboard`, so a wrong place cannot pass itself.
enum FeatureTourKeyboardPixelCheck {
    enum Tint: CaseIterable {
        case hold, tap

        /// 0x3fd46a and 0xffb547.
        var rgb: (r: CGFloat, g: CGFloat, b: CGFloat) {
            switch self {
            case .hold: return (0x3f / 255.0, 0xd4 / 255.0, 0x6a / 255.0)
            case .tap: return (0xff / 255.0, 0xb5 / 255.0, 0x47 / 255.0)
            }
        }
    }

    /// In key units from the drawing's top left: 1 unit of margin and function row above the number row.
    static let k = CGRect(x: 8.75, y: 3, width: 1, height: 1)
    static let space = CGRect(x: 4.25, y: 5, width: 4, height: 1)
    static let rightOption = CGRect(x: 9.5, y: 5, width: 1, height: 1)

    /// The inside of a cap in points, clear of the gap to its neighbour and of its edge.
    static func inside(_ cap: CGRect, unit: CGFloat) -> CGRect {
        let gap = unit * 3 / 34
        return CGRect(x: cap.minX * unit + 1.5, y: cap.minY * unit + 1.5, width: cap.width * unit - gap - 3,
                      height: cap.height * unit - gap - 3)
    }

    /// Lock rebound to K, Dictation item 1. `share` is the part of a rect (keyboard points) in a tint, `anywhere`
    /// that part of the whole keyboard; nil from either is a capture with nothing there to judge, which fails.
    static func problems(unit: CGFloat, letGo: Bool, share: (CGRect, Tint) -> Double?,
                         anywhere: (Tint) -> Double?) -> [String] {
        var problems: [String] = []
        func expect(_ name: String, _ cap: CGRect, _ tint: Tint, lit: Bool) {
            guard let part = share(inside(cap, unit: unit), tint) else {
                problems.append("\(name): no sample")
                return
            }
            // A lit cap is mostly its colour; its legend takes the rest.
            if lit ? part < 0.4 : part > 0.02 {
                problems.append("\(name) \(lit ? "lacks" : "carries") the \(tint) colour (\(Int(part * 100))%)")
            }
        }
        if letGo {
            for tint in Tint.allCases {
                for (name, cap) in [("K", k), ("Space", space), ("Right Option", rightOption)] {
                    expect(name, cap, tint, lit: false)
                }
                guard let part = anywhere(tint) else {
                    problems.append("the keyboard: no sample")
                    continue
                }
                if part > 0.001 { problems.append("a cap carries the \(tint) colour") }
            }
        } else {
            expect("K", k, .tap, lit: true)
            expect("Space", space, .tap, lit: false)
            expect("Right Option", rightOption, .hold, lit: true)
        }
        return problems
    }

    /// The verdict Space painted where K belongs must give, and nothing else: K unlit and Space lit.
    static func isSwapVerdict(_ problems: [String]) -> Bool {
        problems.count == 2 && problems[0].hasPrefix("K lacks the tap colour")
            && problems[1].hasPrefix("Space carries the tap colour")
    }
}
