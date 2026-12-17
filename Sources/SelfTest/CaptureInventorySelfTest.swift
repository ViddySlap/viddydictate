import Foundation

/// VDHIDE slice 2: the window inventory gate, part of the settings-defaults selftest. Every place
/// `Sources/App` makes a window must be one row of the table below, and every HUD row must register the
/// window it made with `CaptureExclusion`. Source shape only: Foundation, no AppKit, no window.
///
/// A construction is an `NSPanel(`/`NSWindow(` expression; the `super.init` in the initializer of a
/// window subclass; or a constructor call of a window subclass that has no such initializer. A new window
/// therefore turns this red until someone decides whether it is HUD-type.
///
/// A registration counts only in the same brace block as its construction, with no way out of the block and
/// no new meaning for the name in between, so it runs whenever the construction does.
///
/// Limit: the rules read type names, so an implicit `.init(...)` or a typealias would not be seen.
enum CaptureInventorySelfTest {
    private enum Coverage {
        /// Passes its variable to `Phosphor.configureFloatingPanel`, which registers it.
        case floating
        /// Registers its own variable (`self` for a subclass initializer).
        case own
        case notHUD
    }

    private struct Row {
        let number: Int
        let file: String
        let scope: String
        let coverage: Coverage
    }

    private static let table: [Row] = [
        Row(number: 1, file: "HUDPanel.swift", scope: "HUDPanel.init", coverage: .own),
        Row(number: 2, file: "InfoPill.swift", scope: "InfoPillPanel.init", coverage: .own),
        Row(number: 3, file: "ModeBadge.swift", scope: "ModeBadgePanel.init", coverage: .own),
        Row(number: 4, file: "PasteTargetMarker.swift", scope: "PasteTargetMarker.start", coverage: .own),
        Row(number: 5, file: "AskCardPanel.swift", scope: "AskCardPanel.init", coverage: .floating),
        Row(number: 6, file: "AskBackToggleChip.swift", scope: "AskBackToggleChip.init", coverage: .floating),
        Row(number: 7, file: "ABPickerPanel.swift", scope: "ABPickerPanel.init", coverage: .floating),
        Row(number: 8, file: "LevelPickerPanel.swift", scope: "LevelPickerPanel.init", coverage: .floating),
        Row(number: 9, file: "InstallOfferPanel.swift", scope: "InstallOfferPanel.init", coverage: .floating),
        Row(number: 10, file: "DictionaryAddPanel.swift", scope: "DictionaryAddPanel.init", coverage: .own),
        Row(number: 11, file: "RecentDictationsPanel.swift", scope: "RecentDictationsPanel.init", coverage: .own),
        Row(number: 12, file: "NotesTabDrag.swift", scope: "NotesDragGhostPanel.init", coverage: .notHUD),
        Row(number: 13, file: "SettingsWindow.swift", scope: "SettingsWindowController.build", coverage: .notHUD),
        Row(number: 14, file: "NotesWindowController.swift", scope: "NotesWindowController.build",
            coverage: .notHUD),
        Row(number: 15, file: "FeatureTourWindowController.swift", scope: "FeatureTourWindowController.build",
            coverage: .notHUD),
        Row(number: 16, file: "ProviderOnboardingWindow.swift",
            scope: "ProviderOnboardingWindowController.build", coverage: .notHUD),
        Row(number: 17, file: "ComponentPickerView.swift", scope: "FirstRunSetupWindowController.build",
            coverage: .notHUD),
        Row(number: 18, file: "PromptEditorSheet.swift", scope: "PromptEditorSheet.build", coverage: .notHUD),
        Row(number: 19, file: "RecentClipboardPanel.swift", scope: "RecentClipboardPanel.init", coverage: .own),
        Row(number: 20, file: "ScreenshotTrayPanel.swift", scope: "ScreenshotTrayPanel.init", coverage: .own),
        Row(number: 21, file: "ScreenshotTrayPanel.swift", scope: "ScreenshotTrayPanel.setMoving", coverage: .own),
    ]

    private static let floatingHelper = (file: "Phosphor.swift", scope: "Phosphor.configureFloatingPanel")

    struct Token {
        let text: String
        let line: Int
    }

    /// Where a token sits: the named types around it, and the nearest function inside them.
    private struct Place {
        let type: String
        let function: String
        /// Distinguishes two functions of one name, such as overloads.
        let functionID: Int
        /// The innermost brace block.
        let block: Int
        var scope: String { function.isEmpty ? type : "\(type).\(function)" }
    }

