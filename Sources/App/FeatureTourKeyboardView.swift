import Cocoa

/// The Feature Tour's small Mac keyboard (US ANSI), which acts out one `ChordItem` at a time. Everything above
/// "The view" is pure (key places, paint, geometry) and `--feature-tour-selftest` holds it; the view only draws
/// what the paint says. A tour page's KEYS card hosts it; the timer is `FeatureTourPlayer`'s.

/// One keycap on the drawing.
enum KeyPlace: String, CaseIterable {
    case esc, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case grave, one, two, three, four, five, six, seven, eight, nine, zero, minus, equal, delete
    case tab, q, w, e, r, t, y, u, i, o, p, leftBracket, rightBracket, backslash
    case capsLock, a, s, d, f, g, h, j, k, l, semicolon, quote, returnKey
    case leftShift, z, x, c, v, b, n, m, comma, period, slash, rightShift
    case fn, leftControl, leftOption, leftCommand, space, rightCommand, rightOption, rightControl
    case leftArrow, upArrow, downArrow, rightArrow
}

/// What one frame of the keyboard shows.
struct KeyboardPaint: Equatable {
    struct Arrow: Equatable {
        enum Word: String {
            case hold = "HOLD"
            case tap = "TAP"
            case up = "UP"
        }
        let word: Word
        let place: KeyPlace
    }

    var holdLit: [KeyPlace] = []
    var tapLit: [KeyPlace] = []
    var arrows: [Arrow] = []
    /// "talk…" under the keyboard, at the held key.
    var talk = false
}

enum FeatureTourKeyboard {
    enum Phase: CaseIterable {
        case idle, hold, tap, letGo
    }

    // MARK: - Placing a key

    /// Virtual key code to cap, for regular keys only.
    private static let keyCodes: [Int64: KeyPlace] = [
        53: .esc, 122: .f1, 120: .f2, 99: .f3, 118: .f4, 96: .f5, 97: .f6, 98: .f7, 100: .f8, 101: .f9,
        109: .f10, 103: .f11, 111: .f12,
        50: .grave, 18: .one, 19: .two, 20: .three, 21: .four, 23: .five, 22: .six, 26: .seven, 28: .eight,
        25: .nine, 29: .zero, 27: .minus, 24: .equal, 51: .delete,
        48: .tab, 12: .q, 13: .w, 14: .e, 15: .r, 17: .t, 16: .y, 32: .u, 34: .i, 31: .o, 35: .p,
        33: .leftBracket, 30: .rightBracket, 42: .backslash,
        57: .capsLock, 0: .a, 1: .s, 2: .d, 3: .f, 5: .g, 4: .h, 38: .j, 40: .k, 37: .l, 41: .semicolon,
        39: .quote, 36: .returnKey,
        6: .z, 7: .x, 8: .c, 9: .v, 11: .b, 45: .n, 46: .m, 43: .comma, 47: .period, 44: .slash,
        49: .space, 123: .leftArrow, 126: .upArrow, 125: .downArrow, 124: .rightArrow,
    ]

    /// Device modifier mask to sided cap, for modifier keys only (`KeyNaming.modifiers`' masks).
    private static let modifierMasks: [Int64: KeyPlace] = [
        0x40: .rightOption, 0x20: .leftOption, 0x10: .rightCommand, 0x08: .leftCommand,
        0x2000: .rightControl, 0x01: .leftControl, 0x04: .rightShift, 0x02: .leftShift,
        0x800000: .fn,
    ]

    /// Where `key` sits on the drawing, or nil. A mask and a key code can be the same number (0x04 is right Shift
    /// as a mask and H as a key code), so the key's kind picks the table.
    static func place(for key: KeySpec) -> KeyPlace? {
        key.isModifier ? modifierMasks[key.code] : keyCodes[key.code]
    }

