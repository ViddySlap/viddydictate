import Foundation

/// The Feature Tour (spec section 7, D6/D7/D9/D10), as DATA: the pages, the chord placeholders they render from
/// the live hotkey map, the D10 coverage rule, the first-show rule, and the practice box's three states.
///
/// `FeatureTourWindowController` draws this and performs nothing on its own; every word a user reads in the
/// tour is in `FeatureTour.pages`, so a page edit is a one-file change and `--feature-tour-selftest` gates it
/// without AppKit or a Mac.
///
/// **Chords are never typed into the copy.** A page names a chord by placeholder (`{lock}`, `{wakeup}`) and
/// `render(_:map:)` fills it from the `HotkeyMap` the Hotkeys tab edits, with the same `KeySpec.label` the
/// Hotkeys tab draws, so a rebound key reads as rebound here too. Fixed keys that no map owns (Esc, the A/B
/// picker's arrows and Return) are plain words.
///
/// **D10.** Every built-in hotkey slot (the wakeup and each `HotkeyCommand`) is listed in some page's `commands`
/// and named by placeholder in that page's text. A user's own custom hotkeys are not listed one by one; the
/// Sticky Skills page says how to make one.
///
/// **D7.** The tour explains and links. A page may carry one `settingsLink` (opened with the Settings window's
/// own `show(tab:)`) and one `liveStatus` readout; nothing here installs, starts or changes anything.
struct FeatureTourPage: Equatable {
    /// Stable, used in render file names and view identifiers.
    let id: String
    let title: String
    /// What the feature does and how to trigger it, one short paragraph per line, with chord placeholders.
    let body: [String]
    /// The one thing a user would not guess. Drawn in its own card. Placeholders allowed.
    let nonObvious: String?
    /// The built-in hotkey slots this page teaches, in the order its keys card lists them. Each one must also be
    /// named by placeholder in the page's text (`--feature-tour-selftest` holds both directions).
    let commands: [HotkeySlot]
    /// The Settings tab the page's "Open the ... tab" button opens, if any.
    let settingsLink: SettingsTab?
    /// The live readout the page shows, if any.
    let liveStatus: FeatureTourLiveStatus?

    init(id: String, title: String, body: [String], nonObvious: String? = nil, commands: [HotkeySlot] = [],
         settingsLink: SettingsTab? = nil, liveStatus: FeatureTourLiveStatus? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.nonObvious = nonObvious
        self.commands = commands
        self.settingsLink = settingsLink
        self.liveStatus = liveStatus
    }

    /// Every user-visible string the page carries, unrendered (placeholders intact).
    var templates: [String] { [title] + body + (nonObvious.map { [$0] } ?? []) }

    func renderedBody(map: HotkeyMap) -> [String] { body.map { FeatureTour.render($0, map: map) } }
    func renderedNonObvious(map: HotkeyMap) -> String? { nonObvious.map { FeatureTour.render($0, map: map) } }
}

/// The live readouts a page can carry. Each is read, never acted on (D7).
enum FeatureTourLiveStatus: String, CaseIterable {
    /// Microphone / Accessibility / Input Monitoring, granted or not (`PermissionsStatus`, the reading the
    /// first-run permissions screen uses).
    case permissions
    /// LM Studio and Ollama, each in the Setup tab's own state words (`LocalAppRows`).
    case localApps
    /// D9's practice box, or the reason it is not live yet.
    case practice
}

/// One chord the tour's keyboard acts out (VDTOUR "Chord items"), with its keys already placed from the page's map
/// snapshot, so the same item always paints the same caps.
struct ChordItem: Equatable {
    /// The slot's placeholder token, or `cancelID`.
    let id: String
    /// The keys card's row label.
    let label: String
    /// The caps held down, wakeup first. A key with no place on the drawing is absent, and `drawable` is false.
    let holds: [KeyPlace]
    /// The cap tapped while they are held; nil for the wakeup-only item, or when the key has no place.
    let tap: KeyPlace?
    /// The wakeup-only item: its middle phase says "talk" instead of tapping a key.
    let talk: Bool
    /// The chord in words, with the live key names.
    let caption: String
    /// False when ANY key of the chord has no place, or the tap is on a cap already held: the keyboard then lights
    /// nothing at all.
    let drawable: Bool

