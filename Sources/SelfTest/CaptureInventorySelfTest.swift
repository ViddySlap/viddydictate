import Foundation

/// VDHIDE slice 2: the window inventory gate, part of the settings-defaults selftest. Every place
/// `Sources/App` makes a window must be one row of the table below, and every HUD row must register the
/// window it made with `CaptureExclusion`. Source shape only: Foundation, no AppKit, no window.
///
/// A construction is an `NSPanel(`/`NSWindow(` expression; the `super.init` in the initializer of a
/// window subclass; or a constructor call of a window subclass that has no such initializer. A new window
/// therefore turns this red until someone decides whether it is HUD-type.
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
    ]

    private static let floatingHelper = (file: "Phosphor.swift", scope: "Phosphor.configureFloatingPanel")

    private struct Token {
        let text: String
        let line: Int
    }

    /// Where a token sits: the named types around it, and the nearest function inside them.
    private struct Place {
        let type: String
        let function: String
        /// Distinguishes two functions of one name, such as overloads.
        let functionID: Int
        var scope: String { function.isEmpty ? type : "\(type).\(function)" }
    }

    private struct Source {
        let file: String
        let tokens: [Token]
        let places: [Place]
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
                let type = source.places[i].type.split(separator: ".").last.map(String.init) ?? ""
                if subclasses.contains(type) && source.places[i].function == "init" {
                    superInits.append((type, site(source, i, "self")))
                }
            }
        }
        let ownInit = Set(superInits.map(\.subclass))
        let constructed = Set(["NSPanel", "NSWindow"]).union(subclasses.subtracting(ownInit))

        var constructions = superInits.map(\.site)
        var registrations: [Site] = []
        var configured: [Site] = []
        var writers: [String] = []
        for source in sources {
            let tokens = source.tokens
            for i in tokens.indices {
                if constructed.contains(tokens[i].text)
                    && (matches(source, i + 1, ["("]) || matches(source, i + 1, [".", "init"])) {
                    constructions.append(site(source, i, assignee(tokens, i)))
                }
                if matches(source, i, ["CaptureExclusion", ".", "register"]) {
                    registrations.append(site(source, i, argument(tokens, i + 3)))
                }
                if matches(source, i, ["Phosphor", ".", "configureFloatingPanel"]) {
                    configured.append(site(source, i, argument(tokens, i + 3)))
                }
                if source.file != "CaptureExclusion.swift" && matches(source, i, ["sharingType", "="])
                    && !matches(source, i + 2, ["="]) {
                    writers.append("\(source.file):\(tokens[i].line)")
                }
            }
        }
        constructions.sort { ($0.file, $0.index) < ($1.file, $1.index) }

        reporter.record("capture inventory: the table is 18 distinct rows, #1-#11 HUD and #12-#18 not",
                        table.map(\.number) == Array(1...18)
                            && Set(table.map { "\($0.file) \($0.scope)" }).count == 18
                            && table.allSatisfy { ($0.coverage == .notHUD) == ($0.number > 11) })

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
        reporter.record("capture inventory: configureFloatingPanel registers its panel",
                        inHelper.map(\.name) == ["panel"], "found=\(inHelper.map(\.label))")

        // One call covers one construction, so two windows made in one function need two calls.
        var used = Set<String>()
        for row in table where row.coverage != .notHUD {
            let calls = row.coverage == .floating ? configured : registrations
            let uncovered = found(row).filter { c in
                guard let call = calls.first(where: {
                    $0.file == c.file && $0.place.functionID == c.place.functionID && $0.index > c.index
                        && $0.name == c.name && !used.contains("\($0.file) \($0.index)")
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
        reporter.record("capture inventory: exactly seven registrations, each where the table puts it",
                        expected.count == 7 && actual == expected,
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

    /// Classes that inherit from a window class, through any number of steps.
    private static func windowSubclasses(_ sources: [Source]) -> Set<String> {
        var declared: [(name: String, inherits: [String])] = []
        for source in sources {
            let tokens = source.tokens
            for i in tokens.indices where tokens[i].text == "class" && i + 2 < tokens.count {
                var j = i + 2
                while j < tokens.count && tokens[j].text != ":" && tokens[j].text != "{" { j += 1 }
                var inherits: [String] = []
                while j < tokens.count && tokens[j].text != "{" {
                    inherits.append(tokens[j].text)
                    j += 1
                }
                declared.append((tokens[i + 1].text, inherits))
            }
        }
        var found: Set<String> = []
        var grew = true
        while grew {
            grew = false
            for item in declared where !found.contains(item.name)
                && item.inherits.contains(where: { $0 == "NSPanel" || $0 == "NSWindow" || found.contains($0) }) {
                found.insert(item.name)
                grew = true
            }
        }
        return found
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
    private static func tokenize(_ text: String) -> [Token] {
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
            return Place(type: type, function: inner?.name ?? "", functionID: inner?.id ?? -1)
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