    /// US ANSI legends.
    static func legend(_ place: KeyPlace) -> String {
        switch place {
        case .grave: return "`"
        case .one: return "1"
        case .two: return "2"
        case .three: return "3"
        case .four: return "4"
        case .five: return "5"
        case .six: return "6"
        case .seven: return "7"
        case .eight: return "8"
        case .nine: return "9"
        case .zero: return "0"
        case .minus: return "-"
        case .equal: return "="
        case .leftBracket: return "["
        case .rightBracket: return "]"
        case .backslash: return "\\"
        case .capsLock: return "caps"
        case .semicolon: return ";"
        case .quote: return "'"
        case .returnKey: return "return"
        case .leftShift, .rightShift: return "shift"
        case .comma: return ","
        case .period: return "."
        case .slash: return "/"
        case .leftControl, .rightControl: return "ctrl"
        // The word is wider than its one-unit cap.
        case .leftOption, .rightOption: return "\u{2325}"
        case .leftCommand, .rightCommand: return "cmd"
        case .space: return ""
        case .leftArrow: return "\u{2190}"
        case .upArrow: return "\u{2191}"
        case .downArrow: return "\u{2193}"
        case .rightArrow: return "\u{2192}"
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12: return place.rawValue.uppercased()
        case .esc, .delete, .tab, .fn: return place.rawValue
        case .q, .w, .e, .r, .t, .y, .u, .i, .o, .p, .a, .s, .d, .f, .g, .h, .j, .k, .l, .z, .x, .c, .v, .b, .n, .m:
            return place.rawValue.uppercased()
        }
    }

    // MARK: - Paint

    static func paint(item: ChordItem, phase: Phase) -> KeyboardPaint {
        var paint = KeyboardPaint()
        // One unplaced or doubled-up key blanks the whole chord: half a chord would teach the wrong one.
        guard item.drawable else { return paint }
        switch phase {
        case .idle:
            break
        case .hold, .tap:
            paint.holdLit = item.holds
            paint.arrows = item.holds.map { KeyboardPaint.Arrow(word: .hold, place: $0) }
            if phase == .tap {
                if let tap = item.tap {
                    paint.tapLit = [tap]
                    paint.arrows.append(KeyboardPaint.Arrow(word: .tap, place: tap))
                }
                paint.talk = item.talk
            }
        case .letGo:
            paint.arrows = item.holds.map { KeyboardPaint.Arrow(word: .up, place: $0) }
        }
        return paint
    }

    /// The one frame shown with Reduce Motion on.
    static let stillPhase = Phase.tap

    static func stillPaint(item: ChordItem) -> KeyboardPaint { paint(item: item, phase: stillPhase) }

    // MARK: - Geometry

    /// Key unit in points: the usual one, and the small one for a page that would otherwise be too tall.
    static let unit: CGFloat = 23
    static let smallUnit: CGFloat = 19

    private static let widthUnits: CGFloat = 14.5
    private static let functionRowUnits: CGFloat = 0.55
    /// Room above the keys for an arrow over the function row, and below them for a word under the bottom row.
    private static let topMarginUnits: CGFloat = 0.45
    private static let bottomMarginUnits: CGFloat = 0.55
    /// The space between neighbouring caps, in units.
    private static let gapUnits: CGFloat = 3.0 / 34.0

    private static let functionRow: [KeyPlace] = [.esc, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]

    /// The five main rows, each cap with its width in units. The up and down arrows share one column.
    private static let mainRows: [[(place: KeyPlace, width: CGFloat)]] = [
        [(.grave, 1), (.one, 1), (.two, 1), (.three, 1), (.four, 1), (.five, 1), (.six, 1), (.seven, 1), (.eight, 1),
         (.nine, 1), (.zero, 1), (.minus, 1), (.equal, 1), (.delete, 1.5)],
        [(.tab, 1.5), (.q, 1), (.w, 1), (.e, 1), (.r, 1), (.t, 1), (.y, 1), (.u, 1), (.i, 1), (.o, 1), (.p, 1),
         (.leftBracket, 1), (.rightBracket, 1), (.backslash, 1)],
        [(.capsLock, 1.75), (.a, 1), (.s, 1), (.d, 1), (.f, 1), (.g, 1), (.h, 1), (.j, 1), (.k, 1), (.l, 1),
         (.semicolon, 1), (.quote, 1), (.returnKey, 1.75)],
        [(.leftShift, 2.25), (.z, 1), (.x, 1), (.c, 1), (.v, 1), (.b, 1), (.n, 1), (.m, 1), (.comma, 1),
         (.period, 1), (.slash, 1), (.rightShift, 2.25)],
        [(.fn, 1), (.leftControl, 1), (.leftOption, 1), (.leftCommand, 1.25), (.space, 4), (.rightCommand, 1.25),
         (.rightOption, 1), (.rightControl, 1), (.leftArrow, 1), (.upArrow, 1), (.rightArrow, 1)],
    ]

