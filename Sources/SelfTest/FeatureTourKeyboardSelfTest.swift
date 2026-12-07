import Foundation

/// The chord keyboard's rows, run inside `--feature-tour-selftest`: the chord items, where each key is drawn, what
/// each phase paints, and the key rects at both scales. Pure; the drawing itself is not looked at here.
enum FeatureTourKeyboardSelfTest {
    private typealias K = FeatureTourKeyboard
    private typealias Arrow = KeyboardPaint.Arrow

    static func check(_ r: SelfTestReporter) {
        checkPlaces(r)
        checkItems(r)
        checkBindings(r)
        checkUnplaced(r)
        checkPaint(r)
        checkGeometry(r)
    }

    // MARK: - Helpers

    private static func map(wakeup: KeySpec? = nil, _ bindings: [(HotkeyCommand, KeySpec)] = []) -> HotkeyMap {
        var map = HotkeyMap.defaults()
        if let wakeup { map.assign(wakeup, to: .wakeup) }
        for (command, key) in bindings { map.assign(key, to: .command(command)) }
        return map
    }

    private static func items(_ pageID: String, _ map: HotkeyMap = .defaults()) -> [ChordItem] {
        FeatureTour.pages.first { $0.id == pageID }.map { FeatureTour.chordItems(page: $0, map: map) } ?? []
    }

    private static func item(_ id: String, on pageID: String, _ map: HotkeyMap = .defaults()) -> ChordItem? {
        items(pageID, map).first { $0.id == id }
    }

    private static func keys(_ item: ChordItem?, hold: [KeyPlace], tap: KeyPlace?) -> Bool {
        item?.holds == hold && item?.tap == tap && item?.drawable == true
    }

    private static func describe(_ item: ChordItem?) -> String {
        guard let item else { return "no item" }
        return "holds \(item.holds.map(\.rawValue)) tap \(item.tap?.rawValue ?? "-") drawable \(item.drawable)"
    }

    private static let f13 = KeySpec.regular(keyCode: 105, label: "F13")
    private static let keyK = KeySpec.regular(keyCode: 40, label: "K")

    // MARK: - Places

    private static func checkPlaces(_ r: SelfTestReporter) {
        let defaults = HotkeyMap.defaults()
        let expected: [String: KeyPlace] = [
            "wakeup": .rightOption, "lock": .space, "cleanupToggle": .slash, "undo": .z, "levelUp": .equal,
            "levelDown": .minus, "cleanupSelection": .p, "email": .m, "searchLocal": .l, "searchGemini": .g,
            "notes": .n, "dictionary": .d, "bullseyeToggle": .b, "history": .h, "recentDictations": .h,
        ]
        let wrong = FeatureTour.builtInSlots.filter { slot in
            let key: KeySpec
            switch slot {
            case .wakeup: key = defaults.wakeup
            case .command(let command): key = defaults.key(for: command)
            }
            let place = K.place(for: key)
            return place == nil || place != expected[FeatureTour.token(for: slot)]
        }
        r.record("every built-in slot's default key has its place", wrong.isEmpty,
                 wrong.map(FeatureTour.token(for:)).joined(separator: ","))

        let rightShift = K.place(for: .modifier(mask: 0x04, label: "right shift"))
        let keyH = K.place(for: .regular(keyCode: 0x04, label: "H"))
        r.record("0x04 is right Shift as a mask and H as a key code", rightShift == .rightShift && keyH == .h,
                 "mask \(rightShift?.rawValue ?? "-"), code \(keyH?.rawValue ?? "-")")
        r.record("a number only the other table knows has no place",
                 K.place(for: .regular(keyCode: 0x40, label: "F17")) == nil
                    && K.place(for: .modifier(mask: 0x31, label: "mod")) == nil)

        let sides: [KeyPlace] = [.rightOption, .leftOption, .rightCommand, .leftCommand, .rightControl,
                                 .leftControl, .rightShift, .leftShift, .fn]
        let placed = KeyNaming.modifiers.map { K.place(for: .modifier(mask: $0.mask, label: $0.label)) }
        r.record("every modifier the Hotkeys tab can capture has its own sided cap", placed == sides.map(Optional.some))

        // Between them the two tables reach every cap, and no two key codes share one.
        let regular = (0...Int64(127)).compactMap { K.place(for: .regular(keyCode: $0, label: "")) }
        let modifiers = KeyNaming.modifiers.compactMap { K.place(for: .modifier(mask: $0.mask, label: "")) }
        r.record("every cap is reached by exactly one key",
                 regular.count + modifiers.count == KeyPlace.allCases.count
                    && Set(regular + modifiers).count == KeyPlace.allCases.count,
                 "\(regular.count) regular, \(modifiers.count) modifiers, \(KeyPlace.allCases.count) caps")
    }

    // MARK: - Items