    static let cancelID = "cancel"
    static let cancelLabel = "Cancel the take"
}

enum FeatureTour {

    // MARK: - The pages

    /// The 14 pages: spec section 7's, plus Bullseye, Ask-back and the Screenshot tray (VDTOUR), as amended by grill
    /// `viddydictate-grill-20260930` (page 8, Local models: LM Studio simple, Ollama advanced, Staff picks, the
    /// one-time macOS prompt, the memory budget, the MLX tip).
    static let pages: [FeatureTourPage] = [
        FeatureTourPage(
            id: "welcome",
            title: "Welcome to ViddyDictate",
            body: [
                "Hold {wakeup}, talk, and let go. With the starting settings, your words land in the text field you're in.",
                "While you talk, a small waveform pill follows your pointer. Marks beside it show hands-free, cleanup and bullseye. Its size is on the Appearance tab.",
                "Speech becomes text on this Mac, and saved audio stays here (Audio tab). Cloud providers and web answers send what they need online.",
                "This tour takes a few minutes. It's in the menu bar under Feature Tour\u{2026} whenever you want it again.",
            ],
            commands: [.wakeup]),
        FeatureTourPage(
            id: "permissions",
            title: "Three permissions",
            body: [
                "Microphone lets ViddyDictate hear you. Accessibility lets it type into the app you're using. "
                    + "Input Monitoring lets the hotkey work while another app is in front.",
            ],
            nonObvious: "After you turn on Accessibility or Input Monitoring, quit and reopen ViddyDictate. "
                + "Until then the hotkeys stay dead.",
            settingsLink: .setup,
            liveStatus: .permissions),
        FeatureTourPage(
            id: "dictation",
            title: "Dictation controls",
            body: [
                "Hold {wakeup} and tap {lock} to latch hands-free; do it again and let go to finish. Hold {wakeup} and tap Esc to cancel.",
                "Right after a cleanup, cursor unmoved, hold {wakeup} and tap {undo} for your raw words, pasted or copied. In a sticky note, it puts the note back as it was.",
                "Hold {wakeup} and tap {recentDictations} for your last three takes, or {history} for the History tab.",
                "Recent clipboard uses {wakeup}+{recentClipboard}.",
            ],
            nonObvious: "The Dictionary teaches Whisper how to spell your names and terms. Hold {wakeup} and tap {dictionary} to add a word or phrase. The full list is on the Dictionary tab in Settings.",
            commands: [.wakeup, .command(.lock), .command(.undo), .command(.dictionary), .command(.history), .command(.recentDictations), .command(.recentClipboard)],
            settingsLink: .dictionary,
            liveStatus: .practice),
        FeatureTourPage(
            id: "bullseye",
            title: "Bullseye",
            body: [
                "While you dictate into another app, a blinking target usually marks where your words are headed.",
                "Bullseye off, the starting setting: they land in the text field you're in when they're ready, or are copied for you to paste.",
                "Bullseye on: they aim for the field you started in. If it has changed, they may land in a similar field in that app, or be copied.",
                "Hold {wakeup} and tap {bullseyeToggle} to switch. It counts from your next dictation and stays set after a restart.",
            ],
            nonObvious: "A small target in the pill means bullseye is on. Email and your own replace-in-place modes aim for the starting field either way. But if you didn't start in a sticky note and one is the active window when the text arrives, that note normally takes it.",
            commands: [.wakeup, .command(.bullseyeToggle)],
            settingsLink: .hotkeys),
        FeatureTourPage(
            id: "cleanup",
            title: "Cleanup",
            body: [
                "Hold {wakeup} and tap {cleanupToggle} to turn cleanup on or off. It normally stays on for later dictations; a restart turns it off.",
                "While it's on, hold {wakeup} and tap {levelUp} or {levelDown} to step between Cleanup, Tighten and Summarize.",
                "The pill shows your level. A take under 25 words only gets Cleanup.",
            ],
            nonObvious: "When a cleanup looks off, an A/B picker appears. Use the arrow keys to choose, then Return, so you can keep your raw words.",
            commands: [.wakeup, .command(.cleanupToggle), .command(.levelUp), .command(.levelDown)],
            settingsLink: .hotkeys),
        FeatureTourPage(
            id: "ask-back",
            title: "Ask-back",
            body: [
                "Before Tighten or Summarize rewrites a longer take, ViddyDictate may ask a short question about anything unclear.",
                "Use the up and down arrows and Return, click a choice, or hold the / key and say your answer. If your wakeup is a modifier key, tap it once for choice one, twice for two.",
                "Esc drops a voice answer in progress; otherwise it lets the writer decide. A dictation left waiting when you start a new one is kept in History and usually pastes later.",
                "It also asks about selected text when you hold {wakeup} and tap {cleanupSelection}. Choose Careful or Fast on the Hotkeys tab.",
            ],
            nonObvious: "It needs Claude or Codex and at least 50 words. A question-mark button beside the pill means it's on for this level. Click it to turn it off; turn it back on with the checkbox on the Hotkeys tab.",
            commands: [.wakeup, .command(.cleanupSelection)],
            settingsLink: .hotkeys),
        FeatureTourPage(
            id: "providers",
            title: "Text providers",
            body: [
                "Cleanup, email, web answers and Sticky Skills need a text provider: Claude, Codex, or Local "
                    + "(a model on this Mac).",
                "Pick providers for cleanup, email and web answers on the Hotkeys tab; Sticky Skills have their "
                    + "own tab. Cleanup, email and web answers start on a Staff pick you can change.",
            ],
            nonObvious: "Plain dictation works with no provider at all.",
            settingsLink: .setup),
        FeatureTourPage(
            id: "local-models",
            title: "Local models",
            body: [
                "LM Studio is the simple choice. Ollama is the advanced one. Use either, or both.",
                "Every built-in model is a Staff pick you're free to change.",
                "Models ViddyDictate loads pass a memory budget check and unload when idle. "
                    + "For \u{201C}Not enough space in RAM\u{201D}, raise the budget on the Setup tab or pick a "
                    + "smaller model, usually on Hotkeys.",
                "Tip: on a Mac with 32 GB or more, Ollama can run faster with its MLX option. ViddyDictate never "
                    + "turns it on for you.",
            ],
            nonObvious: "The first time the Ollama app starts, macOS asks for Touch ID or your password so it can install "
                + "its command-line tool. Approve it once.",
            settingsLink: .setup,
            liveStatus: .localApps),
        FeatureTourPage(
            id: "selection",
            title: "Selection tools",
            body: [
                "Select text, hold {wakeup} and tap {cleanupSelection}. Pick Cleanup, Tighten or Summarize with the arrows, press Return. Keep it selected; the result normally replaces it.",
                "For email, hold {wakeup}, tap {email}, say at least three words and let go. Say fewer, or nothing, and it writes from your selected text instead.",
            ],
            nonObvious: "When working from a selection, if no words can be copied from it, your clipboard is used instead. Tapping {email} again before you let go calls the email off.",
            commands: [.wakeup, .command(.cleanupSelection), .command(.email)],
            settingsLink: .hotkeys),
        FeatureTourPage(
            id: "web-answers",
            title: "Web answers",
            body: [
                "Hold {wakeup}, tap {searchLocal}, ask a question of two words or more and let go. A model on this Mac can search the web before the answer. This key needs a local model app and the web search helper.",
                "Use {searchGemini} the same way to search with Gemini instead. It needs a Gemini key on the Setup tab.",
            ],
            nonObvious: "Answers land in a sticky note. They're never pasted into your document.",
            commands: [.wakeup, .command(.searchLocal), .command(.searchGemini)],
            settingsLink: .setup),
        FeatureTourPage(
            id: "sticky-notes",
            title: "Sticky notes",
            body: [
                "Hold {wakeup} and tap {notes} to open your sticky notes. Notes have tabs, and you can drag one "
                    + "out into its own window.",
                "Notes created in Stickies with text or attachments stay searchable in History after closing for the time in "
                    + "Notes settings: 24 hours, 1 week or indefinitely. Notes are markdown files agents can read.",
            ],
            nonObvious: "Files mode: use Open With on a .md file to open it here. Files it opens are backed up first. "
                + "Some open read-only, and some are refused.",
            commands: [.wakeup, .command(.notes)],
            settingsLink: .notes),
        FeatureTourPage(
            id: "screenshot-tray",
            title: "Screenshot tray",
            body: [
                "The tray is off until you turn it on in Appearance. It shows a small thumbnail of the latest screenshot.",
                "Hover to enlarge it, click to open it, or double-click to show it in Finder. Right-click for a menu.",
                "Drag the image out to copy it to another app.",
                "Appearance sets how long it stays, its screen corner and hover enlargement. Optional cleanup can move the original to the Trash after you drag it to another app.",
            ],
            settingsLink: .appearance),
        FeatureTourPage(
            id: "skills",
            title: "Sticky Skills and custom hotkeys",
            body: [
                "Sticky Skills run on a whole note. The built-in Note to Handoff can also look at images and video frames, within limits; on Local that needs a vision model.",
                "Make your own mode with + Add new hotkey on the Hotkeys tab: its key, its prompt, and where the result lands.",
                "Check Toggleable on email, or your own spoken replace-in-place mode, to keep it on until you tap its key again, switch modes or restart.",
            ],
            nonObvious: "Every key listed on the Hotkeys tab can be rebound there. This tour shows your own keys.",
            settingsLink: .hotkeys),
        FeatureTourPage(
            id: "staying-current",
            title: "Staying current",
            body: [
                "ViddyDictate checks for updates and tells you. It never updates itself.",
                "Settings\u{2026} and this tour are both in the menu bar.",
            ]),
    ]