    /// The whole drawing, margins included.
    static func size(unit: CGFloat) -> CGSize {
        let rows = functionRowUnits + CGFloat(mainRows.count)
        return CGSize(width: widthUnits * unit, height: (topMarginUnits + rows + bottomMarginUnits) * unit)
    }

    /// Each cap's rect, origin at the top left (the view is flipped).
    static func keyRects(unit: CGFloat) -> [KeyPlace: CGRect] {
        #if SELFTEST
        layouts += 1
        #endif
        let gap = gapUnits * unit
        var rects: [KeyPlace: CGRect] = [:]
        var y = topMarginUnits * unit
        let functionWidth = widthUnits * unit / CGFloat(functionRow.count)
        for (column, place) in functionRow.enumerated() {
            rects[place] = CGRect(x: CGFloat(column) * functionWidth, y: y, width: functionWidth - gap,
                                  height: functionRowUnits * unit - gap)
        }
        y += functionRowUnits * unit
        for row in mainRows {
            var x: CGFloat = 0
            for key in row {
                let width = key.width * unit - gap
                if key.place == .upArrow {
                    let half = (unit - gap - 1) / 2
                    rects[.upArrow] = CGRect(x: x, y: y, width: width, height: half)
                    rects[.downArrow] = CGRect(x: x, y: y + half + 1, width: width, height: half)
                } else {
                    rects[key.place] = CGRect(x: x, y: y, width: width, height: unit - gap)
                }
                x += key.width * unit
            }
            y += unit
        }
        return rects
    }

    #if SELFTEST
    /// How often the caps have been laid out, for the render gate.
    static var layouts = 0
    #endif

    // MARK: - Text

    /// Clear space a legend keeps from each side of its cap.
    static let legendPadding: CGFloat = 1.5

    static func legendSize(_ place: KeyPlace, unit: CGFloat, capHeight: CGFloat) -> CGFloat {
        min(unit * (legend(place).count > 2 ? 8.5 : 10.5) / 34 * 1.15, capHeight * 0.8)
    }

    /// One word as it is written on the drawing.
    struct Caption: Equatable {
        let word: KeyboardPaint.Arrow.Word
        let text: String
        let centre: CGPoint
        let size: CGFloat
    }

    /// Each arrow's word goes under its cap. "talk…" is never written on a key: it goes under the bottom row, at the
    /// held cap, sharing HOLD's line when that cap is on the bottom row. Only text saying "talk…" is moved in from an
    /// edge, far enough to show whole.
    static func captions(_ paint: KeyboardPaint, unit: CGFloat) -> [Caption] {
        let rects = keyRects(unit: unit)
        let width = size(unit: unit).width
        let boardBottom = rects.values.map(\.maxY).max() ?? 0
        let size = unit * 0.35
        func written(_ word: KeyboardPaint.Arrow.Word, _ text: String, x: CGFloat, under y: CGFloat) -> Caption {
            Caption(word: word, text: text, centre: CGPoint(x: x, y: y + unit * 0.25), size: size)
        }
        func inside(_ x: CGFloat, _ text: String) -> CGFloat {
            let half = textWidth(text, size: size) / 2
            return min(max(x, half), width - half)
        }
        return paint.arrows.flatMap { arrow -> [Caption] in
            guard let rect = rects[arrow.place] else { return [] }
            let word = arrow.word.rawValue
            let bare = written(arrow.word, word, x: rect.midX, under: rect.maxY)
            guard paint.talk, arrow.word == .hold else { return [bare] }
            let talk = "talk\u{2026}"
            if rect.maxY > boardBottom - 0.001 {
                let both = "\(word) \u{00B7} \(talk)"
                return [written(arrow.word, both, x: inside(rect.midX, both), under: boardBottom)]
            }
            return [bare, written(arrow.word, talk, x: inside(rect.midX, talk), under: boardBottom)]
        }
    }
}

// MARK: - The view

/// Draws one item at one phase. The colours are the approved mock-up's.
final class FeatureTourKeyboardView: NSView {
    var item: ChordItem? { didSet { needsDisplay = true } }
    var phase: FeatureTourKeyboard.Phase { didSet { needsDisplay = true } }
    let unit: CGFloat
    #if SELFTEST
    /// Told each string the view writes and the box it takes, for the render gate.
    var onWrite: ((String, NSRect) -> Void)?
    #endif

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { FeatureTourKeyboard.size(unit: unit) }