    private static func checkItems(_ r: SelfTestReporter) {
        let wrongOrder = FeatureTour.pages.filter { page in
            let ids = FeatureTour.chordItems(page: page, map: .defaults()).map(\.id)
            return ids.filter { $0 != ChordItem.cancelID } != page.commands.map(FeatureTour.token(for:))
        }
        r.record("one chord item per slot, in the page's order", wrongOrder.isEmpty,
                 wrongOrder.map(\.id).joined(separator: ","))
        let dictation = items("dictation").map(\.id)
        let cancelPages = FeatureTour.pages.filter { items($0.id).contains { $0.id == ChordItem.cancelID } }
        r.record("only Dictation adds Cancel, straight after Lock",
                 cancelPages.map(\.id) == ["dictation"]
                    && Array(dictation.prefix(4)) == ["wakeup", "lock", "cancel", "undo"],
                 dictation.joined(separator: ","))
        let labels = items("dictation").prefix(3).map(\.label)
        r.record("rows are labelled as the keys card labels them",
                 labels == [FeatureTour.wakeupRowLabel, "Lock / latch", "Cancel the take"],
                 labels.joined(separator: " | "))

        let cancel = item("cancel", on: "dictation")
        r.record("Cancel holds the wakeup and taps Esc", keys(cancel, hold: [.rightOption], tap: .esc),
                 describe(cancel))
        let rebound = map(wakeup: .modifier(mask: 0x08, label: "left cmd"), [(.lock, keyK)])
        let moved = item("cancel", on: "dictation", rebound)
        r.record("Cancel holds a rebound wakeup and still taps Esc",
                 keys(moved, hold: [.leftCommand], tap: .esc)
                    && moved?.caption == "Hold left cmd, tap Esc, let go", describe(moved))

        let captions = [item("wakeup", on: "welcome")?.caption, item("lock", on: "dictation")?.caption,
                        item("history", on: "dictation")?.caption, item("recentDictations", on: "dictation")?.caption]
        r.record("captions say the chord with the live key names",
                 captions == ["Hold right \u{2325}, talk, let go", "Hold right \u{2325}, tap Space, let go",
                              "Hold right \u{2325} and Shift, tap H, let go", "Hold right \u{2325}, tap H, let go"],
                 captions.map { $0 ?? "-" }.joined(separator: " | "))
        r.record("a rebound key is named in its caption",
                 item("lock", on: "dictation", rebound)?.caption == "Hold left cmd, tap K, let go")

        let talk = item("wakeup", on: "bullseye")
        r.record("the wakeup-only item holds the wakeup and talks",
                 keys(talk, hold: [.rightOption], tap: nil) && talk?.talk == true
                    && items("dictation").filter(\.talk).map(\.id) == ["wakeup"], describe(talk))
        let ask = item("wakeup", on: "ask-back")
        r.record("on Ask-back the wakeup is a tap, not a hold",
                 keys(ask, hold: [], tap: .rightOption) && ask?.talk == false
                    && ask?.caption == "Tap right \u{2325} once for the first answer, twice for the second; "
                        + "hold it to say your own", describe(ask))
    }

    // MARK: - Rebinding

    private static func checkBindings(_ r: SelfTestReporter) {
        let history = item("history", on: "dictation")
        let recent = item("recentDictations", on: "dictation")
        r.record("History and Recent both tap H and only the Shift-bound one holds Shift",
                 keys(history, hold: [.rightOption, .leftShift], tap: .h)
                    && keys(recent, hold: [.rightOption], tap: .h),
                 "history \(describe(history)); recent \(describe(recent))")
        let swapped = map([(.history, .regular(keyCode: 4, label: "H")),
                           (.recentDictations, .regular(keyCode: 4, label: "\u{21E7}H", shift: true))])
        r.record("swapping the two H bindings moves Shift with them",
                 keys(item("history", on: "dictation", swapped), hold: [.rightOption], tap: .h)
                    && keys(item("recentDictations", on: "dictation", swapped),
                            hold: [.rightOption, .leftShift], tap: .h))

        let grave = map(wakeup: .regular(keyCode: 50, label: "`"))
        let regular = item("lock", on: "dictation", grave)
        r.record("a regular-key wakeup is held on its own cap", keys(regular, hold: [.grave], tap: .space),
                 describe(regular))
        let modifier = item("lock", on: "dictation", map(wakeup: .modifier(mask: 0x04, label: "right shift")))
        r.record("a rebound modifier wakeup is held on its sided cap",
                 keys(modifier, hold: [.rightShift], tap: .space), describe(modifier))
        let chord = item("lock", on: "dictation", map([(.lock, .modifier(mask: 0x10, label: "right cmd"))]))
        r.record("a modifier used as the chord is tapped on its sided cap",
                 keys(chord, hold: [.rightOption], tap: .rightCommand), describe(chord))
    }

    // MARK: - No place