    // MARK: - Chords from the live map

    /// The built-in hotkey slots, every one of which D10 says some page must teach. Read from the enum, so a
    /// command added to `HotkeyCommand` without a page fails the gate rather than shipping untaught.
    static var builtInSlots: [HotkeySlot] { [.wakeup] + HotkeyCommand.allCases.map { .command($0) } }

    /// The placeholder name for a slot: `wakeup`, or the command's raw value (`lock`, `cleanupToggle`, ...).
    static func token(for slot: HotkeySlot) -> String {
        switch slot {
        case .wakeup: return "wakeup"
        case .command(let command): return command.rawValue
        }
    }

    static func slot(forToken token: String) -> HotkeySlot? {
        if token == "wakeup" { return .wakeup }
        return HotkeyCommand(rawValue: token).map { .command($0) }
    }

    /// The chord a slot is bound to, exactly as the Hotkeys tab draws it (`KeySpec.label`).
    static func chordLabel(_ slot: HotkeySlot, map: HotkeyMap) -> String {
        switch slot {
        case .wakeup: return map.wakeup.label
        case .command(let command): return map.key(for: command)?.label ?? "Not set. Pick a key in Settings, Hotkeys."
        }
    }

    /// Every `{name}` in `template`, in order, known or not.
    static func placeholders(in template: String) -> [String] {
        var names: [String] = []
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            let after = rest.index(after: open)
            guard let close = rest[after...].firstIndex(of: "}") else { break }
            names.append(String(rest[after..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return names
    }

    /// Fill every known placeholder from `map`. An unknown name is left as written, braces and all, so a typo
    /// shows up on screen and in the gate rather than vanishing.
    static func render(_ template: String, map: HotkeyMap) -> String {
        if template == "Recent clipboard uses {wakeup}+{recentClipboard}." {
            return map.recentClipboardInstruction()
        }
        var out = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let after = rest.index(after: open)
            guard let close = rest[after...].firstIndex(of: "}") else {
                rest = rest[open...]
                break
            }
            let name = String(rest[after..<close])
            if let slot = slot(forToken: name) {
                out += chordLabel(slot, map: map)
            } else {
                out += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    // MARK: - Chord items (the keyboard's script)

    /// Cancel is the wakeup plus this fixed key. Not a `HotkeyCommand` and not rebindable.
    static let cancelKey = KeySpec.regular(keyCode: 53, label: "Esc")
    /// The Shift a Shift-qualified chord is drawn holding.
    private static let drawnShift = KeySpec.modifier(mask: 0x02, label: "Shift")

    /// The wakeup as it is held. The live handler checks a regular wakeup's key and never its Shift qualifier
    /// (`HotkeyMonitor`), and a Shift capture stores the shifted character (Shift+1 as !), so the key is named by
    /// its cap. Named keys keep `KeyNaming`'s name (the space bar's cap is blank), as do keys with no cap.
    private static func heldWakeup(_ map: HotkeyMap) -> KeySpec {
        var key = map.wakeup
        guard !key.isModifier else { return key }
        if KeyNaming.specialKeys[key.code] == nil, let place = FeatureTourKeyboard.place(for: key) {
            key.label = FeatureTourKeyboard.legend(place)
        } else {
            key.label = unshiftedLabel(key.label)
        }
        return key
    }

    /// A key's label without the Shift glyph a Shift-qualified capture puts in front.
    private static func unshiftedLabel(_ label: String) -> String {
        label.hasPrefix("\u{21E7}") ? String(label.dropFirst()) : label
    }

    /// The Cancel row's key chip: the wakeup as it is held, then the fixed key.
    static func cancelChipLabel(map: HotkeyMap) -> String { "\(heldWakeup(map).label) \(cancelKey.label)" }

    /// One item per slot in the page's `commands`, in order, plus Dictation's Cancel item after Lock.
    static func chordItems(page: FeatureTourPage, map: HotkeyMap) -> [ChordItem] {
        var items = page.commands.map { chordItem($0, page: page, map: map) }
        if page.id == "dictation",
           let lock = items.firstIndex(where: { $0.id == token(for: .command(.lock)) }) {
            let wakeup = heldWakeup(map)
            items.insert(chordItem(id: ChordItem.cancelID, label: ChordItem.cancelLabel, holding: [wakeup],
                                   tapping: cancelKey,
                                   caption: "Hold \(wakeup.label), tap \(cancelKey.label), let go"),
                         at: lock + 1)
        }
        return items
    }

    private static func chordItem(_ slot: HotkeySlot, page: FeatureTourPage, map: HotkeyMap) -> ChordItem {
        let wakeup = heldWakeup(map)
        switch slot {
        case .wakeup where page.id == "ask-back":
            // On this page the wakeup answers a card: a short tap picks, a hold starts a new take.
            return chordItem(id: token(for: slot), label: wakeupRowLabel, holding: [], tapping: wakeup,
                             caption: "Tap \(wakeup.label) once for the first answer, twice for the second; "
                                 + "hold it to say your own")
        case .wakeup:
            return chordItem(id: token(for: slot), label: wakeupRowLabel, holding: [wakeup], tapping: nil,
                             caption: "Hold \(wakeup.label), talk, let go")
        case .command(let command):
            guard let key = map.key(for: command) else {
                return ChordItem(id: token(for: slot), label: command.label, holds: [], tap: nil,
                                 talk: false, caption: "Not set. Pick a key in Settings, Hotkeys.", drawable: false)
            }
            let shifted = !key.isModifier && key.shift
            // The caption says Shift in words, so the label's own Shift glyph would say it twice.
            let name = shifted ? unshiftedLabel(chordLabel(slot, map: map)) : chordLabel(slot, map: map)
            // A Left Shift wakeup already holds the cap Shift is drawn on: one physical hold, named once.
            let addsShift = shifted && FeatureTourKeyboard.place(for: wakeup) != FeatureTourKeyboard.place(for: drawnShift)
            return chordItem(id: token(for: slot), label: command.label,
                             holding: addsShift ? [wakeup, drawnShift] : [wakeup], tapping: key,
                             caption: "Hold \(wakeup.label)\(addsShift ? " and Shift" : ""), tap \(name), let go")
        }
    }

    /// Places a chord's keys. `tapping == nil` is the wakeup-only item, which talks.
    private static func chordItem(id: String, label: String, holding: [KeySpec], tapping: KeySpec?,
                                  caption: String) -> ChordItem {
        let held = holding.map(FeatureTourKeyboard.place(for:))
        let tapped = tapping.flatMap(FeatureTourKeyboard.place(for:))
        // A held key can't also be tapped (wakeup K with Lock on Shift+K), so that chord can't be acted out.
        let tapPlayable = tapping == nil || (tapped != nil && !held.contains(tapped))
        return ChordItem(id: id, label: label, holds: held.compactMap { $0 }, tap: tapped, talk: tapping == nil,
                         caption: caption, drawable: !held.contains(nil) && tapPlayable)
    }

    // MARK: - D10 coverage

    /// The built-in slots no page lists in its `commands`. Empty is the D10 rule holding.
    static func uncoveredSlots(in pages: [FeatureTourPage]) -> [HotkeySlot] {
        let listed = Set(pages.flatMap { $0.commands.map(token(for:)) })
        return builtInSlots.filter { !listed.contains(token(for: $0)) }
    }

    // MARK: - Copy for the window

    static let windowTitle = "Feature Tour"
    static let menuTitle = "Feature Tour\u{2026}"
    static let backTitle = "Back"
    static let nextTitle = "Next"
    static let doneTitle = "Done"
    static let skipTitle = "Skip tour"
    static let nonObviousHeader = "WORTH KNOWING"
    /// The Hotkeys tab's own legend wording, so the tour's keys card reads the same.
    static let keysHeader = "KEYS ON THIS PAGE  (hold the wakeup, tap a key)"
    static let wakeupRowLabel = "Dictation wakeup \u{2014} hold to dictate"
    static let permissionsHeader = "ON THIS MAC NOW"
    static let localAppsHeader = "LOCAL MODEL APPS ON THIS MAC NOW"
    static let practiceHeader = "TRY IT HERE"

    static func stepText(_ index: Int, of count: Int) -> String { "\(index + 1) of \(count)" }

    static func settingsButtonTitle(_ tab: SettingsTab) -> String { "Open the \(tab.rawValue) tab" }
}

// MARK: - First show (D6)

/// When the tour opens by itself: once, on the first launch of a fresh install, after the first-run setup window
/// and provider onboarding have closed. Never for an upgrading user, who reaches it from the menu bar.
///
/// "Fresh" is decided ONCE, on the first launch that knows about the tour, by S8's own upgrader detection: a
/// launch where `FirstRunSetupLaunchRule` shows the first-run setup window is a fresh install, and one where it
/// does not (the core is already installed, from this version's queue or an earlier version's) is an existing
/// install. The answer is written down at once, before any window, so a fresh user who relaunches before the
/// tour ever appeared (the post-permission relaunch, with the core installed by then) is still owed it.
enum FeatureTourFirstShow {
    struct State: Equatable {
        /// The install has been classified fresh or existing (`Settings.featureTourLaunchClassified`).
        var classified: Bool
        /// The tour has been shown, or this is an existing install (`Settings.featureTourSeen`).
        var seen: Bool
    }

    enum Entry: Equatable {
        /// The automatic first show, after setup and onboarding.
        case launch
        /// The menu bar item. Always opens the tour.
        case menu
    }

    /// Run at the start of every launch. Only the first launch that sees `classified == false` changes anything:
    /// an install whose first-run setup window is not shown is an existing install, marked seen.
    static func classify(_ state: State, setupWindowShowsThisLaunch: Bool) -> State {
        guard !state.classified else { return state }
        return State(classified: true, seen: state.seen || !setupWindowShowsThisLaunch)
    }

    static func shouldShow(_ entry: Entry, _ state: State) -> Bool {
        switch entry {
        case .menu: return true
        case .launch: return state.classified && !state.seen
        }
    }

    /// Marked when the tour is SHOWN, not when it is finished: closing it halfway is not a reason to show it again.
    static func shown(_ state: State) -> State { State(classified: true, seen: true) }
}

// MARK: - The practice box (D9)

/// Page 3's practice box. It is only worth typing into when the hotkey tap is live in THIS launch; a fresh install
/// that granted Accessibility and Input Monitoring after launch has the grants but not the tap, and macOS only
/// lets the tap start on the next launch.
enum FeatureTourPractice {
    enum State: Equatable {
        case ready
        /// Both grants are on but the tap is not live in this launch.
        case relaunchNeeded
        /// One of the two hotkey grants is still off.
        case grantFirst
    }

    /// `tapLive` is the launch's own answer: `AppDelegate.startController()` installed the event tap.
    static func state(tapLive: Bool, accessibility: Bool, inputMonitoring: Bool) -> State {
        if tapLive { return .ready }
        return accessibility && inputMonitoring ? .relaunchNeeded : .grantFirst
    }

    static let relaunchNote = "Relaunch ViddyDictate, then try here."

    static func note(_ state: State, map: HotkeyMap) -> String {
        switch state {
        case .ready:
            return FeatureTour.render("Hold {wakeup}, say a sentence, and let go. Your words land in this box.",
                                      map: map)
        case .relaunchNeeded:
            return relaunchNote
        case .grantFirst:
            return "Turn on Accessibility and Input Monitoring (page 2), then relaunch ViddyDictate and try here."
        }
    }

    static let placeholder = "Your words land here."
}