    private struct Source {
        let file: String
        let tokens: [Token]
        let places: [Place]
    }

    /// A window subclass, identified by where it is declared and not by its last name alone.
    private struct Subclass {
        let file: String
        /// The enclosing types and the class name, dot separated.
        let path: String
    }

    /// A construction, a registration or a `configureFloatingPanel` call.
    private struct Site {
        let file: String
        let line: Int
        let index: Int
        let place: Place
        /// The variable constructed, or the argument passed.
        let name: String
        var label: String { "\(file):\(line) \(place.scope)(\(name))" }
    }

    static func run(_ reporter: SelfTestReporter,
                    root: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath,
                                    isDirectory: true)) {
        let appDir = root.appendingPathComponent("Sources/App", isDirectory: true)
        let files = (FileManager.default.enumerator(atPath: appDir.path)?.compactMap { $0 as? String } ?? [])
            .filter { $0.hasSuffix(".swift") }.sorted()
        var unread: [String] = []
        let sources: [Source] = files.compactMap { file in
            guard let text = try? String(contentsOf: appDir.appendingPathComponent(file), encoding: .utf8) else {
                unread.append(file)
                return nil
            }
            let tokens = tokenize(text)
            return Source(file: file, tokens: tokens, places: places(tokens))
        }
        reporter.record("capture inventory: every product source is read",
                        !sources.isEmpty && unread.isEmpty, "files=\(sources.count) unread=\(unread)")

        let subclasses = windowSubclasses(sources)
        var superInits: [(subclass: String, site: Site)] = []
        for source in sources {
            for i in source.tokens.indices where matches(source, i, ["super", ".", "init"]) {
                let type = source.places[i].type
                if source.places[i].function == "init"
                    && subclasses.contains(where: { $0.file == source.file && $0.path == type }) {
                    superInits.append(("\(source.file) \(type)", site(source, i, "self")))
                }
            }
        }
        let ownInit = Set(superInits.map(\.subclass))

        var constructions = superInits.map(\.site)
        var registrations: [Site] = []
        var configured: [Site] = []
        var writers: [String] = []
        for source in sources {
            let tokens = source.tokens
            for i in tokens.indices {
                if matches(source, i + 1, ["("]) || matches(source, i + 1, [".", "init"]) {
                    let named = resolve(chain(tokens, endingAt: i), at: source.places[i].type,
                                        file: source.file, in: subclasses)
                    // A call of a subclass without its own `super.init` makes the window right there.
                    let makes = named.isEmpty
                        ? tokens[i].text == "NSPanel" || tokens[i].text == "NSWindow"
                        : named.contains { !ownInit.contains("\($0.file) \($0.path)") }
                    if makes { constructions.append(site(source, i, assignee(tokens, i))) }
                }
                if matches(source, i, ["CaptureExclusion", ".", "register"]) {
                    registrations.append(site(source, i, argument(tokens, i + 3)))
                }
                // Every mention but the declaration, so a second, unqualified or unapplied use counts too.
                if tokens[i].text == "configureFloatingPanel" && !(i > 0 && tokens[i - 1].text == "func") {
                    configured.append(site(source, i, argument(tokens, i + 1)))
                }
                if source.file != "CaptureExclusion.swift" && tokens[i].text == "sharingType"
                    && (assigns(tokens, i) || inKeyPath(tokens, i)) {
                    writers.append("\(source.file):\(tokens[i].line)")
                }
            }
        }
        constructions.sort { ($0.file, $0.index) < ($1.file, $1.index) }

        reporter.record("capture inventory: the table is 21 distinct rows, #1-#11 and #19-#21 HUD, #12-#18 not",
                        table.map(\.number) == Array(1...21)
                            && Set(table.map { "\($0.file) \($0.scope)" }).count == 21
                            && table.allSatisfy { ($0.coverage == .notHUD) == (12...18).contains($0.number) })

        func found(_ row: Row) -> [Site] {
            constructions.filter { $0.file == row.file && $0.place.scope == row.scope }
        }
        let extra = constructions.filter { c in
            !table.contains { $0.file == c.file && $0.scope == c.place.scope }
        }
        reporter.record("capture inventory: every construction is a row of the table", extra.isEmpty,
                        "constructions=\(constructions.count) unlisted=\(extra.map(\.label))")
        let miscounted = table.filter { found($0).count != 1 }
        reporter.record("capture inventory: every row has exactly one construction", miscounted.isEmpty,
                        "wrong=\(miscounted.map { "#\($0.number) has \(found($0).count)" })")

        let inHelper = registrations.filter {
            $0.file == floatingHelper.file && $0.place.scope == floatingHelper.scope
        }
        // Unconditional: in the function's own block, with no way out before it.
        let helperAlways = inHelper.allSatisfy { call in
            guard let source = sources.first(where: { $0.file == call.file }) else { return false }
            return call.place.block == call.place.functionID
                && runsThrough(source.tokens, from: call.place.functionID, to: call.index, name: call.name)
        }
        reporter.record("capture inventory: configureFloatingPanel registers its panel",
                        inHelper.map(\.name) == ["panel"] && helperAlways, "found=\(inHelper.map(\.label))")

        let floating = table.filter { $0.coverage == .floating }.map { "\($0.file) \($0.scope)" }.sorted()
        let helperCalls = configured.map { "\($0.file) \($0.place.scope)" }.sorted()
        reporter.record("capture inventory: configureFloatingPanel is used exactly by the five floating rows",
                        floating.count == 5 && helperCalls == floating,
                        "found=\(configured.count) \(helperCalls == floating ? "" : "\(helperCalls)")")

        // One call covers one construction, so two windows made in one function need two calls.
        var used = Set<String>()
        for row in table where row.coverage != .notHUD {
            let calls = row.coverage == .floating ? configured : registrations
            let uncovered = found(row).filter { c in
                guard let source = sources.first(where: { $0.file == c.file }),
                      let call = calls.first(where: {
                          $0.file == c.file && $0.place.block == c.place.block && $0.index > c.index
                              && $0.name == c.name && !used.contains("\($0.file) \($0.index)")
                              && runsThrough(source.tokens, from: c.index, to: $0.index, name: c.name)
                      }) else { return true }
                used.insert("\(call.file) \(call.index)")
                return false
            }
            let how = row.coverage == .floating ? "is passed to configureFloatingPanel" : "is registered"
            reporter.record("capture inventory: #\(row.number) \(row.scope) \(how) by its own name",
                            !found(row).isEmpty && uncovered.isEmpty,
                            uncovered.isEmpty ? "" : "uncovered=\(uncovered.map(\.label))")
        }

        let expected = ([(floatingHelper.file, floatingHelper.scope)]
            + table.filter { $0.coverage == .own }.map { ($0.file, $0.scope) })
            .map { "\($0.0) \($0.1)" }.sorted()
        let actual = registrations.map { "\($0.file) \($0.place.scope)" }.sorted()
        reporter.record("capture inventory: exactly ten registrations, each where the table puts it",
                        expected.count == 10 && actual == expected,
                        "found=\(registrations.count) \(actual == expected ? "" : "\(actual)")")

        reporter.record("capture inventory: only CaptureExclusion.swift assigns sharingType",
                        writers.isEmpty && sources.contains { $0.file == "CaptureExclusion.swift" },
                        "writers=\(writers)")
    }

    // MARK: reading

    private static func matches(_ source: Source, _ index: Int, _ texts: [String]) -> Bool {
        guard index + texts.count <= source.tokens.count else { return false }
        return texts.indices.allSatisfy { source.tokens[index + $0].text == texts[$0] }
    }

    private static func site(_ source: Source, _ index: Int, _ name: String) -> Site {
        Site(file: source.file, line: source.tokens[index].line, index: index, place: source.places[index],
             name: name)
    }

    /// `A.B.name` as written, for the identifier at `index`.
    private static func chain(_ tokens: [Token], endingAt index: Int) -> String {
        var parts = [tokens[index].text]
        var i = index
        while i >= 2 && tokens[i - 1].text == "." && isName(tokens[i - 2].text) {
            parts.insert(tokens[i - 2].text, at: 0)
            i -= 2
        }
        return parts.joined(separator: ".")
    }

    private static func isName(_ text: String) -> Bool {
        text.first.map { $0 == "_" || $0.isLetter } ?? false
    }

    /// The declarations `name` can mean inside the type `scope`: the innermost level that has one, and
    /// there this file's before another's.
    private static func resolve(_ name: String, at scope: String, file: String,
                                in declared: [Subclass]) -> [Subclass] {
        var outer = scope.split(separator: ".").map(String.init)
        while true {
            let path = (outer + [name]).joined(separator: ".")
            let found = declared.filter { $0.path == path }
            if !found.isEmpty {
                let here = found.filter { $0.file == file }
                return here.isEmpty ? found : here
            }
            if outer.isEmpty { return [] }
            outer.removeLast()
        }
    }

    /// Classes that inherit from a window class, through any number of steps.
    private static func windowSubclasses(_ sources: [Source]) -> [Subclass] {
        var declared: [(item: Subclass, scope: String, inherits: [String])] = []
        for source in sources {
            let tokens = source.tokens
            for i in tokens.indices where tokens[i].text == "class" && i + 2 < tokens.count
                && !["func", "var", "let"].contains(tokens[i + 1].text) {
                var j = i + 2
                while j < tokens.count && tokens[j].text != ":" && tokens[j].text != "{" { j += 1 }
                var inherits: [String] = []
                while j < tokens.count && tokens[j].text != "{" {
                    if isName(tokens[j].text) && tokens[j + 1].text != "." {
                        inherits.append(chain(tokens, endingAt: j))
                    }
                    j += 1
                }
                let scope = source.places[i].type
                let path = scope.isEmpty ? tokens[i + 1].text : "\(scope).\(tokens[i + 1].text)"
                declared.append((Subclass(file: source.file, path: path), scope, inherits))
            }
        }
        var found: [Subclass] = []
        var grew = true
        while grew {
            grew = false
            for entry in declared where !found.contains(where: {
                $0.file == entry.item.file && $0.path == entry.item.path
            }) && entry.inherits.contains(where: {
                ["NSPanel", "NSWindow", "AppKit.NSPanel", "AppKit.NSWindow"].contains($0)
                    || !resolve($0, at: entry.scope, file: entry.item.file, in: found).isEmpty
            }) {
                found.append(entry.item)
                grew = true
            }
        }
        return found
    }

    /// Is the token at `index` followed by an assignment (and not by `==`)?
    static func assigns(_ tokens: [Token], _ index: Int) -> Bool {
        var i = index + 1
        while i < tokens.count && tokens[i].text == ")" { i += 1 }
        return i < tokens.count && tokens[i].text == "="
            && !(i + 1 < tokens.count && tokens[i + 1].text == "=")
    }

    /// Is the property at `index` named by a key path (`\.name`, `\Type.name`)? Any of them can be the
    /// target of a write, so each counts as one.
    private static func inKeyPath(_ tokens: [Token], _ index: Int) -> Bool {
        var i = index - 1
        guard i >= 0, tokens[i].text == "." else { return false }
        while i >= 0 && (isName(tokens[i].text) || [".", "?", "!"].contains(tokens[i].text)) { i -= 1 }
        return i >= 0 && tokens[i].text == "\\"
    }

    /// Between two tokens of one block: nothing leaves early and `name` is not declared or assigned again.
    private static func runsThrough(_ tokens: [Token], from: Int, to: Int, name: String) -> Bool {
        ((from + 1)..<to).allSatisfy { i in
            if ["return", "throw", "break", "continue"].contains(tokens[i].text) { return false }
            guard tokens[i].text == name else { return true }
            let previous = tokens[i - 1].text
            return previous != "let" && previous != "var" && (previous == "." || !assigns(tokens, i))
        }
    }

    /// The variable a construction at `index` is assigned to, or "" if it is not assigned.
    private static func assignee(_ tokens: [Token], _ index: Int) -> String {
        func text(_ i: Int) -> String { i >= 0 ? tokens[i].text : "" }
        var i = index - 1
        if text(i) == "." && text(i - 1) == "AppKit" { i -= 2 }
        guard text(i) == "=" else { return "" }
        if text(i - 2) == ":" { return text(i - 3) }                              // let p: NSPanel =
        if ["?", "!"].contains(text(i - 1)) && text(i - 3) == ":" { return text(i - 4) }
        return text(i - 1)
    }

    /// What a call whose "(" should be at `index` is passed, without a leading `self.`.
    private static func argument(_ tokens: [Token], _ index: Int) -> String {
        guard index < tokens.count, tokens[index].text == "(" else { return "<not called>" }
        var depth = 0
        var parts: [String] = []
        for token in tokens[index...] {
            if token.text == "(" { depth += 1; if depth == 1 { continue } }
            if token.text == ")" { depth -= 1; if depth == 0 { break } }
            parts.append(token.text)
        }
        let joined = parts.joined()
        return joined.hasPrefix("self.") ? String(joined.dropFirst(5)) : joined
    }

    /// Identifiers and single punctuation marks, with comments and string contents dropped. Code inside
    /// a string interpolation is kept.
    static func tokenize(_ text: String) -> [Token] {
        let c = Array(text.unicodeScalars)
        var tokens: [Token] = []
        var i = 0
        var line = 1
        func at(_ k: Int) -> Unicode.Scalar { k < c.count ? c[k] : "\0" }
        func isWord(_ s: Unicode.Scalar) -> Bool { s == "_" || s.properties.isAlphabetic || ("0"..."9").contains(s) }
        func advance() { if at(i) == "\n" { line += 1 }; i += 1 }

        func string(hashes: Int) {
            let triple = at(i + 1) == "\"" && at(i + 2) == "\""
            let quotes = triple ? 3 : 1
            i += quotes
            while i < c.count {
                if at(i) == "\\" && (0..<hashes).allSatisfy({ at(i + 1 + $0) == "#" }) {
                    i += 1 + hashes
                    if at(i) == "(" { code(interpolation: true) } else { advance() }
                } else if (0..<quotes).allSatisfy({ at(i + $0) == "\"" })
                            && (0..<hashes).allSatisfy({ at(i + quotes + $0) == "#" }) {
                    i += quotes + hashes
                    return
                } else {
                    advance()
                }
            }
        }

        /// Reads to the end, or, for an interpolation, to the ")" matching the "(" it starts on.
        func code(interpolation: Bool) {
            var depth = 0
            while i < c.count {
                let s = at(i)
                if s == "/" && at(i + 1) == "/" {
                    while i < c.count && at(i) != "\n" { i += 1 }
                } else if s == "/" && at(i + 1) == "*" {
                    var nested = 0
                    repeat {
                        if at(i) == "/" && at(i + 1) == "*" { nested += 1; i += 2 }
                        else if at(i) == "*" && at(i + 1) == "/" { nested -= 1; i += 2 }
                        else { advance() }
                    } while nested > 0 && i < c.count
                } else if s == "\"" {
                    string(hashes: 0)
                } else if s == "#" {
                    var hashes = 0
                    while at(i) == "#" { hashes += 1; i += 1 }
                    if at(i) == "\"" { string(hashes: hashes) }
                } else if isWord(s) {
                    var word = String.UnicodeScalarView()
                    while i < c.count && isWord(at(i)) { word.append(at(i)); i += 1 }
                    tokens.append(Token(text: String(word), line: line))
                } else if s.properties.isWhitespace || s == "`" {
                    advance()
                } else {
                    tokens.append(Token(text: String(s), line: line))
                    i += 1
                    if s == "(" { depth += 1 }
                    if s == ")" { depth -= 1; if interpolation && depth == 0 { return } }
                }
            }
        }

        code(interpolation: false)
        return tokens
    }

    /// The enclosing types and function of every token, from the braces and the declarations before them.
    private static func places(_ tokens: [Token]) -> [Place] {
        struct Frame {
            let isType: Bool
            /// Empty for an ordinary block or closure.
            let name: String
            let id: Int
        }
        var stack: [Frame] = []
        var pending: (isType: Bool, name: String, depth: Int)?
        var depth = 0
        var result: [Place] = []
        func current() -> Place {
            let type = stack.filter { $0.isType }.map(\.name).joined(separator: ".")
            let inner = stack.reversed().prefix { !$0.isType }.first { !$0.name.isEmpty }
            return Place(type: type, function: inner?.name ?? "", functionID: inner?.id ?? -1,
                         block: stack.last?.id ?? -1)
        }
        for (i, token) in tokens.enumerated() {
            result.append(current())
            let previous = i > 0 ? tokens[i - 1].text : ""
            let next = i + 1 < tokens.count ? tokens[i + 1].text : ""
            // The innermost named frame is a type, so a `var` here is a member and not a local.
            let atMember = stack.last.map(\.isType) ?? true
            switch token.text {
            case "class", "struct", "enum", "extension", "actor", "protocol":
                if !["func", "var", "let", ":", ",", ")"].contains(next) && previous != "." {
                    pending = (true, next, depth)
                }
            case "func":
                pending = (false, next, depth)
            case "init" where previous != "." && ["(", "?", "!", "<"].contains(next):
                pending = (false, "init", depth)
            case "deinit":
                pending = (false, "deinit", depth)
            case "var", "let":
                if atMember { pending = (false, next, depth) }
            case "(", "[":
                depth += 1
            case ")", "]":
                depth -= 1
            case "{":
                if let p = pending, p.depth == depth {
                    stack.append(Frame(isType: p.isType, name: p.name, id: i))
                    pending = nil
                } else {
                    stack.append(Frame(isType: false, name: "", id: i))
                }
            case "}":
                if !stack.isEmpty { stack.removeLast() }
                pending = nil
            default:
                break
            }
        }
        return result
    }
}