    private static func checkUnplaced(_ r: SelfTestReporter) {
        let blank = KeyboardPaint()
        func allBlank(_ item: ChordItem) -> Bool {
            K.Phase.allCases.allSatisfy { K.paint(item: item, phase: $0) == blank } && K.stillPaint(item: item) == blank
        }
        let tap = item("lock", on: "dictation", map([(.lock, f13)]))
        r.record("an unplaceable tap key lights nothing, the wakeup included",
                 tap.map { !$0.drawable && allBlank($0) && $0.caption == "Hold right \u{2325}, tap F13, let go" } == true,
                 describe(tap))
        let held = map(wakeup: f13, [(.lock, keyK)])
        let lock = item("lock", on: "dictation", held)
        r.record("an unplaceable wakeup with Lock on K lights nothing",
                 lock.map { $0.tap == .k && !$0.drawable && allBlank($0) } == true, describe(lock))
        let all = items("dictation", held) + items("welcome", held) + items("ask-back", held)
        r.record("with an unplaceable wakeup no chord draws, and each keeps its row and caption",
                 !all.isEmpty && all.allSatisfy { !$0.drawable && allBlank($0) && !$0.caption.isEmpty }
                    && items("dictation", held).count == items("dictation").count)
    }

    // MARK: - Paint

    private static func checkPaint(_ r: SelfTestReporter) {
        guard let history = item("history", on: "dictation"), let talk = item("wakeup", on: "welcome"),
              let ask = item("wakeup", on: "ask-back") else {
            r.record("the paint rows have their items", false)
            return
        }
        let holds: [KeyPlace] = [.rightOption, .leftShift]
        let holdArrows = holds.map { Arrow(word: .hold, place: $0) }
        r.record("idle paints a plain keyboard", K.paint(item: history, phase: .idle) == KeyboardPaint())
        r.record("hold lights the held caps under HOLD arrows",
                 K.paint(item: history, phase: .hold) == KeyboardPaint(holdLit: holds, arrows: holdArrows))
        let tapped = KeyboardPaint(holdLit: holds, tapLit: [.h], arrows: holdArrows + [Arrow(word: .tap, place: .h)])
        r.record("tap keeps the holds and lights the tapped cap under TAP",
                 K.paint(item: history, phase: .tap) == tapped)
        r.record("letting go lights nothing and puts UP over each held cap",
                 K.paint(item: history, phase: .letGo)
                    == KeyboardPaint(arrows: holds.map { Arrow(word: .up, place: $0) }))
        let talking = KeyboardPaint(holdLit: [.rightOption], arrows: [Arrow(word: .hold, place: .rightOption)],
                                    talk: true)
        r.record("the wakeup-only item says talk in the tap phase only, with no tapped cap",
                 K.paint(item: talk, phase: .tap) == talking
                    && K.Phase.allCases.filter { K.paint(item: talk, phase: $0).talk } == [.tap])
        let askTap = KeyboardPaint(tapLit: [.rightOption], arrows: [Arrow(word: .tap, place: .rightOption)])
        r.record("Ask-back's wakeup paints as a tap and never as a hold",
                 K.paint(item: ask, phase: .tap) == askTap
                    && K.Phase.allCases.allSatisfy { K.paint(item: ask, phase: $0).holdLit.isEmpty })
        r.record("the Reduce Motion still frame is the tap frame",
                 K.stillPaint(item: history) == tapped && K.stillPaint(item: talk) == talking
                    && K.stillPaint(item: ask) == askTap)
        let shiftWakeup = item("history", on: "dictation", map(wakeup: .modifier(mask: 0x02, label: "left shift")))
        r.record("a Left Shift wakeup on a Shift chord draws one HOLD arrow",
                 shiftWakeup.map { K.paint(item: $0, phase: .hold).arrows == [Arrow(word: .hold, place: .leftShift)] }
                    == true)
    }

    // MARK: - Geometry

    private static func checkGeometry(_ r: SelfTestReporter) {
        r.record("the two scales are 23 and 19 pt", K.unit == 23 && K.smallUnit == 19)
        for (unit, height) in [(K.unit, CGFloat(150)), (K.smallUnit, CGFloat(124))] {
            let rects = K.keyRects(unit: unit)
            let size = K.size(unit: unit)
            let bounds = CGRect(origin: .zero, size: size)
            let at = "at \(Int(unit)) pt"
            r.record("every cap has a rect inside the drawing \(at)",
                     rects.count == KeyPlace.allCases.count && rects.values.allSatisfy {
                         $0.width > 0 && $0.height > 0 && $0.minX >= 0 && $0.minY >= 0
                             && $0.maxX <= bounds.maxX + 0.001 && $0.maxY <= bounds.maxY + 0.001
                     })
            var overlaps: [String] = []
            let all = KeyPlace.allCases
            for (index, first) in all.enumerated() {
                for second in all.dropFirst(index + 1) {
                    guard let a = rects[first], let b = rects[second] else { continue }
                    if min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0.001
                        && min(a.maxY, b.maxY) - max(a.minY, b.minY) > 0.001 {
                        overlaps.append("\(first.rawValue)/\(second.rawValue)")
                    }
                }
            }
            r.record("no two caps overlap \(at)", overlaps.isEmpty, overlaps.joined(separator: " "))
            r.record("the keyboard is about \(Int(height)) pt tall and fits the 340 pt column \(at)",
                     abs(size.height - height) <= 2 && size.width <= 340,
                     String(format: "%.2f x %.2f", Double(size.width), Double(size.height)))
        }
    }
}
