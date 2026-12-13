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
        checkKeyCodes(r)
        checkRowOrder(r)
        checkPages(r)
        checkPlacedWakeup(r)
        checkShiftWakeups(r)
        checkDoubledCap(r)
        checkCapNamedWakeups(r)
        checkMaskCodeTwins(r)
        checkTalkCaption(r)
        checkTalkUnderEveryWakeup(r)
        checkLegendFit(r)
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
            "notes": .n, "dictionary": .d, "bullseyeToggle": .b, "history": .h, "recentDictations": .h, "recentClipboard": .c,
        ]
        let wrong = FeatureTour.builtInSlots.filter { slot in
            let key: KeySpec
            switch slot {
            case .wakeup: key = defaults.wakeup
            case .command(let command):
                guard let bound = defaults.key(for: command) else { return true }
                key = bound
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
        r.record("a Left Shift wakeup on a Shift chord names that one hold once",
                 shiftWakeup?.caption == "Hold left shift, tap H, let go"
                    && shiftWakeup.map { keys($0, hold: [.leftShift], tap: .h)
                        && K.paint(item: $0, phase: .letGo).arrows == [Arrow(word: .up, place: .leftShift)] } == true,
                 shiftWakeup?.caption ?? "no item")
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

    // MARK: - Independent expectations

    /// macOS's virtual key codes by physical US ANSI cap (`kVK_*`), written out here apart from the view's table.
    private static let virtualCodes: [(KeyPlace, Int64)] = [
        (.a, 0x00), (.s, 0x01), (.d, 0x02), (.f, 0x03), (.h, 0x04), (.g, 0x05), (.z, 0x06), (.x, 0x07), (.c, 0x08),
        (.v, 0x09), (.b, 0x0B), (.q, 0x0C), (.w, 0x0D), (.e, 0x0E), (.r, 0x0F), (.y, 0x10), (.t, 0x11), (.one, 0x12),
        (.two, 0x13), (.three, 0x14), (.four, 0x15), (.six, 0x16), (.five, 0x17), (.equal, 0x18), (.nine, 0x19),
        (.seven, 0x1A), (.minus, 0x1B), (.eight, 0x1C), (.zero, 0x1D), (.rightBracket, 0x1E), (.o, 0x1F), (.u, 0x20),
        (.leftBracket, 0x21), (.i, 0x22), (.p, 0x23), (.returnKey, 0x24), (.l, 0x25), (.j, 0x26), (.quote, 0x27),
        (.k, 0x28), (.semicolon, 0x29), (.backslash, 0x2A), (.comma, 0x2B), (.slash, 0x2C), (.n, 0x2D), (.m, 0x2E),
        (.period, 0x2F), (.tab, 0x30), (.space, 0x31), (.grave, 0x32), (.delete, 0x33), (.esc, 0x35),
        (.capsLock, 0x39), (.f5, 0x60), (.f6, 0x61), (.f7, 0x62), (.f3, 0x63), (.f8, 0x64), (.f9, 0x65),
        (.f11, 0x67), (.f10, 0x6D), (.f12, 0x6F), (.f4, 0x76), (.f2, 0x78), (.f1, 0x7A), (.leftArrow, 0x7B),
        (.rightArrow, 0x7C), (.downArrow, 0x7D), (.upArrow, 0x7E),
    ]

    private static func checkKeyCodes(_ r: SelfTestReporter) {
        let wrong = (0...Int64(127)).filter { code in
            K.place(for: .regular(keyCode: code, label: "")) != virtualCodes.first { $0.1 == code }?.0
        }
        r.record("each virtual key code lands on its own physical cap, and no other code lands anywhere",
                 wrong.isEmpty, wrong.map { "\($0)" }.joined(separator: ","))
    }

    /// The US ANSI rows, left to right. The bottom row's up arrow stands for the stacked up and down column.
    private static let ansiRows: [[KeyPlace]] = [
        [.esc, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12],
        [.grave, .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .zero, .minus, .equal, .delete],
        [.tab, .q, .w, .e, .r, .t, .y, .u, .i, .o, .p, .leftBracket, .rightBracket, .backslash],
        [.capsLock, .a, .s, .d, .f, .g, .h, .j, .k, .l, .semicolon, .quote, .returnKey],
        [.leftShift, .z, .x, .c, .v, .b, .n, .m, .comma, .period, .slash, .rightShift],
        [.fn, .leftControl, .leftOption, .leftCommand, .space, .rightCommand, .rightOption, .rightControl,
         .leftArrow, .upArrow, .rightArrow],
    ]

    private static func checkRowOrder(_ r: SelfTestReporter) {
        for unit in [K.unit, K.smallUnit] {
            let rects = K.keyRects(unit: unit)
            var wrong: [String] = []
            var above = -CGFloat.infinity
            for (index, row) in ansiRows.enumerated() {
                let caps = row.compactMap { rects[$0] }
                guard caps.count == row.count, let top = caps.first?.minY else {
                    wrong.append("row \(index) incomplete")
                    continue
                }
                if top <= above { wrong.append("row \(index) not below the one before") }
                above = top
                for (place, cap) in zip(row, caps) where abs(cap.minY - top) > 0.001 {
                    wrong.append("\(place.rawValue) off its row")
                }
                for (column, pair) in zip(caps, caps.dropFirst()).enumerated() where pair.0.maxX > pair.1.minX {
                    wrong.append("\(row[column + 1].rawValue) out of order")
                }
            }
            r.record("the caps sit in US ANSI row and column order at \(Int(unit)) pt", wrong.isEmpty,
                     wrong.joined(separator: ", "))

            let stacked: Bool
            if let up = rects[.upArrow], let down = rects[.downArrow], let left = rects[.leftArrow],
               let right = rects[.rightArrow] {
                stacked = abs(up.minX - down.minX) < 0.001 && abs(up.width - down.width) < 0.001
                    && up.maxY <= down.minY && abs(up.minY - left.minY) < 0.001
                    && abs(down.maxY - left.maxY) < 0.001 && left.maxX <= down.minX && down.maxX <= right.minX
            } else {
                stacked = false
            }
            r.record("up is stacked over down between left and right at \(Int(unit)) pt", stacked)
        }
    }

    /// Every page's items, in order, by id.
    private static let pageIDs: [(String, [String])] = [
        ("welcome", ["wakeup"]),
        ("permissions", []),
        ("dictation", ["wakeup", "lock", "cancel", "undo", "dictionary", "history", "recentDictations", "recentClipboard"]),
        ("bullseye", ["wakeup", "bullseyeToggle"]),
        ("cleanup", ["wakeup", "cleanupToggle", "levelUp", "levelDown"]),
        ("ask-back", ["wakeup", "cleanupSelection"]),
        ("providers", []),
        ("local-models", []),
        ("selection", ["wakeup", "cleanupSelection", "email"]),
        ("web-answers", ["wakeup", "searchLocal", "searchGemini"]),
        ("sticky-notes", ["wakeup", "notes"]),
        ("screenshot-tray", []),
        ("skills", []),
        ("staying-current", []),
    ]

    /// What one command's chord should be: row label, tapped cap, the key's name, and whether Shift is held too.
    private typealias Chord = (label: String, tap: KeyPlace, name: String, shift: Bool)

    private static let defaultChords: [String: Chord] = [
        "lock": ("Lock / latch", .space, "Space", false),
        "cancel": ("Cancel the take", .esc, "Esc", false),
        "undo": ("Undo", .z, "Z", false),
        "dictionary": ("Dictionary", .d, "D", false),
        "history": ("History", .h, "H", true),
        "recentDictations": ("Recent dictations", .h, "H", false),
        "recentClipboard": ("Recent clipboard", .c, "C", false),
        "bullseyeToggle": ("Bullseye toggle", .b, "B", false),
        "cleanupToggle": ("Cleanup toggle", .slash, "?", false),
        "levelUp": ("Level up", .equal, "=", false),
        "levelDown": ("Level down", .minus, "-", false),
        "cleanupSelection": ("Cleanup selection", .p, "P", false),
        "email": ("Email", .m, "M", false),
        "searchLocal": ("Search (local)", .l, "L", false),
        "searchGemini": ("Search (Gemini)", .g, "G", false),
        "notes": ("Sticky notes", .n, "N", false),
    ]

    /// Every command moved off its default, no two on one key (History and Recent share J as they share H).
    private static let reboundKeys: [(HotkeyCommand, Int64, String, KeyPlace, Bool)] = [
        (.lock, 40, "K", .k, false), (.undo, 7, "X", .x, false), (.dictionary, 3, "F", .f, false),
        (.history, 38, "J", .j, true), (.recentDictations, 38, "J", .j, false), (.bullseyeToggle, 9, "V", .v, false),
        (.recentClipboard, 11, "B", .b, false),
        (.cleanupToggle, 47, ".", .period, false), (.levelUp, 30, "]", .rightBracket, false),
        (.levelDown, 33, "[", .leftBracket, false), (.cleanupSelection, 31, "O", .o, false),
        (.email, 14, "E", .e, false), (.searchLocal, 41, ";", .semicolon, false),
        (.searchGemini, 17, "T", .t, false), (.notes, 32, "U", .u, false),
    ]

    private static let leftCommand = KeySpec.modifier(mask: 0x08, label: "left \u{2318}")
    private static let shiftK = KeySpec.regular(keyCode: 40, label: "\u{21E7}K", shift: true)

    private static func expected(page: String, ids: [String], wakeup: KeyPlace, name: String,
                                 chords: [String: Chord]) -> [ChordItem] {
        ids.map { id in
            if id == "wakeup" {
                let asks = page == "ask-back"
                return ChordItem(id: id, label: "Dictation wakeup \u{2014} hold to dictate",
                                 holds: asks ? [] : [wakeup], tap: asks ? wakeup : nil, talk: !asks,
                                 caption: asks ? "Tap \(name) once for the first answer, twice for the second; "
                                     + "hold it to say your own" : "Hold \(name), talk, let go",
                                 drawable: true)
            }
            let chord = chords[id] ?? ("no expectation", .fn, "-", false)
            return ChordItem(id: id, label: chord.label, holds: chord.shift ? [wakeup, .leftShift] : [wakeup],
                             tap: chord.tap, talk: false,
                             caption: "Hold \(name)\(chord.shift ? " and Shift" : ""), tap \(chord.name), let go",
                             drawable: true)
        }
    }

    /// The pages' items on `bound` that differ from the expectation, whole item against whole item.
    private static func mismatches(_ bound: HotkeyMap, wakeup: KeyPlace, name: String,
                                   chords: [String: Chord]) -> [String] {
        var wrong: [String] = []
        for (page, ids) in pageIDs {
            let want = expected(page: page, ids: ids, wakeup: wakeup, name: name, chords: chords)
            let got = items(page, bound)
            if got.count != want.count { wrong.append("\(page): \(got.count) items") }
            for (actual, wanted) in zip(got, want) where actual != wanted {
                wrong.append("\(page)/\(actual.id) \(describe(actual)) \(actual.caption)")
            }
        }
        return wrong
    }

    private static func checkPages(_ r: SelfTestReporter) {
        let actualIDs = FeatureTour.pages.map { "\($0.id): " + items($0.id).map(\.id).joined(separator: " ") }
        r.record("every page has exactly its chord items, with one Cancel after Lock on Dictation",
                 actualIDs == pageIDs.map { "\($0.0): " + $0.1.joined(separator: " ") },
                 actualIDs.joined(separator: " | "))

        var rebound = map(wakeup: leftCommand)
        var reboundChords = ["cancel": defaultChords["cancel"]!]
        for (command, code, name, place, shift) in reboundKeys {
            rebound.assign(.regular(keyCode: code, label: shift ? "\u{21E7}" + name : name, shift: shift),
                           to: .command(command))
            reboundChords[command.rawValue] = (command.label, place, name, shift)
        }
        let maps: [(String, HotkeyMap, KeyPlace, String, [String: Chord])] = [
            ("the default map", .defaults(), .rightOption, "right \u{2325}", defaultChords),
            ("a rebound map", rebound, .leftCommand, "left \u{2318}", reboundChords),
        ]
        for (title, bound, wakeup, name, chords) in maps {
            let wrong = mismatches(bound, wakeup: wakeup, name: name, chords: chords)
            r.record("every page's items have the expected caps, labels and captions on \(title)", wrong.isEmpty,
                     wrong.joined(separator: " | "))
        }
    }

    // MARK: - A placed, rebound modifier wakeup

    private static func checkPlacedWakeup(_ r: SelfTestReporter) {
        let bound = map(wakeup: leftCommand)
        let talk = item("wakeup", on: "welcome", bound)
        r.record("a rebound modifier wakeup talks on its own cap, named live",
                 talk?.caption == "Hold left \u{2318}, talk, let go"
                    && talk.map { K.paint(item: $0, phase: .tap) } == KeyboardPaint(
                        holdLit: [.leftCommand], arrows: [Arrow(word: .hold, place: .leftCommand)], talk: true),
                 describe(talk))
        let ask = item("wakeup", on: "ask-back", bound)
        r.record("a rebound modifier wakeup is tapped on its own cap on Ask-back, named live",
                 ask?.caption == "Tap left \u{2318} once for the first answer, twice for the second; "
                        + "hold it to say your own"
                    && ask.map { K.paint(item: $0, phase: .tap) } == KeyboardPaint(
                        tapLit: [.leftCommand], arrows: [Arrow(word: .tap, place: .leftCommand)]),
                 describe(ask))
    }

    // MARK: - A Shift-qualified wakeup

    private static func checkShiftWakeups(_ r: SelfTestReporter) {
        // The live handler checks the wakeup's key alone, so Shift+K is held and named as K.
        let bound = map(wakeup: shiftK)
        let talk = item("wakeup", on: "welcome", bound)
        r.record("a Shift+K wakeup talks holding K alone",
                 talk?.caption == "Hold K, talk, let go" && keys(talk, hold: [.k], tap: nil), talk?.caption ?? "-")
        let ask = item("wakeup", on: "ask-back", bound)
        r.record("a Shift+K wakeup is tapped as K on Ask-back",
                 ask?.caption == "Tap K once for the first answer, twice for the second; hold it to say your own"
                    && keys(ask, hold: [], tap: .k), ask?.caption ?? "-")
        let cancel = item("cancel", on: "dictation", bound)
        r.record("a Shift+K wakeup cancels with K and Esc",
                 cancel?.caption == "Hold K, tap Esc, let go" && keys(cancel, hold: [.k], tap: .esc),
                 cancel?.caption ?? "-")
        let wrong = mismatches(bound, wakeup: .k, name: "K", chords: defaultChords)
        r.record("every chord's hold names and draws a Shift+K wakeup as K", wrong.isEmpty,
                 wrong.joined(separator: " | "))
    }

    // MARK: - A tap on a held cap

    private static func checkDoubledCap(_ r: SelfTestReporter) {
        let blank = KeyboardPaint()
        func unplayed(_ item: ChordItem?) -> Bool {
            guard let item else { return false }
            return !item.drawable && K.Phase.allCases.allSatisfy { K.paint(item: item, phase: $0) == blank }
                && K.stillPaint(item: item) == blank
        }
        let bound = map(wakeup: keyK, [(.lock, shiftK)])
        let lock = item("lock", on: "dictation", bound)
        r.record("wakeup K with Lock on Shift+K lights nothing and keeps its row and caption",
                 unplayed(lock) && lock?.label == "Lock / latch" && lock?.caption == "Hold K and Shift, tap K, let go"
                    && items("dictation", bound).map(\.id) == items("dictation").map(\.id), describe(lock))
        r.record("and the page's other chords still draw",
                 items("dictation", bound).filter { !$0.drawable }.map(\.id) == ["lock"])
        let esc = map(wakeup: .regular(keyCode: 53, label: "Esc"))
        let cancel = item("cancel", on: "dictation", esc)
        r.record("an Esc wakeup can't act out Cancel, which also taps Esc",
                 unplayed(cancel) && cancel?.caption == "Hold Esc, tap Esc, let go", describe(cancel))
    }

    // MARK: - A regular wakeup is named by its cap

    private static func checkCapNamedWakeups(_ r: SelfTestReporter) {
        // US ANSI Shift+1 is stored as the shifted character, but the key held is 1.
        let bang = KeySpec.regular(keyCode: 18, label: KeyNaming.regularLabel(keyCode: 18, char: "!", shift: true),
                                   shift: true)
        let bound = map(wakeup: bang)
        let talk = item("wakeup", on: "welcome", bound)
        r.record("a Shift+1 wakeup stored as ! talks holding 1, the cap it lights",
                 talk?.caption == "Hold 1, talk, let go" && keys(talk, hold: [.one], tap: nil)
                    && talk.map { K.paint(item: $0, phase: .tap).holdLit } == [.one], talk?.caption ?? "-")
        let ask = item("wakeup", on: "ask-back", bound)
        r.record("a Shift+1 wakeup is tapped as 1 on Ask-back",
                 ask?.caption == "Tap 1 once for the first answer, twice for the second; hold it to say your own"
                    && keys(ask, hold: [], tap: .one), ask?.caption ?? "-")
        let cancel = item("cancel", on: "dictation", bound)
        r.record("a Shift+1 wakeup cancels with 1 and Esc",
                 cancel?.caption == "Hold 1, tap Esc, let go" && keys(cancel, hold: [.one], tap: .esc),
                 cancel?.caption ?? "-")
        let wrong = mismatches(bound, wakeup: .one, name: "1", chords: defaultChords)
        r.record("every chord's hold names and draws a Shift+1 wakeup as 1", wrong.isEmpty,
                 wrong.joined(separator: " | "))
        let other = item("wakeup", on: "welcome", map(wakeup: .regular(keyCode: 12, label: "A")))
        r.record("an unshifted wakeup is named by its cap too, not its stored character",
                 other?.caption == "Hold Q, talk, let go" && keys(other, hold: [.q], tap: nil), other?.caption ?? "-")
        let space = item("wakeup", on: "welcome",
                         map(wakeup: .regular(keyCode: 49, label: "\u{21E7}Space", shift: true)))
        r.record("a Shift+Space wakeup is named Space, though its cap is blank",
                 space?.caption == "Hold Space, talk, let go" && keys(space, hold: [.space], tap: nil),
                 space?.caption ?? "-")
    }

    // MARK: - A modifier mask and a key code with the same number

    private static func checkMaskCodeTwins(_ r: SelfTestReporter) {
        // Left Option's mask and U's key code are both 0x20, on two different caps.
        let bound = map(wakeup: .modifier(mask: 0x20, label: "left \u{2325}"),
                        [(.undo, .regular(keyCode: 0x20, label: "U"))])
        let undo = pageIDs.lazy.compactMap { item("undo", on: $0.0, bound) }.first
        let frame = undo.map { K.paint(item: $0, phase: .tap) }
        r.record("a Left Option wakeup with Undo on U holds Left Option and taps U",
                 keys(undo, hold: [.leftOption], tap: .u) && frame?.holdLit == [.leftOption] && frame?.tapLit == [.u],
                 describe(undo))
    }

    // MARK: - Where "talk…" is written

    private static func checkTalkCaption(_ r: SelfTestReporter) {
        let words = "HOLD \u{00B7} talk\u{2026}"
        let bottomRow: [(String, HotkeyMap, KeyPlace)] = [
            ("right Option", .defaults(), .rightOption), ("left Command", map(wakeup: leftCommand), .leftCommand),
            ("fn", map(wakeup: .modifier(mask: 0x800000, label: "fn")), .fn),
        ]
        for unit in [K.unit, K.smallUnit] {
            let rects = K.keyRects(unit: unit)
            let bounds = CGRect(origin: .zero, size: K.size(unit: unit))
            for (name, bound, place) in bottomRow {
                guard let talk = item("wakeup", on: "welcome", bound), let held = rects[place] else {
                    r.record("the talk caption rows have their item, \(name)", false)
                    continue
                }
                let paint = K.paint(item: talk, phase: .tap)
                let captions = K.captions(paint, unit: unit)
                let caption = captions.first
                let half = caption.map { K.textWidth($0.text, size: $0.size) / 2 } ?? 0
                // Half the lettering's size stands for half its height.
                let box = caption.map {
                    CGRect(x: $0.centre.x - half, y: $0.centre.y - $0.size / 2, width: half * 2, height: $0.size)
                } ?? .null
                r.record("talking, the space bar is not lit, \(name) at \(Int(unit)) pt",
                         !paint.holdLit.contains(.space) && !paint.tapLit.contains(.space)
                            && K.legend(.space).isEmpty)
                r.record("talk\u{2026} is written with the held key's HOLD and over no cap, "
                            + "\(name) at \(Int(unit)) pt",
                         captions.count == 1 && caption?.word == .hold && caption?.text == words
                            && abs(box.midX - min(max(held.midX, half), bounds.width - half)) < 0.001
                            && box.minY >= held.maxY && bounds.contains(box)
                            && rects.values.allSatisfy { !$0.intersects(box) },
                         captions.map { "\($0.text) at \($0.centre)" }.joined(separator: " | "))
            }
            // A held cap at either edge still shows the whole caption.
            let outside = [KeyPlace.grave, .esc, .delete, .rightArrow].filter { place in
                let paint = KeyboardPaint(arrows: [Arrow(word: .hold, place: place)], talk: true)
                let captions = K.captions(paint, unit: unit)
                return captions.filter { $0.text.contains("talk\u{2026}") }.count != 1 || !captions.allSatisfy {
                    let half = K.textWidth($0.text, size: $0.size) / 2
                    return $0.centre.x - half >= -0.001 && $0.centre.x + half <= bounds.width + 0.001
                }
            }
            r.record("the talk caption stays inside the drawing under an edge cap at \(Int(unit)) pt",
                     outside.isEmpty, outside.map(\.rawValue).joined(separator: ","))
        }
        guard let history = item("history", on: "dictation"), let talk = item("wakeup", on: "welcome") else {
            r.record("the caption word rows have their items", false)
            return
        }
        let said = [K.Phase.hold, .tap, .letGo].map { phase in
            K.captions(K.paint(item: history, phase: phase), unit: K.unit).map(\.text)
        } + [K.Phase.idle, .hold, .letGo].map { phase in
            K.captions(K.paint(item: talk, phase: phase), unit: K.unit).map(\.text)
        }
        r.record("every other frame writes its bare words",
                 said == [["HOLD", "HOLD"], ["HOLD", "HOLD", "TAP"], ["UP", "UP"], [], ["HOLD"], ["UP"]], "\(said)")
    }

    private static func checkTalkUnderEveryWakeup(_ r: SelfTestReporter) {
        let wakeups = virtualCodes.map { KeySpec.regular(keyCode: $0.1, label: "") }
            + KeyNaming.modifiers.map { KeySpec.modifier(mask: $0.mask, label: $0.label) }
        for unit in [K.unit, K.smallUnit] {
            let rects = K.keyRects(unit: unit)
            let bounds = CGRect(origin: .zero, size: K.size(unit: unit))
            let boardBottom = rects.values.map(\.maxY).max() ?? 0
            var seen: Set<KeyPlace> = []
            var onACap: [String] = []
            var moved: [String] = []
            for key in wakeups {
                guard let place = K.place(for: key), let held = rects[place],
                      let talk = item("wakeup", on: "welcome", map(wakeup: key)), talk.holds == [place] else { continue }
                seen.insert(place)
                let captions = K.captions(K.paint(item: talk, phase: .tap), unit: unit)
                let talking = captions.filter { $0.text.contains("talk\u{2026}") }
                let boxes = talking.map { caption -> CGRect in
                    let size = K.textSize(caption.text, size: caption.size)
                    return CGRect(x: caption.centre.x - size.width / 2, y: caption.centre.y - size.height / 2,
                                  width: size.width, height: size.height)
                }
                if boxes.count != 1 || !boxes.allSatisfy({ box in
                    bounds.contains(box) && !rects.values.contains { $0.intersects(box) }
                }) {
                    onACap.append(place.rawValue)
                }
                let low = held.maxY > boardBottom - 0.001
                let half = talking.first.map { K.textWidth($0.text, size: $0.size) / 2 } ?? 0
                let underCap = CGPoint(x: held.midX, y: held.maxY + unit * 0.25)
                if captions.map(\.text) != (low ? ["HOLD \u{00B7} talk\u{2026}"] : ["HOLD", "talk\u{2026}"])
                    || (!low && captions.first?.centre != underCap)
                    || talking.first?.centre.x != min(max(held.midX, half), bounds.width - half)
                    || talking.first?.centre.y != boardBottom + unit * 0.25 {
                    moved.append(place.rawValue)
                }
            }
            r.record("whichever key is the wakeup, talk\u{2026} is in the view and on no cap at \(Int(unit)) pt",
                     seen.count == KeyPlace.allCases.count && onACap.isEmpty,
                     "\(seen.count) caps; wrong: " + onACap.joined(separator: ","))
            r.record("HOLD stays under its cap and talk\u{2026} sits below the board at that cap, at \(Int(unit)) pt",
                     seen.count == KeyPlace.allCases.count && moved.isEmpty, moved.joined(separator: ","))
        }
    }

    // MARK: - Legends fit their caps

    private static func checkLegendFit(_ r: SelfTestReporter) {
        for unit in [K.unit, K.smallUnit] {
            let rects = K.keyRects(unit: unit)
            let wide = KeyPlace.allCases.compactMap { place -> String? in
                let legend = K.legend(place)
                guard !legend.isEmpty, let cap = rects[place] else { return nil }
                let width = K.textWidth(legend, size: K.legendSize(place, unit: unit, capHeight: cap.height))
                let room = cap.width - 2 * K.legendPadding
                return width <= room ? nil : String(format: "%@ %.1f in %.1f", place.rawValue, Double(width), Double(room))
            }
            r.record("every cap legend fits inside its cap with padding at \(Int(unit)) pt", wide.isEmpty,
                     wide.joined(separator: ", "))
        }
    }
}