    init(item: ChordItem?, phase: FeatureTourKeyboard.Phase, unit: CGFloat = FeatureTourKeyboard.unit,
         origin: NSPoint = .zero) {
        self.item = item
        self.phase = phase
        self.unit = unit
        super.init(frame: NSRect(origin: origin, size: FeatureTourKeyboard.size(unit: unit)))
    }

    required init?(coder: NSCoder) { fatalError("no coder") }

    private enum Colour {
        static let cap = rgb(0x13201a)
        static let capEdge = rgb(0x244232)
        static let legend = rgb(0x6f9a7c)
        static let hold = rgb(0x3fd46a)
        static let tap = rgb(0xffb547)
        static let litEdge = rgb(0x7dff9b)
        static let litLegend = rgb(0x04130a)
        static let up = rgb(0x5f8a6b)

        static func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                    blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let paint = item.map { FeatureTourKeyboard.paint(item: $0, phase: phase) } ?? KeyboardPaint()
        let rects = FeatureTourKeyboard.keyRects(unit: unit)
        // Every cap first, then arrows and words, which can lie over the neighbouring rows.
        for place in KeyPlace.allCases {
            guard let rect = rects[place] else { continue }
            drawCap(place, in: rect, paint: paint)
        }
        for arrow in paint.arrows {
            guard let rect = rects[arrow.place] else { continue }
            drawArrow(arrow.word, at: rect)
        }
        for caption in FeatureTourKeyboard.captions(paint, unit: unit) {
            draw(caption.text, centredAt: caption.centre, size: caption.size, color: colour(caption.word))
        }
    }

    private func drawCap(_ place: KeyPlace, in rect: NSRect, paint: KeyboardPaint) {
        let tapped = paint.tapLit.contains(place)
        let held = paint.holdLit.contains(place)
        let radius = min(unit * 4 / 34, rect.height / 2)
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)

        NSGraphicsContext.saveGraphicsState()
        if tapped {
            let glow = NSShadow()
            glow.shadowColor = Colour.litEdge
            glow.shadowBlurRadius = 4
            glow.shadowOffset = .zero
            glow.set()
        }
        (tapped ? Colour.tap : held ? Colour.hold : Colour.cap).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        (tapped || held ? Colour.litEdge : Colour.capEdge).setStroke()
        path.lineWidth = 1
        path.stroke()

        let legend = FeatureTourKeyboard.legend(place)
        guard !legend.isEmpty else { return }
        draw(legend, centredAt: NSPoint(x: rect.midX, y: rect.midY),
             size: FeatureTourKeyboard.legendSize(place, unit: unit, capHeight: rect.height),
             color: tapped || held ? Colour.litLegend : Colour.legend)
    }

    private func colour(_ word: KeyboardPaint.Arrow.Word) -> NSColor {
        switch word {
        case .hold: return Colour.litEdge
        case .tap: return Colour.tap
        case .up: return Colour.up
        }
    }

    /// An arrow above the cap, down for HOLD and TAP, up for UP.
    private func drawArrow(_ word: KeyboardPaint.Arrow.Word, at rect: NSRect) {
        let x = rect.midX
        let top = rect.minY - unit * 0.42
        let bottom = rect.minY - 1
        let head = unit * 0.14
        let tip = word == .up ? top : bottom
        let barb = word == .up ? tip + head : tip - head
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: top))
        path.line(to: NSPoint(x: x, y: bottom))
        path.move(to: NSPoint(x: x - head, y: barb))
        path.line(to: NSPoint(x: x, y: tip))
        path.line(to: NSPoint(x: x + head, y: barb))
        path.lineWidth = 2
        colour(word).setStroke()
        path.stroke()
    }

    fileprivate static func lettering(_ text: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .semibold), .foregroundColor: color,
        ])
    }

    private func draw(_ text: String, centredAt point: NSPoint, size: CGFloat, color: NSColor) {
        let string = Self.lettering(text, size: size, color: color)
        let fitted = string.size()
        let origin = NSPoint(x: point.x - fitted.width / 2, y: point.y - fitted.height / 2)
        string.draw(at: origin)
        #if SELFTEST
        onWrite?(text, NSRect(origin: origin, size: fitted))
        #endif
    }
}

extension FeatureTourKeyboard {
    /// The box `text` takes in the keyboard's lettering.
    static func textSize(_ text: String, size: CGFloat) -> CGSize {
        FeatureTourKeyboardView.lettering(text, size: size, color: .black).size()
    }

    static func textWidth(_ text: String, size: CGFloat) -> CGFloat { textSize(text, size: size).width }
}
