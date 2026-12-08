import AppKit
import Foundation

// VDASK-3 controller trace test. Drives the REAL DictationController headless (null-style HUD that records,
// the way TailCheckSelfTest drives deliver()) with a fake review provider, a fake write provider and a fake
// clock, injected through DictationController.AskBackSeams. The rig installs the controller's real HotkeyMonitor
// callbacks (`installHotkeyCallbacks()`, the same call `startMonitoring()` makes first) and then drives the REAL
// HotkeyMonitor routing functions (`keyTakenBeforeWakeup`, `takeAskBackKey`, `fireWakeup`) the CGEvent tap
// calls, so a key or a press reaches the controller's own handlers; only the tap itself cannot run without a
// window server. Source-shape rows cover only wiring no headless row can reach:
// the tap callback's own call into those functions, beginRecording's placement clear (it needs the mic, AX
// and the daemon), and the card row's hit test (AppKit view). Every fixture is synthetic text.

private final class TraceHUD: HUDPresenting {
    var onLock: (() -> Void)?
    var onStop: (() -> Void)?
    var onSettings: (() -> Void)?
    var samplesProvider: (() -> [Float])?
    var onSetLevel: ((Int) -> Void)?
    var onToggleAskBack: (() -> Void)?
    var toggles: [AskBackToggleState] = []
    /// Per push in `toggles`: was the one-shot slot already empty when it arrived?
    var toggleSlotEmpty: [Bool] = []
    var log: [String] = []

    func show() { log.append("show") }
    func hide() { log.append("hide") }
    func setTakeActive(_ active: Bool) { log.append("active:\(active)") }
    func setRecoveryPending(takeID: UUID, pending: Bool) {}
    func setHotkeyMap(_ map: HotkeyMap) {}
    func flashModeBadge(glyph: String, label: String) {}
    func flashCleanupBadge(label: String) {}
    func setThinking(_ on: Bool) { log.append("thinking:\(on ? "on" : "off")") }
    func setCleanup(enabled: Bool, level: Int) {}
    func setArmedMode(glyph: String?) {}
    func setBullseyeArmed(_ armed: Bool) {}
    func update(state: String, target: String?, text: String, locked: Bool) { log.append("update:\(state)") }
    func toast(_ message: String, duration: TimeInterval, forceFull: Bool, action: (() -> Void)?) { log.append("toast:\(message)") }
    func answer(_ text: String) {}
    func setAskBackToggle(_ state: AskBackToggleState) {
        toggles.append(state)
        toggleSlotEmpty.append(TransformArmState.shared.armedOneShot == nil)
    }
}

private final class TraceHook: TailCheckDictationHook {
    private(set) var finals: [String] = []
    /// Called after each landing with the number of landings so far; a row uses it to hold a delivery open.
    var onCall: ((Int) -> Void)?
    func call(finalText: String, rawText: String, segments: [TailCheck.Segment], cleanupLevel: String) {
        finals.append(finalText)
        onCall?(finals.count)
    }
}

private final class TraceCard: AskCardPresenting {
    var onChoose: ((UUID, Int) -> Void)?
    var shown: [AskCardModel] = []
    var hides = 0
    func show(_ card: AskCardModel, anchor: CGPoint) { shown.append(card) }
    func setHighlight(cardID: UUID, index: Int) {}
    func hide() { hides += 1 }
    var statuses: [(UUID, String?)] = []
    func setStatus(cardID: UUID, text: String?) { statuses.append((cardID, text)) }
    var lastStatus: String? { statuses.last?.1 }
}

/// VDASK-7: the level picker without a window. It mirrors `LevelPickerPanel`'s three-way index so the
/// real commit path (and the real "closed before the card" order) runs headless.
private final class TracePicker: LevelPickerPresenting {
    private(set) var selectedIndex = CleanupLevel.tighten.rawValue
    private(set) var shows = 0
    private(set) var hides = 0
    func show(selected: Int) { selectedIndex = CleanupLevel.clamped(selected).rawValue; shows += 1 }
    func moveLeft() { selectedIndex = CleanupLevel.clamped(selectedIndex - 1).rawValue }
    func moveRight() { selectedIndex = CleanupLevel.clamped(selectedIndex + 1).rawValue }
    func hide() { hides += 1 }
}

/// VDASK-7: where the selected text's captured note target receives the transform. A headless row has no
/// editor, so the notes-delivery callback records the landing instead.
private final class TraceNotes {
    var target: NotesDictationTarget?
    var delivered: [(noteId: String, text: String)] = []
    var activeInserted: [String] = []
}

private final class TraceClock {
    var now = 0.0
    private var nextID = 0
    private var timers: [(id: Int, due: Double, fire: () -> Void)] = []
    func schedule(_ after: TimeInterval, _ fire: @escaping () -> Void) -> () -> Void {
        nextID += 1
        let id = nextID
        timers.append((id, now + after, fire))
        return { [self] in timers.removeAll { $0.id == id } }
    }
    func advance(by dt: Double) {
        let t = now + dt
        while let next = timers.filter({ $0.due <= t + 1e-9 }).min(by: { $0.due < $1.due }) {
            timers.removeAll { $0.id == next.id }
            now = max(now, next.due)
            next.fire()
        }
        now = t
    }
}

private enum TKey {
    static let esc: Int64 = 53, ret: Int64 = 36, enter: Int64 = 76
    static let up: Int64 = 126, down: Int64 = 125, left: Int64 = 123, right: Int64 = 124
}

private let traceTranscript = "We should ship on Friday. Actually let\u{2019}s ship on Monday instead. Don\u{2019}t tell the client yet, it\u{2019}s risky. The Blue Folder goes to Ana. "
    + (0..<40).map { "filler\($0)" }.joined(separator: " ")
private let traceReviewJSON = "{\"spots\":[],\"questions\":[{\"question\":\"Which day?\",\"quote\":\"ship on Friday\","
    + "\"why\":\"two days are named\",\"options\":[\"Friday\",\"Monday\"]}]}"
private let traceCleaned = "Ship on Friday. Keep the Blue Folder with Ana."
private let traceNewText = "Lunch is at noon on Tuesday."

private func traceSettle() {
    if Thread.isMainThread { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03)) }
    else { DispatchQueue.main.sync {} }
}

/// Diagnostic-only private pasteboard preflight for the runtime probe. It uses its own UUID-named board,
/// never `.general`, and does not read or write the rig board, Settings or any controller counter.
private func tracePasteboardPreflight() {
    let marker = "DIAG-PB-MARKER-SYNTHETIC"
    let board = NSPasteboard(name: NSPasteboard.Name(AppIdentity.queueLabel("askback-ctl-diag-preflight-\(UUID().uuidString)")))
    let c0 = board.changeCount
    _ = board.clearContents()
    let cClear = board.changeCount
    let setStringOK = board.setString(marker, forType: .string)
    let cWrite = board.changeCount
    let read = board.string(forType: .string) ?? "nil"
    print("DIAG-PB c0=\(c0) clear=\(cClear) write=\(cWrite) setString=\(setStringOK) read=\(read) marker=\(marker)")
    board.releaseGlobally()
}

private final class TraceRig {
    let clock = TraceClock()
    let hud = TraceHUD()
    let hook = TraceHook()
    let card = TraceCard()
    let picker = TracePicker()
    let notes = TraceNotes()
    let pasteboard: NSPasteboard
    let store: TranscriptionHistory
    let root: URL
    let previousStore: TranscriptionHistory
    var ctl: DictationController!
    var reviews: [(system: String, input: String, done: (AskBackProviderReply) -> Void)] = []
    var writes: [(request: TextTransformRequest, done: TextTransformClient.Completion)] = []
    var newTakeStates: [String] = []
    var abShown: [(raw: String, cleaned: String)] = []
    var retryPosts = 0
    private var observer: NSObjectProtocol?
    var takeID = UUID()
    /// Where the rig's takes land. `.live` (the default, bullseye landing off) pastes through the controller's
    /// `livePaste` seam, whose completion the rig controls; `.noTarget` is the locked landing with no captured
    /// field, which only copies the text to the clipboard for a manual Cmd+V.
    enum Route { case live, noTarget }
    var route = Route.live
    /// The faked paste on the live route. `liveAttempts` records every call; `liveCanPaste = false` is "focus left
    /// the field" (the click-away park). With `liveHold` the paste's completion waits for `finishLivePaste()`.
    var liveAttempts: [String] = []
    var liveCanPaste = true
    var liveHold = false
    var liveDone: [() -> Void] = []
    /// VDASK-4: the fake recorder and transcriber behind `askSeams.voice*`. `voiceDone` holds the transcribe
    /// completions the controller handed over, so a row decides when (and whether) each transcript arrives.
    var micOK = true
    var micAuthorized = true
    var voiceStarts = 0
    var voiceDiscards = 0
    var voiceDone: [(String?) -> Void] = []
    /// VDASK-7 repair rows: a captured foreign destination and whether Notes became key during the card.
    var notesKey = false
    var capturedTargets: [(label: String, text: String)] = []

    init() {
        pasteboard = NSPasteboard(name: NSPasteboard.Name(AppIdentity.queueLabel("askback-ctl-selftest-\(UUID().uuidString)")))
        root = FileManager.default.temporaryDirectory.appendingPathComponent("askback-ctl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = TranscriptionHistory(directory: root, maxEntries: { 100 })
        previousStore = TranscriptionHistory.shared
        TranscriptionHistory.shared = store
        let notesCallbacks = NotesDeliveryCallbacks(
            onSnapshotNoteTarget: { [notes] _ in notes.target },
            onDeliverToNoteTarget: { [notes] target, text in
                notes.delivered.append((noteId: target.noteId, text: text))
                return .delivered
            },
            onInsertIntoActiveNote: { [notes] text in
                notes.activeInserted.append(text)
                return .delivered
            },
            onResolveReplaceHighlightTarget: { nil },
            onShowReplaceHighlight: { _, _, _ in },
            onClearReplaceHighlight: { _ in },
            onUndoNoteDelivery: { _ in false },
            onReplaceNoteDelivery: { _, _ in false },
            onCurrentNoteId: { nil })
        ctl = DictationController(
            callbacks: DictationControllerCallbacks(
                onStateChange: { _ in }, onOpenSettings: {}, onOpenDictionary: {}, onOpenHistory: {}, onOpenNotes: {},
                notesWindowIsKey: { [unowned self] in self.notesKey }, onCleanupModeChange: { _ in }),
            notesDelivery: NotesDeliveryCoordinator(callbacks: notesCallbacks),
            tailCheckHook: hook,
            clipboardPasteboard: pasteboard,
            hud: hud)
        ctl.wasLocked = true
        ctl.takeLandAtStart = false
        ctl.askSeams.livePaste = { [unowned self] text, done in
            liveAttempts.append(text)
            guard liveCanPaste else { return false }
            if liveHold { liveDone.append(done) } else { done() }
            return true
        }
        ctl.askSeams.resolve = { _ in .pinned(.claude("claude-trace-model")) }
        ctl.askSeams.reviewProvider = { [unowned self] system, input, done in reviews.append((system, input, done)) }
        ctl.askSeams.claudeWrite = { [unowned self] request, done in writes.append((request, done)) }
        ctl.askSeams.schedule = { [unowned self] after, fire in clock.schedule(after, fire) }
        ctl.askSeams.now = { [unowned self] in clock.now }
        ctl.askSeams.beginNewTake = { [unowned self] in newTakeStates.append(ctl.traceStateName) }
        ctl.askSeams.cardPanel = card
        ctl.askSeams.micAuthorized = { [unowned self] in micAuthorized }
        ctl.askSeams.voiceStart = { [unowned self] in voiceStarts += 1; return micOK }
        ctl.askSeams.voiceDiscard = { [unowned self] in voiceDiscards += 1 }
        ctl.askSeams.voiceTranscribe = { [unowned self] done in voiceDone.append(done) }
        ctl.askSeams.abPickerShow = { [unowned self] raw, cleaned in abShown.append((raw, cleaned)) }
        ctl.askSeams.capturedTargetPaste = { [unowned self] text, target, settled, completion in
            capturedTargets.append((target.label, text))
            completion(.landed)
            settled()
        }
        ctl.traceSetOneShotLevelPicker(picker)
        ctl.traceSetOneShotClaudeWrite { [unowned self] request, done in writes.append((request, done)) }
        ctl.traceSetOneShotCodexWrite { [unowned self] request, done in writes.append((request, done)) }
        ctl.traceSetOneShotLocalWrite { [unowned self] request, done in writes.append((request, done)) }
        ctl.installHotkeyCallbacks()      // the monitor's callbacks reach this controller, as in production (no tap)
        observer = NotificationCenter.default.addObserver(
            forName: TextTransformRetryCenter.didChange, object: TextTransformRetryCenter.shared, queue: nil) { [weak self] _ in
                self?.retryPosts += 1
            }
    }

    func close() {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        TranscriptionHistory.shared = previousStore
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }

    var hotkey: HotkeyMonitor { ctl.traceHotkey }
    var state: String { ctl.traceStateName }
    var pastes: Int { hook.finals.count }
    var toasts: [String] { hud.log.filter { $0.hasPrefix("toast:") } }

    /// A take that ended and whose transcript has arrived: the real `deliver()` entry point.
    @discardableResult
    func startTake(level: CleanupLevel = .summarize, cleanup: Bool = true, text: String = traceTranscript) -> UUID {
        let id = UUID()
        takeID = id
        ctl.takeLandAtStart = route == .noTarget
        ctl.traceEnterFinishing(cleanup: cleanup, level: level)
        ctl.deliver(text: text, error: nil, generation: ctl.traceGeneration, takeID: id, retentionWasEnabled: false)
        return id
    }
    func answerReview(_ json: String = traceReviewJSON) {
        reviews.last?.done(.text(json))
        traceSettle()
    }
    /// VDASK-7: run Option+P headlessly: a synthetic selection, the frozen route, the real level picker
    /// commit. `noteId` installs the selection's captured landing target (a sticky note) so the landing can
    /// be observed without a field.
    func optionP(_ text: String, level: CleanupLevel = .tighten,
                 resolution: LLMRouteResolution = .pinned(.claude("claude-trace-model")),
                 noteId: String? = nil) {
        if let noteId {
            let target = NotesDictationTarget(noteId: noteId)
            notes.target = target
            ctl.notesDelivery.noteTarget = target
        }
        ctl.traceSetOneShotResolution(resolution)
        ctl.traceSetSelectionCapture { text }
        Settings.promptPrepLevel = level.rawValue
        ctl.traceRunOptionP()
        traceSettle()
        ctl.traceCommitLevelPick()
        traceSettle()
    }
    func key(_ code: Int64, wakeup: Bool = false) -> Bool {
        let taken = hotkey.keyTakenBeforeWakeup(keyCode: code, wakeupDown: wakeup)
        traceSettle()
        return taken
    }
    /// The `/` key through the real monitor routing the tap calls. True means the key was swallowed.
    @discardableResult
    func slash(down: Bool, modifiersClear: Bool = true, autorepeat: Bool = false) -> Bool {
        let taken = hotkey.takeAskVoiceKey(keyCode: HotkeyMonitor.slashKeyCode, down: down, modifiersClear: modifiersClear,
                                           autorepeat: autorepeat)
        traceSettle()
        return taken
    }
    /// Press `/`, hold it for `seconds` of fake time, release.
    func holdSlash(_ seconds: Double) {
        slash(down: true)
        clock.advance(by: seconds); traceSettle()
        slash(down: false)
    }
    /// The transcript for the `n`-th transcription the controller started (default: the latest).
    func answerVoice(_ text: String?, n: Int? = nil) {
        let i = n ?? (voiceDone.count - 1)
        guard voiceDone.indices.contains(i) else { return }
        voiceDone[i](text)
        traceSettle()
    }
    var cardStatus: String? { card.lastStatus }
    func pressDown() { hotkey.fireWakeup(down: true); traceSettle() }
    func release() { hotkey.fireWakeup(down: false); traceSettle() }
    func finishWrite(_ text: String = traceCleaned) {
        writes.last?.done(.ok(text))
        traceSettle()
    }
    func entries(_ id: UUID) -> [TranscriptionHistory.Entry] {
        store.flush()
        return store.all().filter { $0.id == id }
    }
    /// The take reaches its card: a review that returns one question.
    func toCard() {
        startTake()
        answerReview()
    }
    /// A hold on the card: the old take is parked and a new take is recording. Returns the old take's id.
    @discardableResult
    func holdOnCard() -> UUID {
        let old = takeID
        pressDown()
        clock.advance(by: 0.6)
        traceSettle()
        return old
    }
    /// The new take ends after speech: its transcript arrives (a short Cleanup take, one write, one paste).
    func newTakeSpeaks(_ text: String = "A short new take about lunch plans.", writes result: String = traceNewText) {
        startTake(level: .cleanup, text: text)
        finishWrite(result)
    }
    func heldCount() -> Int { ctl.traceHeldCount }
    /// The faked paste's verify and restore end: the oldest open completion runs, then the controller looks again.
    func finishLivePaste() {
        guard !liveDone.isEmpty else { return }
        liveDone.removeFirst()()
        clock.advance(by: 0)
    }
    /// The card is reached, held on, and the old take detached: its write is `writes[0]` (not finished).
    func detachedOne() -> UUID {
        toCard()
        let old = holdOnCard()
        ctl.traceParkedFlow?.parkedRelease()
        return old
    }
}

enum AskBackControllerSelfTest {
    static func run() -> Bool {
        print("--- ask-back controller trace: the real controller and tap routing, fake providers and clock ---")
        tracePasteboardPreflight()
        Settings.registerDefaults()
        let check = SelfTestReporter()
        let savedEnabled = Settings.askBackEnabled
        let savedTier = Settings.askBackTier
        let savedTailCheck = Settings.tailCheckEnabled
        let savedPrepLevel = Settings.promptPrepLevel
        Settings.askBackEnabled = true
        Settings.askBackTier = .careful
        Settings.tailCheckEnabled = true
        defer {
            Settings.askBackEnabled = savedEnabled
            Settings.askBackTier = savedTier
            Settings.tailCheckEnabled = savedTailCheck
            Settings.promptPrepLevel = savedPrepLevel
            Settings.isDictationActive = false
        }

        // ---------------------------------------------------------------- a full take: review, card, answer, write, paste
        do {
            let rig = TraceRig(); defer { rig.close() }
            check("trace: before any take nothing is busy and no key is taken",
                  !rig.ctl.oneShotBusy && !rig.hotkey.askCardActive && !rig.hotkey.askReviewActive)
            let id = rig.startTake()
            check("trace: a 50-word Summarize take with ask-back on enters reviewing with the reading cue and one review call",
                  rig.state == "reviewing" && rig.reviews.count == 1 && rig.writes.isEmpty
                    && rig.hud.log.contains("update:" + AskCardText.readingCue) && rig.hotkey.askReviewActive
                    && rig.ctl.traceAskFlow?.phase == .reviewing)
            check("trace: while reviewing a one-shot command counts as busy (S7)", rig.ctl.oneShotBusy)
            check("trace: while reviewing Return, Enter and the arrows are not swallowed",
                  !rig.hotkey.takeAskBackKey(keyCode: TKey.ret, wakeupDown: false)
                    && !rig.hotkey.takeAskBackKey(keyCode: TKey.enter, wakeupDown: false)
                    && !rig.hotkey.takeAskBackKey(keyCode: TKey.up, wakeupDown: false)
                    && !rig.hotkey.takeAskBackKey(keyCode: TKey.down, wakeupDown: false))
            rig.answerReview()
            check("trace: a review with a question opens the card: state asking, card flag up, one card, no write yet",
                  rig.state == "asking" && rig.hotkey.askCardActive && !rig.hotkey.askReviewActive
                    && rig.card.shown.count == 1 && rig.writes.isEmpty && rig.hud.log.last != "thinking:on")
            check("trace: while a card is up a one-shot command counts as busy (S7)", rig.ctl.oneShotBusy)
            check("trace: the card swallows Return, up, down and Esc but not left or right",
                  rig.hotkey.takeAskBackKey(keyCode: TKey.down, wakeupDown: false)
                    && rig.hotkey.takeAskBackKey(keyCode: TKey.up, wakeupDown: false)
                    && !rig.hotkey.takeAskBackKey(keyCode: TKey.left, wakeupDown: false)
                    && !rig.hotkey.takeAskBackKey(keyCode: TKey.right, wakeupDown: false))
            traceSettle()
            check("trace: the pending History entry is already on disk with status asking and an empty text",
                  rig.entries(id).count == 1 && rig.entries(id)[0].status == "asking" && rig.entries(id)[0].text == "")
            check("trace: Return on the card is swallowed and starts the write",
                  rig.key(TKey.ret) && rig.writes.count == 1 && rig.state == "writing")
            check("trace: the write call carries the answers block with the picked option",
                  rig.writes.first?.request.systemPrompt.contains("1. Q: Which day?\n   A: Friday") == true
                    && rig.writes.first?.request.systemPrompt.contains(AskBackAnswersBlock.header) == true)
            check("trace: once the write runs both key flags are down",
                  !rig.hotkey.askCardActive && !rig.hotkey.askReviewActive)
            check("trace: while writing plain Esc is not swallowed in any app (the review flag is cleared)",
                  !rig.key(TKey.esc) && !rig.hotkey.takeAskBackKey(keyCode: TKey.esc, wakeupDown: false))
            check("trace: while writing Return and the arrows are not swallowed",
                  !rig.key(TKey.ret) && !rig.key(TKey.up) && !rig.key(TKey.down))
            check("trace: nothing is pasted before the write returns", rig.pastes == 0)
            rig.finishWrite()
            check("trace: the take's one write pastes once and the controller ends idle",
                  rig.pastes == 1 && rig.hook.finals == [traceCleaned] && rig.state == "idle" && !rig.ctl.oneShotBusy)
            check("trace: the flow saw its own write finish (phase finished)", rig.ctl.traceAskFlow?.phase == .finished)
            let entries = rig.entries(id)
            check("trace: History has exactly one entry for the take, with the answer, the status done and the pasted text",
                  entries.count == 1 && entries[0].status == "done" && entries[0].text == traceCleaned
                    && entries[0].askBack?.questions.first?.answer == "Friday" && entries[0].askBack?.questions.first?.how == "arrows"
                    && entries[0].raw?.isEmpty == false)
            rig.writes.last?.done(.ok("a repeated result")); traceSettle()
            check("trace: a repeated write result pastes nothing more", rig.pastes == 1)
        }

        // ---------------------------------------------------------------- wakeup+Esc during a review
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            check("trace: wakeup+Esc during the review is swallowed and cancels the take (state idle, flow cancelled)",
                  rig.key(TKey.esc, wakeup: true) && rig.state == "idle" && rig.ctl.traceAskFlow?.phase == .cancelled
                    && !rig.hotkey.askReviewActive)
            rig.answerReview()
            check("trace: a late review answer after the cancel opens no card and starts no write",
                  rig.card.shown.isEmpty && !rig.hotkey.askCardActive && rig.state == "idle" && rig.writes.isEmpty && rig.pastes == 0)
        }

        // ---------------------------------------------------------------- wakeup+Esc during the write
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            let hid = rig.takeID
            _ = rig.key(TKey.ret)
            check("trace: wakeup+Esc during the write cancels the take",
                  rig.key(TKey.esc, wakeup: true) && rig.state == "idle" && rig.ctl.traceAskFlow?.phase == .cancelled)
            rig.finishWrite()
            check("trace: the late write after the cancel pastes nothing", rig.pastes == 0 && rig.state == "idle")
            check("trace: the cancelled ask-back take keeps one History entry marked canceled",
                  rig.entries(hid).count == 1 && rig.entries(hid)[0].status == "canceled")
        }

        // ---------------------------------------------------------------- plain Esc during the review
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            check("trace: plain Esc during the review is swallowed and skips to the write",
                  rig.key(TKey.esc) && rig.writes.count == 1 && rig.state == "writing")
            check("trace: the skipped review writes with no answers block",
                  rig.writes.first?.request.systemPrompt.contains("already answered") == false)
            check("trace: the reading cue goes off when the review is skipped", rig.hud.log.contains("thinking:off"))
            rig.answerReview()
            check("trace: the late review answer after the skip opens no card and starts no second write",
                  rig.card.shown.isEmpty && rig.writes.count == 1 && !rig.hotkey.askCardActive)
            rig.finishWrite()
            check("trace: the skipped take still pastes once", rig.pastes == 1 && rig.state == "idle")
        }

        // ---------------------------------------------------------------- no card up: nothing taken, normal take path
        do {
            let idle = HotkeyMonitor()
            let all: [Int64] = [TKey.esc, TKey.ret, TKey.enter, TKey.up, TKey.down, TKey.left, TKey.right]
            check("trace: with no card, no review and no take no key is swallowed",
                  all.allSatisfy { code in [false, true].allSatisfy { !idle.keyTakenBeforeWakeup(keyCode: code, wakeupDown: $0) } })
            idle.takeActive = true
            check("trace: during a normal take Esc, Return and the arrows still pass through",
                  all.allSatisfy { !idle.keyTakenBeforeWakeup(keyCode: $0, wakeupDown: false) })
            check("trace: during a normal take wakeup+Esc is still taken to cancel it",
                  idle.keyTakenBeforeWakeup(keyCode: TKey.esc, wakeupDown: true))
            traceSettle()

            var downs = 0, ups = 0, cardDowns = 0, cardUps = 0
            let m = HotkeyMonitor()
            m.onRightOptionDown = { downs += 1 }
            m.onRightOptionUp = { ups += 1 }
            m.onAskCardOptionDown = { cardDowns += 1 }
            m.onAskCardOptionUp = { cardUps += 1 }
            m.takeActive = true
            m.fireWakeup(down: true); m.fireWakeup(down: false); traceSettle()
            check("trace (routing only, separate monitor): with no card up a press and release go to the take, never the card",
                  downs == 1 && ups == 1 && cardDowns == 0 && cardUps == 0)
            m.askCardActive = true
            m.fireWakeup(down: true); m.fireWakeup(down: false); traceSettle()
            check("trace: with a card up the press and release go to the card, not the take",
                  downs == 1 && ups == 1 && cardDowns == 1 && cardUps == 1)
            m.askCardActive = false
            m.askReviewActive = true
            m.fireWakeup(down: true); m.fireWakeup(down: false); traceSettle()
            check("trace: while only a review runs the press and release still belong to the take",
                  downs == 2 && ups == 2 && cardDowns == 1 && cardUps == 1)

            // The same on the rig's own controller (callbacks installed): the press starts a take, the release ends it.
            let rig = TraceRig(); defer { rig.close() }
            rig.pressDown()
            check("trace: with no card up a right-Option press starts a normal take on the controller: recording, takeActive, one start, no card",
                  rig.state == "recording" && rig.hotkey.takeActive && rig.newTakeStates == ["idle"] && rig.card.shown.isEmpty
                    && rig.ctl.traceAskFlow == nil)
            check("trace: during that take plain Esc, Return and the arrows pass through to the app",
                  all.allSatisfy { !rig.key($0) } && rig.state == "recording")
            rig.release()
            check("trace: the release ends that take through the controller (nothing heard here: no audio): idle, takeActive off",
                  rig.state == "idle" && !rig.hotkey.takeActive && rig.toasts.contains("toast:Nothing heard") && rig.card.shown.isEmpty)
            rig.pressDown()
            check("trace: a second press starts a second take", rig.state == "recording" && rig.newTakeStates.count == 2)
            check("trace: wakeup+Esc during a normal take is swallowed and cancels it through the controller",
                  rig.key(TKey.esc, wakeup: true) && rig.state == "idle" && !rig.hotkey.takeActive)
        }

        // ---------------------------------------------------------------- VDONEKEY: real key events, the configured wakeup only
        do {
            // Through the tap's own handler: the wakeup goes down (flagsChanged or keyDown), then Esc is tapped.
            func flags(_ rig: TraceRig, _ raw: UInt64) {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
                e.flags = CGEventFlags(rawValue: raw)
                _ = rig.hotkey.selfTestHandle(type: .flagsChanged, event: e)
                traceSettle()
            }
            func send(_ rig: TraceRig, _ code: CGKeyCode, _ raw: UInt64 = 0) -> Bool {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
                e.flags = CGEventFlags(rawValue: raw)
                let taken = rig.hotkey.selfTestHandle(type: .keyDown, event: e) == nil
                traceSettle()
                return taken
            }
            let rightOption = CGEventFlags.maskAlternate.rawValue | 0x40
            let wakeups: [(String, KeySpec)] = [
                ("right Option", HotkeyMap.defaultWakeup),
                ("right Command", .modifier(mask: 0x10, label: "right \u{2318}")),
                ("a regular key", .regular(keyCode: 42, label: "W")),
            ]
            for (name, wakeup) in wakeups {
                let rig = TraceRig(); defer { rig.close() }
                rig.hotkey.map = HotkeyMap.defaults()
                rig.hotkey.map.wakeup = wakeup
                rig.toCard()
                var held: UInt64 = 0
                if wakeup.isModifier {
                    held = wakeup.code == 0x40 ? rightOption : CGEventFlags.maskCommand.rawValue | 0x10
                    flags(rig, held)
                } else {
                    _ = send(rig, CGKeyCode(wakeup.code))
                }
                let taken = send(rig, CGKeyCode(TKey.esc), held)
                rig.clock.advance(by: 1.0); traceSettle()
                check("onekey: on a card \(name) + Esc is agent-decides: no new take, one write with no answer",
                      taken && rig.newTakeStates.isEmpty && rig.writes.count == 1 && rig.state == "writing"
                        && rig.writes.first?.request.systemPrompt.contains(AskBackAnswersBlock.noAnswer) == true)
                check("onekey: the card footer was given the \(name) label", rig.card.shown.last?.wakeupLabel == wakeup.label)
            }
            let rig = TraceRig(); defer { rig.close() }
            rig.hotkey.map = HotkeyMap.defaults()
            rig.startTake()
            flags(rig, CGEventFlags.maskAlternate.rawValue | 0x20)
            let left = CGEventFlags.maskAlternate.rawValue | 0x20
            check("onekey: left Option + Esc during a review passes through: no skip, no cancel",
                  !send(rig, CGKeyCode(TKey.esc), left) && rig.state == "reviewing" && rig.writes.isEmpty)
            rig.answerReview()
            check("onekey: left Option + Esc on a card passes through and the card stays up",
                  !send(rig, CGKeyCode(TKey.esc), left) && rig.state == "asking" && rig.writes.isEmpty)
            check("onekey: Return still answers that card", send(rig, CGKeyCode(TKey.ret)) && rig.state == "writing")
            check("onekey: left Option + Esc during the write passes through and cancels nothing",
                  !send(rig, CGKeyCode(TKey.esc), left) && rig.state == "writing")
        }

        // ---------------------------------------------------------------- ask-back off, Cleanup mode, short take: the old path
        do {
            Settings.askBackEnabled = false
            let off = TraceRig(); defer { off.close() }
            let id = off.startTake()
            check("trace: with ask-back off the take starts its write at once: no review, no flow, no new state",
                  off.reviews.isEmpty && off.writes.count == 1 && off.ctl.traceAskFlow == nil
                    && off.state == "finishing" && !off.hotkey.askReviewActive)
            check("trace: with ask-back off the write has no answers block",
                  off.writes.first?.request.systemPrompt.contains("already answered") == false)
            check("trace control: a normal take's write supersedes the retry (the retry observer sees it)", off.retryPosts >= 1)
            off.finishWrite()
            let e = off.entries(id)
            check("trace: with ask-back off the take pastes once and its History entry has no ask-back record",
                  off.pastes == 1 && off.state == "idle" && e.count == 1 && e[0].askBack == nil && e[0].status == nil
                    && e[0].text == traceCleaned)
            Settings.askBackEnabled = true

            let cleanup = TraceRig(); defer { cleanup.close() }
            cleanup.startTake(level: .cleanup)
            check("trace: Cleanup mode never reviews, with ask-back on",
                  cleanup.reviews.isEmpty && cleanup.writes.count == 1 && cleanup.ctl.traceAskFlow == nil && cleanup.state == "finishing")
            cleanup.finishWrite()
            check("trace: Cleanup mode pastes once", cleanup.pastes == 1 && cleanup.state == "idle")

            let short = TraceRig(); defer { short.close() }
            short.startTake(text: "We should ship on Friday. Actually ship on Monday instead of that day.")
            check("trace: a take under 50 words never reviews", short.reviews.isEmpty && short.writes.count == 1 && short.ctl.traceAskFlow == nil)
            short.finishWrite()
            check("trace: a take under 50 words pastes once", short.pastes == 1)
        }

        // ---------------------------------------------------------------- the A/B picker is unchanged
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            _ = rig.key(TKey.ret)
            rig.finishWrite(String(repeating: "padding words that make the cleaned text far longer than the transcript. ", count: 20))
            check("trace: a suspect result after an ask flow still opens the A/B picker and pastes nothing",
                  rig.abShown.count == 1 && rig.hotkey.abPickerActive && rig.pastes == 0 && rig.ctl.oneShotBusy
                    && rig.ctl.traceAskFlow?.phase == .finished && !rig.hotkey.askCardActive)
            rig.hotkey.abPickerActive = false
            Settings.isDictationActive = false

            let plain = TraceRig(); defer { plain.close() }
            Settings.askBackEnabled = false
            plain.startTake()
            plain.finishWrite(String(repeating: "padding words that make the cleaned text far longer than the transcript. ", count: 20))
            check("trace: a suspect result with ask-back off opens the A/B picker as before",
                  plain.abShown.count == 1 && plain.hotkey.abPickerActive && plain.pastes == 0)
            plain.hotkey.abPickerActive = false
            Settings.askBackEnabled = true
            Settings.isDictationActive = false
        }

        // ---------------------------------------------------------------- S2: wakeup + Esc on a card
        do {
            // Esc at 200 ms: before the hold mark. Agent decides, no new take, the normal write and paste.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            rig.pressDown()
            rig.clock.advance(by: 0.2)
            let taken = rig.key(TKey.esc, wakeup: true)
            rig.clock.advance(by: 1.0)
            check("trace S2: Esc at 200 ms under the press is agent-decides: no new take, one write with no answer",
                  taken && rig.newTakeStates.isEmpty && rig.writes.count == 1 && rig.state == "writing"
                    && rig.writes[0].request.systemPrompt.contains(AskBackAnswersBlock.noAnswer))
            rig.release()
            rig.finishWrite()
            check("trace S2: after that chord the old take pastes once", rig.pastes == 1 && rig.state == "idle")
        }
        do {
            // Esc at 600 ms: the hold fired at 300 ms. The new take started but the old one waits; Esc resumes it.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            let id = rig.takeID
            let gen = rig.ctl.traceGeneration
            rig.pressDown()
            rig.clock.advance(by: 0.6)
            traceSettle()
            check("trace S2: the hold closes the card and starts a new take on an idle controller",
                  rig.newTakeStates == ["idle"] && rig.state == "recording" && !rig.hotkey.askCardActive && rig.hotkey.takeActive)
            check("trace S2: the old take waits: no write, no detached job, flow parked",
                  rig.writes.isEmpty && rig.ctl.traceParkedFlow?.phase == .parked && rig.ctl.traceAskFlow == nil)
            let before = rig.hud.log.count
            let taken = rig.key(TKey.esc, wakeup: true)
            check("trace S2: Esc under the same press discards the new take silently and the old take goes on as agent-decides",
                  taken && rig.state == "writing" && rig.writes.count == 1 && rig.ctl.traceParkedFlow == nil
                    && rig.writes[0].request.systemPrompt.contains(AskBackAnswersBlock.noAnswer)
                    && rig.ctl.traceAskFlow?.phase == .writing)
            check("trace S2: that discard shows no toast and does not bump the take generation",
                  !rig.hud.log[before...].contains { $0.hasPrefix("toast:") } && rig.ctl.traceGeneration == gen)
            rig.release()
            rig.finishWrite()
            let e = rig.entries(id)
            check("trace S2: the old take then pastes once with its normal write and has one History entry, status done",
                  rig.pastes == 1 && rig.writes.count == 1 && rig.state == "idle" && e.count == 1 && e[0].status == "done"
                    && rig.store.all().count == 1)
        }
        do {
            // Hold then release with no Esc: the old take detaches, the new take is kept and ends normally.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            let id = rig.takeID
            rig.pressDown()
            rig.clock.advance(by: 0.6)
            traceSettle()
            check("trace S2: the new take is still recording and no detached result has been pasted",
                  rig.state == "recording" && rig.pastes == 0 && rig.heldCount() == 0)
            rig.release()
            check("trace S2: release with no Esc detaches the old take: one detached write, with agent-decides for the open question",
                  rig.writes.count == 1 && rig.writes[0].request.systemPrompt.contains(AskBackAnswersBlock.noAnswer)
                    && rig.ctl.traceParkedFlow == nil)
            check("trace S2: the new take is kept: it ran its own normal release (Nothing heard), not a cancel",
                  rig.newTakeStates == ["idle"] && rig.state == "idle" && rig.toasts == ["toast:Nothing heard"])
            check("trace S2: the nothing-heard take ended with the detached result still held and nothing pasted",
                  rig.pastes == 0 && rig.heldCount() == 1)
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            let e = rig.entries(id)
            print("DIAG-R1 pastes=\(rig.pastes) held=\(rig.heldCount()) state=\(rig.state) flowPhase=\(String(describing: rig.ctl.traceAskFlow?.phase)) deliveriesOpen=\(rig.ctl.traceDeliveriesOpen) historyCount=\(e.count) historyStatus=\(e.first?.status ?? "nil")")
            check("trace S2: the detached result is one History update, status done, and pastes at once while idle",
                  e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned && rig.pastes == 1 && rig.heldCount() == 0)
            check("trace: the detached write never supersedes or touches the retry (arming inert)", rig.retryPosts == 0)
            rig.clock.advance(by: 1.0)
            let after = rig.entries(id)
            check("trace S2: after the new take ended (nothing heard) the held result pastes once, History still one entry, done",
                  rig.pastes == 1 && rig.hook.finals == [traceCleaned] && rig.heldCount() == 0 && after.count == 1
                    && after[0].status == "done" && after[0].text == traceCleaned)
        }

        // ---------------------------------------------------------------- a detached old take leaves the new take alone
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            let id = rig.takeID
            rig.pressDown()
            rig.clock.advance(by: 0.6)
            traceSettle()
            let stateBefore = rig.state
            let hudBefore = rig.hud.log.count
            let gen = rig.ctl.traceGeneration
            let targetBefore = rig.ctl.authoritativeForeignTargetForGesture()?.label
            let anchor = rig.ctl.traceAskAnchor
            rig.ctl.traceParkedFlow?.parkedRelease()          // the old take detaches; the new take keeps recording
            let wrote = rig.writes.count
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            check("trace: the detached job ran exactly one write", wrote == 1 && rig.writes.count == 1)
            check("trace: the detached job leaves the new take's state untouched (still recording, takeActive)",
                  stateBefore == "recording" && rig.state == "recording" && rig.hotkey.takeActive)
            check("trace: the detached job writes nothing to the HUD (no text, spinner, toast or hide)", rig.hud.log.count == hudBefore)
            check("trace: the detached job leaves the paste target, anchor and generation untouched",
                  rig.ctl.authoritativeForeignTargetForGesture()?.label == targetBefore && rig.ctl.traceAskAnchor == anchor
                    && rig.ctl.traceGeneration == gen)
            check("trace: the detached job leaves the new take's retry untouched and pastes nothing",
                  rig.retryPosts == 0 && rig.pastes == 0)
            check("trace: the detached job's History update is by the old take's id", rig.entries(id).first?.status == "done")
            check("trace: the held result still waits while the new take is live", rig.heldCount() == 1 && rig.pastes == 0)
            rig.release()                      // the new take ends (nothing heard); the old take was detached already
            rig.clock.advance(by: 1.0)
            check("trace: once the new take has ended the held result pastes", rig.pastes == 1 && rig.hook.finals == [traceCleaned])
            Settings.isDictationActive = false
        }

        // ---------------------------------------------------------------- an earlier take pastes afterwards (held results)
        do {
            // Ready before the new take finishes: pastes once, right after the new take's own paste, never before it.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            let old = rig.holdOnCard()
            rig.ctl.traceParkedFlow?.parkedRelease()            // the old take detaches: one detached write
            let hudBefore = rig.hud.log.count
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            let e = rig.entries(old)
            check("held: the detached result is written to History at once, before any paste (status done, its text)",
                  e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned && rig.pastes == 0)
            check("held: while the new take is live the held result changes nothing of it: state, HUD, target, retry",
                  rig.state == "recording" && rig.hotkey.takeActive && rig.hud.log.count == hudBefore
                    && rig.retryPosts == 0 && rig.ctl.authoritativeForeignTargetForGesture() == nil && rig.heldCount() == 1)
            rig.newTakeSpeaks()
            check("held: the new take pastes first, and only its own text",
                  rig.pastes == 1 && rig.hook.finals == [traceNewText] && rig.heldCount() == 1)
            check("held: the held result does not paste inside the call that ended the new take (it waits a turn)",
                  rig.hook.finals == [traceNewText])
            rig.clock.advance(by: 0)
            check("held: then it pastes once, after the new take's paste, through the normal delivery (a route that really pastes)",
                  rig.hook.finals == [traceNewText, traceCleaned] && rig.liveAttempts == [traceNewText, traceCleaned]
                    && rig.heldCount() == 0 && rig.state == "idle")
            rig.clock.advance(by: 5)
            let again = rig.entries(old)
            check("held: nothing pastes twice and the History entry is still one, done, with the landed text",
                  rig.pastes == 2 && again.count == 1 && again[0].status == "done" && again[0].text == traceCleaned
                    && again[0].askBack?.questions.first?.how == "new take")
        }
        do {
            // The result arrives after the new take finished and nothing is busy: it pastes on arrival.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            rig.holdOnCard()
            rig.ctl.traceParkedFlow?.parkedRelease()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 2)
            check("held: a result not ready when the new take finished has not pasted and is still waiting",
                  rig.hook.finals == [traceNewText] && rig.heldCount() == 1)
            rig.writes.first?.done(.ok(traceCleaned)); traceSettle()
            check("held: it pastes when it arrives, nothing being busy", rig.hook.finals == [traceNewText, traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // A third take is recording when it arrives: it waits for that take too.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            rig.holdOnCard()
            rig.ctl.traceParkedFlow?.parkedRelease()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 2)
            rig.pressDown()                                    // a third take starts recording
            rig.writes.first?.done(.ok(traceCleaned)); traceSettle()
            check("held: a result arriving while a third take is recording waits",
                  rig.state == "recording" && rig.hook.finals == [traceNewText] && rig.heldCount() == 1)
            rig.release()                                      // the third take ends (nothing heard)
            rig.clock.advance(by: 1)
            check("held: it pastes after that third take finishes", rig.hook.finals == [traceNewText, traceCleaned] && rig.state == "idle")
        }
        do {
            // A take that starts inside the settle window after the new take's paste keeps the held result waiting.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            rig.holdOnCard()
            rig.ctl.traceParkedFlow?.parkedRelease()
            rig.writes.first?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            rig.pressDown()                                    // a take starts before the held result's turn comes
            rig.clock.advance(by: 3)
            check("held: a take started before the held result's turn keeps it waiting",
                  rig.state == "recording" && rig.hook.finals == [traceNewText] && rig.heldCount() == 1)
            rig.release()
            rig.clock.advance(by: 1)
            check("held: and it pastes after that take", rig.hook.finals == [traceNewText, traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // The new take ends with nothing heard (hold then release): the held result still pastes.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            let diagR2ID = rig.takeID
            rig.holdOnCard()
            check("held: the nothing-heard new take is still recording and no detached result has been pasted",
                  rig.state == "recording" && rig.pastes == 0 && rig.heldCount() == 0)
            rig.release()                                      // detaches the old take; the new take heard nothing
            check("held: the nothing-heard take ended with the detached result still held and nothing pasted",
                  rig.pastes == 0 && rig.state == "idle" && rig.heldCount() == 1)
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            let diagR2 = rig.entries(diagR2ID)
            print("DIAG-R2 pastes=\(rig.pastes) held=\(rig.heldCount()) state=\(rig.state) flowPhase=\(String(describing: rig.ctl.traceAskFlow?.phase)) deliveriesOpen=\(rig.ctl.traceDeliveriesOpen) historyCount=\(diagR2.count) historyStatus=\(diagR2.first?.status ?? "nil")")
            check("held: a new take that heard nothing does not drop the held result, which pastes at once while idle",
                  rig.pastes == 1 && rig.state == "idle" && rig.heldCount() == 0)
            rig.clock.advance(by: 1)
            check("held: it pastes after the nothing-heard take", rig.hook.finals == [traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // The take it waits behind is cancelled: the held result still pastes.
            let rig = TraceRig(); defer { rig.close() }
            rig.toCard()
            rig.holdOnCard()
            rig.release()
            rig.clock.advance(by: 1)
            rig.pressDown()                                    // another take starts recording
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            check("held: the result waits behind a take that is recording", rig.state == "recording" && rig.pastes == 0 && rig.heldCount() == 1)
            check("held: wakeup+Esc cancels that take", rig.key(TKey.esc, wakeup: true) && rig.state == "idle")
            rig.clock.advance(by: 1)
            check("held: the held result still pastes after the cancel", rig.hook.finals == [traceCleaned] && rig.heldCount() == 0)
        }
        // Two held results (the old take, then a second old take that was started on the first's new take).
        func twoDetached(_ rig: TraceRig) -> (UUID, UUID) {
            rig.toCard()
            let first = rig.holdOnCard()
            rig.ctl.traceParkedFlow?.parkedRelease()           // the first old take detaches: writes[0]
            rig.startTake()                                    // the new take is a long take of its own and reaches a card
            rig.answerReview()
            let second = rig.holdOnCard()
            rig.ctl.traceParkedFlow?.parkedRelease()           // the second old take detaches: writes[1]
            return (first, second)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            let (first, second) = twoDetached(rig)
            check("held: two takes were detached, each with its own write", rig.writes.count == 2 && first != second)
            rig.writes[1].done(.ok("Held two.")); traceSettle()
            rig.writes[0].done(.ok("Held one.")); traceSettle()
            check("held: both results are written to History before either pastes",
                  rig.pastes == 0 && rig.entries(first).first?.text == "Held one." && rig.entries(second).first?.text == "Held two."
                    && rig.heldCount() == 2)
            var firstHeldCompletes: (() -> Void)?
            rig.hook.onCall = { n in if n == 2 { firstHeldCompletes = rig.ctl.traceBeginDelivery() } }   // its paste is still verifying
            rig.newTakeSpeaks()
            check("held: the last take pastes first", rig.hook.finals == [traceNewText])
            rig.clock.advance(by: 1)
            check("held: then the earlier detached result, alone", rig.hook.finals == [traceNewText, "Held one."] && rig.heldCount() == 1)
            rig.clock.advance(by: 5)
            check("held: the second held result waits for the first one's delivery to complete, however long that takes",
                  rig.hook.finals == [traceNewText, "Held one."] && rig.heldCount() == 1)
            firstHeldCompletes?()
            rig.clock.advance(by: 0)
            check("held: then the later one, in order", rig.hook.finals == [traceNewText, "Held one.", "Held two."] && rig.heldCount() == 0)
            rig.clock.advance(by: 5)
            check("held: two held results paste one each, no doubles", rig.pastes == 3 && rig.entries(first).count == 1 && rig.entries(second).count == 1)
        }
        do {
            // The first detached write fails: nothing pastes for it, History says write failed, the line moves on.
            let rig = TraceRig(); defer { rig.close() }
            let (first, second) = twoDetached(rig)
            rig.writes[0].done(.timedOut); traceSettle()
            rig.writes[1].done(.ok("Held two.")); traceSettle()
            check("held: a failed detached write says write failed in History and waits for nothing",
                  rig.entries(first).first?.status == "write failed" && rig.heldCount() == 1 && rig.pastes == 0)
            rig.newTakeSpeaks()
            rig.clock.advance(by: 2)
            check("held: the failed result pastes nothing and the next result pastes in its turn",
                  rig.hook.finals == [traceNewText, "Held two."] && rig.heldCount() == 0
                    && rig.entries(second).first?.status == "done")
        }
        // ---------------------------------------------------------------- round 3: a held result waits for the delivery in front
        do {
            // M1: the new take has finished but its own paste check and clipboard restore have not.
            let rig = TraceRig(); defer { rig.close() }
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            let inFront = rig.ctl.traceBeginDelivery()          // the new take's paste: verify and restore still pending
            rig.newTakeSpeaks()
            rig.clock.advance(by: 5)
            check("M1: the new take has finished, but its delivery has not completed: the held result does not paste, however long that takes",
                  rig.state == "idle" && rig.hook.finals == [traceNewText] && rig.heldCount() == 1)
            inFront()
            check("M1: completing the delivery does not paste inside its own call", rig.hook.finals == [traceNewText])
            rig.clock.advance(by: 0)
            check("M1: when the delivery in front completes the held result pastes once, after it",
                  rig.hook.finals == [traceNewText, traceCleaned] && rig.heldCount() == 0 && rig.ctl.traceDeliveriesOpen == 0)
        }
        do {
            // A delivery that never opened (nothing heard) releases the held result at once (a turn later), no settle.
            let rig = TraceRig(); defer { rig.close() }
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.release()
            rig.clock.advance(by: 0)
            check("M1: with no delivery in front and no take live the held result pastes without a fixed wait",
                  rig.hook.finals == [traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // The delivery in front parked its text on the clipboard for a manual Cmd+V: no paste, History kept, line moves on.
            let rig = TraceRig(); defer { rig.close() }
            let first = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            rig.ctl.traceParkPaste()
            rig.clock.advance(by: 5)
            let e = rig.entries(first)
            check("M1 park: a parked delivery in front means the held result does not paste",
                  rig.hook.finals == [traceNewText] && rig.pasteboard.string(forType: .string) != traceCleaned)
            check("M1 park: the held result stays in History (done, its text) and the queue has moved on",
                  e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned && rig.heldCount() == 0)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            rig.ctl.traceParkPaste()
            rig.pasteboard.clearContents()                       // the user copied something since: nothing is parked any more
            rig.clock.advance(by: 5)
            print("DIAG-R3 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceCleaned)")
            check("M1 park: once the pasteboard has changed since the park the held result pastes as usual",
                  rig.hook.finals == [traceNewText, traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // Two held results behind a parked delivery: both stay History only, in order, and the line ends empty.
            let rig = TraceRig(); defer { rig.close() }
            let (first, second) = twoDetached(rig)
            rig.writes[0].done(.ok("Held one.")); traceSettle()
            rig.writes[1].done(.ok("Held two.")); traceSettle()
            rig.newTakeSpeaks()
            rig.ctl.traceParkPaste()
            rig.clock.advance(by: 5)
            check("M1 park: every held result behind a parked delivery stays History only and the queue is empty",
                  rig.hook.finals == [traceNewText] && rig.heldCount() == 0
                    && rig.entries(first).first?.text == "Held one." && rig.entries(second).first?.text == "Held two.")
        }
        // ---------------------------------------------------------------- round 4: the delivery's own outcome and the live route
        do {
            // Live route: the held paste waits for the new take's paste to complete, however long (rig-controlled completion).
            let rig = TraceRig(); defer { rig.close() }
            rig.liveHold = true
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 30)
            check("live: the new take pasted through the faked paste and its completion is still pending",
                  rig.liveAttempts == [traceNewText] && rig.liveDone.count == 1 && rig.ctl.traceDeliveriesOpen == 1)
            check("live: the held result does not paste while the new take's paste has not completed",
                  rig.hook.finals == [traceNewText] && rig.heldCount() == 1)
            rig.finishLivePaste()
            check("live: when the paste completes the held result pastes once, after it, and is itself a delivery in front",
                  rig.liveAttempts == [traceNewText, traceCleaned] && rig.heldCount() == 0 && rig.ctl.traceDeliveriesOpen == 1)
            rig.finishLivePaste()
            check("live: and that delivery closes when its own paste completes", rig.ctl.traceDeliveriesOpen == 0 && rig.hook.finals == [traceNewText, traceCleaned])
        }
        do {
            // Live route, focus left the field: the click-away park. The delivery closes at once (the park's settled()),
            // the new take's text waits on the clipboard, and the held result stays in History only.
            let rig = TraceRig(); defer { rig.close() }
            let old = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.liveCanPaste = false
            rig.newTakeSpeaks()
            print("DIAG-R4 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceNewText)")
            check("live park: the click-away park leaves the new take's text on the clipboard and closes its delivery",
                  rig.pasteboard.string(forType: .string) == traceNewText && rig.ctl.traceDeliveriesOpen == 0)
            rig.clock.advance(by: 5)
            let e = rig.entries(old)
            print("DIAG-R5 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceNewText)")
            check("live park: the held result is not pasted, the clipboard still holds the new take's text, the queue has moved on",
                  rig.liveAttempts == [traceNewText] && rig.pasteboard.string(forType: .string) == traceNewText && rig.heldCount() == 0)
            check("live park: the held result stays in History (done, its text)", e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned)
        }
        do {
            // M1: the new take left its text on the clipboard for a manual Cmd+V (the locked landing with no field).
            let rig = TraceRig(); defer { rig.close() }
            rig.route = .noTarget
            let old = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            print("DIAG-R6 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceNewText)")
            check("M1 clipboard-only: the new take's text is on the clipboard for a manual paste",
                  rig.pasteboard.string(forType: .string) == traceNewText && rig.toasts.contains { $0.contains("Put on your clipboard") })
            rig.clock.advance(by: 5)
            let e = rig.entries(old)
            print("DIAG-R7 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceNewText)")
            check("M1 clipboard-only: after the held turn the clipboard still holds the new take's text and the held result is History only",
                  rig.pasteboard.string(forType: .string) == traceNewText && rig.hook.finals == [traceNewText] && rig.heldCount() == 0
                    && e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned)
        }
        do {
            // Control: the user copied something since the clipboard-only delivery closed, so the held result delivers as normal.
            let rig = TraceRig(); defer { rig.close() }
            rig.route = .noTarget
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            rig.pasteboard.clearContents()
            rig.pasteboard.setString("something Ben copied", forType: .string)
            rig.clock.advance(by: 5)
            print("DIAG-R8 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceCleaned)")
            check("M1 clipboard-only control: the pasteboard changed first, so the held result is delivered (to the clipboard, same route)",
                  rig.hook.finals == [traceNewText, traceCleaned] && rig.pasteboard.string(forType: .string) == traceCleaned && rig.heldCount() == 0)
        }
        do {
            // Two held results behind a clipboard-only delivery: both stay History only, in order.
            let rig = TraceRig(); defer { rig.close() }
            rig.route = .noTarget
            let (first, second) = twoDetached(rig)
            rig.writes[0].done(.ok("Held one.")); traceSettle()
            rig.writes[1].done(.ok("Held two.")); traceSettle()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 5)
            print("DIAG-R9 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=\(traceNewText)")
            check("M1 clipboard-only: every held result behind it is History only and the clipboard holds the new take's text",
                  rig.hook.finals == [traceNewText] && rig.heldCount() == 0 && rig.pasteboard.string(forType: .string) == traceNewText
                    && rig.entries(first).first?.text == "Held one." && rig.entries(second).first?.text == "Held two.")
        }
        do {
            // A delivery that really pasted leaves nothing on the clipboard: the next held result is not held back by an
            // earlier clipboard-only delivery (the record is replaced by every delivery).
            let rig = TraceRig(); defer { rig.close() }
            rig.route = .noTarget
            rig.startTake(level: .cleanup, text: "A short earlier take."); rig.finishWrite("Earlier text.")
            rig.route = .live
            let (_, _) = twoDetached(rig)
            rig.writes[1].done(.ok("Held one.")); traceSettle()     // writes[0] was the earlier take's own write
            rig.writes[2].done(.ok("Held two.")); traceSettle()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 5)
            check("M1 clipboard-only: a clipboard-only delivery two takes back does not hold the held results back",
                  rig.hook.finals == ["Earlier text.", traceNewText, "Held one.", "Held two."])
        }
        do {
            // One plain one-shot rule: an entry that was waiting at any look that found the one-shot latch up stays in
            // History only when its turn comes, whatever that one-shot did. Landing at a field (a delivery opens).
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            let old = rig.detachedOne()
            rig.release()                                        // the new take ends (nothing heard): controller idle
            latch = true                                         // the one-shot has captured the selection
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.clock.advance(by: 3)
            check("one-shot rule: a held result ready while a selection one-shot is busy waits, with no take live",
                  rig.state == "idle" && rig.hook.finals.isEmpty && rig.heldCount() == 1)
            let landing = rig.ctl.traceBeginDelivery()           // the one-shot's own landing starts as its latch drops
            latch = false
            rig.clock.advance(by: 2)
            check("one-shot rule: the latch has dropped but the landing is still open: the held result still waits its turn",
                  rig.hook.finals.isEmpty && rig.heldCount() == 1)
            landing()
            rig.clock.advance(by: 5)
            let e = rig.entries(old)
            check("one-shot rule: a one-shot that lands at a field: the held result is History only, nothing is pasted or attempted",
                  rig.hook.finals.isEmpty && rig.liveAttempts.isEmpty && rig.heldCount() == 0
                    && e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned)
        }
        do {
            // Landing at a note or a search answer: no delivery opens at all. Same outcome.
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            let old = rig.detachedOne()
            rig.release()
            latch = true
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.clock.advance(by: 1)
            latch = false                                        // landed at a note: the latch drops, no delivery was opened
            rig.clock.advance(by: 5)
            check("one-shot rule: a one-shot that lands at a note (no delivery opened): the held result is History only",
                  rig.hook.finals.isEmpty && rig.liveAttempts.isEmpty && rig.heldCount() == 0 && rig.entries(old).first?.text == traceCleaned)
        }
        do {
            // The one-shot could not reach its field and put its output on the clipboard: the held result must not paste
            // over it (or over the still-selected text).
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            let old = rig.detachedOne()
            rig.release()
            latch = true
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.clock.advance(by: 1)
            let landing = rig.ctl.traceBeginDelivery()
            rig.pasteboard.clearContents()
            rig.pasteboard.setString("the one-shot's output", forType: .string)
            latch = false
            landing()
            rig.clock.advance(by: 5)
            print("DIAG-R10 boardRead=\(rig.pasteboard.string(forType: .string) ?? "nil") changeCount=\(rig.pasteboard.changeCount) expected=the one-shot's output")
            check("one-shot rule: a one-shot that falls back to the clipboard: the held result is History only and the output stays on the clipboard",
                  rig.hook.finals.isEmpty && rig.liveAttempts.isEmpty && rig.heldCount() == 0
                    && rig.pasteboard.string(forType: .string) == "the one-shot's output" && rig.entries(old).first?.text == traceCleaned)
        }
        do {
            // Cancelled one-shot (level picker closed, failed, nothing selected): History only, and it does not paste later.
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            let old = rig.detachedOne()
            rig.release()
            latch = true
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.clock.advance(by: 1)
            check("one-shot rule: while the latch is up the held result waits", rig.hook.finals.isEmpty && rig.heldCount() == 1)
            latch = false                                        // the one-shot ended without a landing (cancelled)
            rig.clock.advance(by: 5)
            let e = rig.entries(old)
            check("one-shot rule: a cancelled one-shot: the held result is History only, nothing is attempted, now or later",
                  rig.hook.finals.isEmpty && rig.liveAttempts.isEmpty && rig.heldCount() == 0
                    && e.count == 1 && e[0].status == "done" && e[0].text == traceCleaned)
        }
        do {
            // S1: the result becomes ready with the latch up and the latch drops before the next poll.
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            let old = rig.detachedOne()
            rig.release()
            latch = true
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            latch = false                                        // no clock advance in between: no poll has run
            rig.clock.advance(by: 5)
            check("one-shot rule: a result made ready with the latch up and the latch dropped before the next poll is History only",
                  rig.hook.finals.isEmpty && rig.liveAttempts.isEmpty && rig.heldCount() == 0 && rig.entries(old).first?.text == traceCleaned)
        }
        do {
            // Two results: both waited through the one-shot (the second was queued at detach), so both are History only,
            // including the one whose write ended after the latch dropped.
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            let (first, second) = twoDetached(rig)
            rig.release()
            latch = true
            rig.writes[0].done(.ok("Held one.")); traceSettle()
            rig.clock.advance(by: 1)
            latch = false
            rig.clock.advance(by: 0.5)
            rig.writes[1].done(.ok("Held two.")); traceSettle()
            rig.clock.advance(by: 5)
            check("one-shot rule: every entry queued while the latch was seen up is History only, the later write included",
                  rig.hook.finals.isEmpty && rig.heldCount() == 0
                    && rig.entries(first).first?.text == "Held one." && rig.entries(second).first?.text == "Held two.")
        }
        do {
            // Control: a one-shot that ended before the result was queued does not mark it; no one-shot during its wait
            // means it pastes after the new take.
            let rig = TraceRig(); defer { rig.close() }
            var latch = false
            rig.ctl.askSeams.oneShotLatch = { latch }
            latch = true
            rig.clock.advance(by: 1)
            latch = false
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 5)
            check("one-shot rule control: a held result with no one-shot during its wait still pastes after the new take",
                  rig.hook.finals == [traceNewText, traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // M2: the gap between a one-shot discarding its incidental take and setting its latch (the selection copy).
            let rig = TraceRig(); defer { rig.close() }
            _ = rig.detachedOne()
            rig.writes.last?.done(.ok(traceCleaned)); traceSettle()
            rig.ctl.discardIncidentalAudio()                     // Option+P on the new take's press: the take is thrown away
            rig.clock.advance(by: 0.3)
            check("M2: right after a one-shot throws its incidental take away (selection copy pending) the held result waits",
                  rig.state == "idle" && rig.hook.finals.isEmpty && rig.heldCount() == 1)
            rig.clock.advance(by: 0.6)
            check("M2: if no one-shot latch follows, it pastes once the copy window is over",
                  rig.hook.finals == [traceCleaned] && rig.heldCount() == 0)
        }
        do {
            // S3: a held result the rogue-output check flags is not pasted unasked.
            let rig = TraceRig(); defer { rig.close() }
            let old = rig.detachedOne()
            let rogue = Array(repeating: "an answer instead of a summary", count: 40).joined(separator: " ")
            rig.writes.last?.done(.ok(rogue)); traceSettle()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 5)
            let e = rig.entries(old)
            check("S3: a held result that trips the cleanup-suspect check is not pasted, and no picker opens",
                  rig.hook.finals == [traceNewText] && rig.abShown.isEmpty)
            print("DIAG-R11 fixtureCount=\(rogue.count) storedCount=\(e.first?.text.count ?? -1) fixtureTrailingSpace=\(rogue.hasSuffix(" ")) storedTrailingSpace=\(e.first?.text.hasSuffix(" ") ?? false) fixtureTail=\(String(rogue.suffix(16))) storedTail=\(String((e.first?.text ?? "").suffix(16))) storedEqualsFixture=\(e.first?.text == rogue)")
            check("S3: it stays in History (done, its text) and the queue has moved on",
                  e.count == 1 && e[0].status == "done" && e[0].text == rogue && rig.heldCount() == 0)
        }
        do {
            // S3 and order: a suspect first result does not block the second one.
            let rig = TraceRig(); defer { rig.close() }
            let (first, _) = twoDetached(rig)
            rig.writes[0].done(.ok(String(repeating: "an answer instead of a summary ", count: 40))); traceSettle()
            rig.writes[1].done(.ok("Held two.")); traceSettle()
            rig.newTakeSpeaks()
            rig.clock.advance(by: 5)
            check("S3: the queue moves on past a suspect result and pastes the next one",
                  rig.hook.finals == [traceNewText, "Held two."] && rig.heldCount() == 0 && rig.entries(first).first?.status == "done")
        }

        do {
            // Option+P: its detached result stays History only. The controller has no Option+P detach path yet
            // (slice 7 adds it), so no controller row can reach it; the rule is pinned where it lives
            // (AskBackDetachedJob.holdsResult, oracle rows and mutant H-option-p-held).
            let rec = AskBackRecord(provider: "claude", reviewModel: "m", tier: "careful", reviewMs: 1, writeProvider: nil,
                                    writeModel: nil, writeMs: nil, spots: [], questions: [])
            func job(_ source: AskBackSource) -> AskBackDetachedJob {
                AskBackDetachedJob(historyID: UUID(), transcript: "t", level: .summarize, levelRaw: 2, questions: [], answers: [],
                                   record: rec, writeProvider: "claude", writeModel: "m", generation: 1, source: source)
            }
            check("held: only a dictation take's detached job holds its result; an Option+P job stays History only",
                  job(.dictation).holdsResult && !job(.selection).holdsResult)
        }

        // ---------------------------------------------------------------- S2: the completion plumbing, exit by exit
        do {
            struct Exit { var completes = 0, restores = 0, giveUps = 0, started = false }
            func drive(states: [PasteFieldState], posts: [Bool] = [true], seen: Bool = true, canContinue: Bool = true,
                       pasteboardUnchanged: Bool = true) -> Exit {
                var out = Exit()
                var si = 0, pi = 0, scheduled = 0
                let driver = PasteVerifyDriver(
                    delivered: "world",
                    readState: { let st = states[min(si, states.count - 1)]; si += 1; return st },
                    postPaste: { let r = posts[min(pi, posts.count - 1)]; pi += 1; return r },
                    scheduleAfter: { _, work in scheduled += 1; if scheduled <= 60 { work() } },
                    pasteboardUnchanged: { pasteboardUnchanged },
                    canContinue: { canContinue },
                    seenLive: { seen }, markSeenLive: { },
                    restore: { out.restores += 1 },
                    onGiveUp: { out.giveUps += 1 },
                    log: { _ in },
                    onComplete: { out.completes += 1 })
                out.started = driver.run()
                return out
            }
            func st(_ t: String) -> PasteFieldState { PasteFieldState(value: t) }
            let landed = drive(states: [st("hello"), st("hello world")])
            check("S2 driver: the paste landed and the restore ran: onComplete fires exactly once, after the restore",
                  landed.started && landed.restores == 1 && landed.completes == 1)
            let skipped = drive(states: [st("hello"), st("hello world")], pasteboardUnchanged: false)
            check("S2 driver: the paste landed but the pasteboard changed (restore skipped): onComplete fires exactly once",
                  skipped.started && skipped.restores == 0 && skipped.completes == 1)
            let gaveUp = drive(states: [st("hello")])
            check("S2 driver: the check gave up after its retries: onGiveUp once and onComplete exactly once",
                  gaveUp.started && gaveUp.giveUps == 1 && gaveUp.completes == 1 && gaveUp.restores == 0)
            let repostFailed = drive(states: [st("hello")], posts: [true, false])
            check("S2 driver: the re-post failed (give up): onComplete exactly once",
                  repostFailed.started && repostFailed.giveUps == 1 && repostFailed.completes == 1)
            let stopped = drive(states: [st("hello")], canContinue: false)
            check("S2 driver: stopped because the pasteboard changed under the retry: no restore, onComplete exactly once",
                  stopped.started && stopped.restores == 0 && stopped.giveUps == 0 && stopped.completes == 1)
            let unreadable = drive(states: [st("hello"), PasteFieldState(value: nil)])
            check("S2 driver: the field became unreadable: restore runs and onComplete fires exactly once",
                  unreadable.started && unreadable.completes == 1)
            let notStarted = drive(states: [st("hello")], posts: [false])
            check("S2 driver: the first keystroke could not be posted: run() is false and the driver does not call onComplete (the caller owns it)",
                  !notStarted.started && notStarted.completes == 0)
            // The two callers that cannot run headless (a real focused field, the general pasteboard): named source-shape rows.
            let here = URL(fileURLWithPath: #file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let resolver = (try? String(contentsOf: here.appendingPathComponent("Sources/App/TargetResolver.swift"), encoding: .utf8)) ?? ""
            let controller = SelfTestSource.read("DictationController", root: here)
            check("S2 source shape: pasteIntoFocus calls onComplete itself when the first keystroke was not posted",
                  resolver.contains("let started = driver.run()\n        if !started { onComplete?() }"))
            check("S2 source shape: pasteIntoCapturedTarget hands settled to the paste when the operation ran and fires it itself otherwise",
                  resolver.contains("done(pasteIntoFocus(text, onComplete: settled))") && resolver.contains("if !operationRan { settled?() }")
                    && resolver.contains("operationRan = true"))
            check("S2 source shape: the click-away park closes its delivery, and every receipt is recorded when a delivery finishes",
                  controller.contains("settled()   // nothing pastes now") && controller.contains("case .clipboard(let count): self.askLastClipboardOnly = true")
                    && controller.contains("case .pastePark: self.askLastClipboardOnly = true"))
            check("S2 retry: the explicit cleanup retry's clipboard replacement after a clipboard-only delivery refreshes the record's changeCount",
                  controller.contains("TargetResolver.copyToClipboard(cleaned)\n                    askLastClosedCount = NSPasteboard.general.changeCount"))
        }

        // ---------------------------------------------------------------- S4, S5, S6 and tap wiring that no headless row reaches
        do {
            let here = URL(fileURLWithPath: #file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let app = here.appendingPathComponent("Sources").appendingPathComponent("App")
            func source(_ name: String) -> String { (try? String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)) ?? "" }
            let hot = source("HotkeyMonitor.swift")
            let handle = hot.range(of: "private func handleKeyDown")
                .map { String(hot[$0.lowerBound...].prefix(2200)) } ?? ""
            check("wiring (tap callback, no window server): handleKeyDown calls keyTakenBeforeWakeup before the wakeup key",
                  handle.contains("keyTakenBeforeWakeup(keyCode: keyCode"))
            check("wiring (tap callback): the wakeup press and release sites all go through fireWakeup",
                  hot.components(separatedBy: "fireWakeup(down:").count - 1 == 4)
            let ctlSrc = SelfTestSource.read("DictationController", root: here)
            let begin = ctlSrc.range(of: "func beginRecording()")
                .map { String(ctlSrc[$0.lowerBound...].prefix(6000)) } ?? ""
            check("wiring (beginRecording needs mic, AX and the daemon) S4: a take start clears the marker's last placement first",
                  begin.contains("pasteMarker.lastPlacement = nil") && (begin.range(of: "pasteMarker.lastPlacement = nil")?.lowerBound ?? begin.endIndex)
                    < (begin.range(of: "pasteMarker.start(")?.lowerBound ?? begin.startIndex))
            let panel = source("AskCardPanel.swift")
            let optionRow = panel.range(of: "private final class OptionRow")
                .map { String(panel[$0.lowerBound...].prefix(1200)) } ?? ""
            check("wiring (AppKit view) S5: OptionRow takes the click itself through hitTest, as the History rows do",
                  optionRow.contains("override func hitTest(_ point: NSPoint) -> NSView?") && optionRow.contains("? self : nil"))
        }
        do {
            let rec = AskBackRecord(provider: "claude", reviewModel: "m", tier: "careful", reviewMs: 1, writeProvider: nil,
                                    writeModel: nil, writeMs: nil, spots: [], questions: [])
            func entry(text: String, record: AskBackRecord?, raw: String?) -> TranscriptionHistory.Entry {
                TranscriptionHistory.Entry(id: UUID(), date: Date(), text: text, app: "App", raw: raw, cleaned: nil,
                                           mode: nil, level: nil, askBack: record, status: record == nil ? nil : "canceled")
            }
            func row(_ e: TranscriptionHistory.Entry) -> RecentDictationsModel.Row? {
                RecentDictationsModel.rows(transcripts: [e], retainedTakes: [], hasAudio: { _ in false }).first
            }
            let blank = row(entry(text: "", record: rec, raw: "the raw words of a cancelled ask-back take"))
            check("S6: Recent dictations shows the raw transcript for an ask-back entry with empty text, and Copy copies it",
                  blank?.preview.contains("raw words") == true && blank?.copyText == "the raw words of a cancelled ask-back take")
            let landed = row(entry(text: "landed text", record: rec, raw: "raw"))
            check("S6: an ask-back entry whose text landed shows that text", landed?.copyText == "landed text")
            let plain = row(entry(text: "", record: nil, raw: "raw"))
            check("S6: an entry with no ask-back record and empty text is unchanged", plain?.copyText == "")
        }

        // ---------------------------------------------------------------- VDASK-4: the voice answer (hold /)
        let twoQuestionsJSON = "{\"spots\":[],\"questions\":["
            + "{\"question\":\"Which day?\",\"quote\":\"ship on Friday\",\"why\":\"two days\",\"options\":[\"Friday\",\"Monday\"]},"
            + "{\"question\":\"Who gets it?\",\"quote\":\"Blue Folder\",\"why\":\"unclear\",\"options\":[\"Ana\",\"Ben\"]}]}"
        do {
            let rig = TraceRig(); defer { rig.close() }
            let id = rig.startTake()
            check("voice: while the review runs / is not swallowed and never records",
                  !rig.slash(down: true) && !rig.slash(down: false) && rig.voiceStarts == 0)
            rig.answerReview()
            let hudBefore = rig.hud.log.count
            check("voice: with a card up a press of / is swallowed (its autorepeat and release too), and a Command or Control chord is not",
                  rig.slash(down: true) && rig.slash(down: true, autorepeat: true) && rig.slash(down: false)
                    && !rig.slash(down: true, modifiersClear: false) && !rig.slash(down: false))
            rig.voiceStarts = 0; rig.voiceDiscards = 0
            check("voice: a 100 ms tap starts the recorder at the press and discards it (once), no transcription, the card unchanged",
                  { rig.holdSlash(0.1); return rig.voiceStarts == 1 && rig.voiceDiscards == 1 && rig.voiceDone.isEmpty && rig.writes.isEmpty
                    && rig.state == "asking" && rig.hotkey.askCardActive && rig.cardStatus == nil }())
            rig.voiceStarts = 0; rig.voiceDiscards = 0
            rig.slash(down: true)
            check("voice: the recorder is running at the press itself (start seen at t=0, before the 300 ms mark), no status yet",
                  rig.voiceStarts == 1 && rig.cardStatus == nil)
            rig.clock.advance(by: 0.5); traceSettle()
            check("voice: a 500 ms hold keeps the recording begun at the press and the card shows Listening, with the card and state unchanged",
                  rig.voiceStarts == 1 && rig.voiceDiscards == 0 && rig.cardStatus == "Listening\u{2026} release / to send" && rig.state == "asking"
                    && rig.hotkey.askCardActive && rig.writes.isEmpty && rig.voiceDone.isEmpty)
            rig.slash(down: false)
            check("voice: release stops and transcribes once and the card shows Transcribing",
                  rig.voiceDone.count == 1 && rig.cardStatus == "Transcribing\u{2026}" && rig.state == "asking" && rig.writes.isEmpty)
            check("voice: the HUD's own take display is not touched while a voice answer runs", rig.hud.log.count == hudBefore)
            rig.answerVoice("  Monday please \n")
            check("voice: the transcript answers the card (method voice) and the controller moves on to the write, one write",
                  rig.writes.count == 1 && rig.state == "writing" && !rig.hotkey.askCardActive
                    && rig.writes.first?.request.systemPrompt.contains("1. Q: Which day?\n   A: Monday please") == true)
            rig.answerVoice("a repeat")
            check("voice: a repeated transcript starts no second write", rig.writes.count == 1)
            rig.finishWrite()
            check("voice: one paste for the take", rig.pastes == 1 && rig.state == "idle")
            let entries = rig.entries(id)
            check("voice: the History record has the transcript as the answer with method voice",
                  entries.count == 1 && entries[0].status == "done"
                    && entries[0].askBack?.questions.first?.answer == "Monday please" && entries[0].askBack?.questions.first?.how == "voice")
            check("voice: with no card up (writing, then idle) / is not swallowed and never records again",
                  !rig.slash(down: true) && !rig.slash(down: false) && rig.voiceStarts == 1)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.holdSlash(0.5)
            rig.answerVoice("   ")
            check("voice: an empty transcript leaves the card up with the Didn't catch that status and nothing else changed",
                  rig.cardStatus == "Didn't catch that. Hold / to try again." && rig.state == "asking" && rig.hotkey.askCardActive
                    && rig.writes.isEmpty && rig.card.shown.count == 1 && rig.card.hides == 0)
            rig.holdSlash(0.5)
            check("voice: the next hold starts the recorder again (the status is replaced at 300 ms, not cleared at the press)", rig.voiceStarts == 2)
            rig.answerVoice(nil)
            check("voice: a failed transcription is the same", rig.cardStatus == "Didn't catch that. Hold / to try again."
                    && rig.state == "asking" && rig.writes.isEmpty)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.6); traceSettle()
            check("voice: Esc while recording is swallowed, stops the recording and the card stays up",
                  rig.key(TKey.esc) && rig.voiceDiscards == 1 && rig.state == "asking" && rig.hotkey.askCardActive
                    && rig.writes.isEmpty && rig.card.hides == 0 && rig.cardStatus == nil)
            rig.slash(down: false)
            check("voice: the release after that Esc asks for no transcript", rig.voiceDone.isEmpty)
            rig.holdSlash(0.5)
            check("voice: Esc while transcribing keeps the card up too", rig.key(TKey.esc) && rig.state == "asking" && rig.writes.isEmpty)
            rig.answerVoice("Monday")
            check("voice: a late transcript after Esc is ignored (the card stays, nothing is answered or written)",
                  rig.state == "asking" && rig.writes.isEmpty && rig.hotkey.askCardActive && rig.cardStatus == nil)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.holdSlash(0.5)
            check("voice: wakeup+Esc while transcribing is swallowed and the agent decides, as on a card",
                  rig.key(TKey.esc, wakeup: true) && rig.writes.count == 1 && rig.state == "writing"
                    && rig.writes.first?.request.systemPrompt.contains(AskBackAnswersBlock.noAnswer) == true)
            rig.answerVoice("Monday")
            check("voice: the late transcript after wakeup+Esc is ignored: no second write, answers unchanged",
                  rig.writes.count == 1 && rig.state == "writing"
                    && rig.writes.first?.request.systemPrompt.contains("A: Monday") == false)
            rig.finishWrite()
            check("voice: and the take still pastes once", rig.pastes == 1)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview(twoQuestionsJSON)
            rig.slash(down: true)
            rig.clock.advance(by: 0.5); traceSettle()
            check("voice: wakeup+Esc while recording stops the recording and decides the card",
                  rig.key(TKey.esc, wakeup: true) && rig.voiceDiscards == 1 && rig.state == "asking" && rig.card.shown.count == 2)
            rig.slash(down: false)
            check("voice: and the release after it sends nothing", rig.voiceDone.isEmpty && rig.writes.isEmpty)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.3); traceSettle()
            rig.clock.advance(by: 59.6); traceSettle()
            check("voice: just under 60 s after the press it is still recording", rig.voiceStarts == 1 && rig.voiceDone.isEmpty)
            rig.clock.advance(by: 0.2); traceSettle()
            check("voice: 60 s after the press it stops and transcribes as if released, once", rig.voiceDone.count == 1 && rig.cardStatus == "Transcribing\u{2026}")
            rig.slash(down: false)
            check("voice: the late release does nothing more", rig.voiceDone.count == 1 && rig.writes.isEmpty && rig.state == "asking")
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.5); traceSettle()
            rig.pressDown(); rig.clock.advance(by: 0.1); traceSettle(); rig.release()
            rig.pressDown(); rig.clock.advance(by: 0.6); traceSettle()
            check("voice: right-Option taps and a hold while / is down are ignored (no new take, card up, still recording)",
                  rig.newTakeStates.isEmpty && rig.state == "asking" && rig.hotkey.askCardActive && rig.voiceDiscards == 0 && rig.writes.isEmpty)
            rig.release()
            rig.key(TKey.ret); rig.key(TKey.down); rig.key(TKey.up)
            rig.card.onChoose?(rig.card.shown.last!.cardID, 1); traceSettle()
            rig.clock.advance(by: 2); traceSettle()
            check("voice: Return, arrows and a click are ignored while / is down, and nothing fires later",
                  rig.writes.isEmpty && rig.state == "asking" && rig.voiceDone.isEmpty)
            check("voice: those keys are still swallowed (the card owns them)", rig.key(TKey.ret) && rig.key(TKey.down))
            rig.slash(down: false)
            rig.answerVoice("Friday")
            check("voice: the answer is the voice one, not a tap count", rig.writes.count == 1 && rig.newTakeStates.isEmpty
                    && rig.writes.first?.request.systemPrompt.contains("A: Friday") == true)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview(twoQuestionsJSON)
            rig.holdSlash(0.5)
            check("voice: a click while transcribing answers the card; the transcript for it is then stale",
                  { rig.card.onChoose?(rig.card.shown.last!.cardID, 1); traceSettle()
                    return rig.card.shown.count == 2 && rig.state == "asking" && rig.writes.isEmpty }())
            rig.holdSlash(0.5)
            check("voice: card 2 starts its own transcription", rig.voiceDone.count == 2)
            rig.answerVoice("old", n: 0)
            check("voice: the stale transcript of the earlier card is ignored", rig.state == "asking" && rig.writes.isEmpty)
            rig.answerVoice("Ana", n: 1)
            check("voice: the current transcript answers card 2 and the write starts once",
                  rig.writes.count == 1 && rig.writes.first?.request.systemPrompt.contains("A: Ana") == true
                    && rig.writes.first?.request.systemPrompt.contains("A: Monday") == true
                    && rig.writes.first?.request.systemPrompt.contains("A: old") == false)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.micOK = false
            rig.holdSlash(0.5)
            check("voice: a mic that cannot start leaves the card up with Mic unavailable and nothing else changed",
                  rig.voiceStarts == 1 && rig.cardStatus == "Mic unavailable." && rig.state == "asking" && rig.hotkey.askCardActive
                    && rig.voiceDone.isEmpty && rig.writes.isEmpty && rig.voiceDiscards == 0)
            rig.micOK = true
            rig.holdSlash(0.5); rig.answerVoice("Friday")
            check("voice: a later hold with the mic back answers", rig.writes.count == 1)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.key(TKey.esc, wakeup: true)
            check("voice: the card closed under a held / : its autorepeat is still swallowed, its release is swallowed once and clears the flag",
                  !rig.hotkey.askCardActive && rig.slash(down: true, autorepeat: true) && rig.slash(down: false) && !rig.slash(down: false))
            check("voice: a fresh / press with no card up afterwards is not swallowed (nor its release)",
                  !rig.slash(down: true) && !rig.slash(down: false))
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.5); traceSettle()
            check("voice: an autorepeat with right Option added mid-hold (modifiers not clear) is swallowed and starts nothing more",
                  rig.slash(down: true, modifiersClear: false, autorepeat: true) && rig.voiceStarts == 1 && rig.voiceDone.isEmpty)
            check("voice: the keyUp with Option down is swallowed and ends the answer once",
                  rig.slash(down: false, modifiersClear: false) && rig.voiceDone.count == 1)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.5); traceSettle()
            rig.hotkey.releaseAskVoiceKeyIfTaken()
            traceSettle()
            check("voice: the tap disabled under a held / sends the release to the flow (it transcribes) once",
                  rig.voiceDone.count == 1)
            let ar = rig.slash(down: true, autorepeat: true)
            let arOpt = rig.slash(down: true, modifiersClear: false, autorepeat: true)
            let up = rig.slash(down: false)
            check("voice: the rest of that physical press stays swallowed (autorepeats, keyUp) and sends no second release",
                  ar && arOpt && up && rig.voiceDone.count == 1 && rig.voiceDiscards == 0)
            rig.hotkey.askCardActive = false
            check("voice: after that a fresh / press with no card up passes, and so does its release",
                  !rig.slash(down: true) && !rig.slash(down: false) && rig.voiceDone.count == 1)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.5); traceSettle()
            rig.hotkey.releaseAskVoiceKeyIfTaken()
            traceSettle()
            rig.answerVoice(nil)
            check("voice: a fresh / press with a card up after a tap-disabled release starts a new answer normally",
                  rig.slash(down: true) && rig.voiceStarts == 2 && rig.slash(down: false))
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.5); traceSettle()
            rig.slash(down: true)          // a fresh press while the flag is set: the keyUp was lost
            rig.clock.advance(by: 0.5); traceSettle()
            check("voice: a fresh / press while the flag is still set closes the old press first (one transcription; the new press waits for it) and its release is still taken",
                  rig.voiceDone.count == 1 && rig.voiceStarts == 1 && rig.slash(down: false) && !rig.slash(down: false))
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.slash(down: true)
            rig.clock.advance(by: 0.1); traceSettle()
            check("voice: Esc during the first 300 ms discards the recording once and the card stays up",
                  rig.key(TKey.esc) && rig.voiceDiscards == 1 && rig.state == "asking" && rig.hotkey.askCardActive && rig.cardStatus == nil)
            rig.slash(down: false)
            check("voice: and the release after that Esc discards nothing more", rig.voiceDiscards == 1 && rig.voiceDone.isEmpty)
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            rig.answerReview()
            rig.micAuthorized = false
            rig.holdSlash(0.5)
            check("voice: microphone not authorized shows Mic unavailable and never starts the recorder",
                  rig.voiceStarts == 0 && rig.cardStatus == "Mic unavailable." && rig.voiceDone.isEmpty && rig.state == "asking")
        }
        do {
            check("voice: the modifier rule: Command, Control or Option each stop the voice key, Shift alone and none do not",
                  !HotkeyMonitor.askVoiceModifiersClear(command: true, control: false, option: false)
                    && !HotkeyMonitor.askVoiceModifiersClear(command: false, control: true, option: false)
                    && !HotkeyMonitor.askVoiceModifiersClear(command: false, control: false, option: true)
                    && HotkeyMonitor.askVoiceModifiersClear(command: false, control: false, option: false))
        }
        do {
            let rig = TraceRig(); defer { rig.close() }
            check("voice: / with no take at all is not swallowed and never records",
                  !rig.slash(down: true) && !rig.slash(down: false) && rig.voiceStarts == 0)
            let appDir = URL(fileURLWithPath: #file).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources").appendingPathComponent("App")
            let src = { (name: String) -> String in
                (try? String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
            }
            let hot = src("HotkeyMonitor.swift")
            let down = hot.range(of: "private func handleKeyDown(_ event: CGEvent)").map { String(hot[$0.lowerBound...].prefix(2600)) } ?? ""
            check("wiring (tap callback, no window server): handleKeyDown offers / to takeAskVoiceKey before keyTakenBeforeWakeup, and the keyUp path does too",
                  (down.range(of: "takeAskVoiceKey(keyCode: keyCode, down: true")?.lowerBound ?? down.endIndex)
                    < (down.range(of: "keyTakenBeforeWakeup(")?.lowerBound ?? down.startIndex)
                    && hot.contains("takeAskVoiceKey(keyCode: event.getIntegerValueField(.keyboardEventKeycode), down: false"))
            let dc = SelfTestSource.read("DictationController", root: appDir.deletingLastPathComponent().deletingLastPathComponent())
            check("wiring (production recorder and transcriber): the voice answer uses the take's own recorder and transcribeAudioSnapshot",
                  dc.contains("try audio.start(); return true")
                    && dc.contains("transcribeAudioSnapshot { text, _, _ in done(text) }"))
            let discardBody = dc.range(of: "func askVoiceDiscard()").map { String(dc[$0.lowerBound...].prefix(260)) } ?? ""
            let stopBody = dc.range(of: "func askVoiceStop(").map { String(dc[$0.lowerBound...].prefix(420)) } ?? ""
            check("wiring (S1): production askVoiceDiscard and askVoiceStop both stop the recorder (audio.stop())",
                  discardBody.contains("audio.stop()") && stopBody.contains("audio.stop()"))
            let seamLine = "if let transcribe = askSeams.voiceTranscribe { transcribe(done); return }"
            let afterSeam = (dc.range(of: seamLine).map { String(dc[$0.upperBound...].prefix(200)) } ?? "")
                .drop(while: { $0 == "\n" || $0 == " " })
            check("wiring (S1): in askVoiceStop audio.stop() is the first statement after the seam line, before the detectedSpeech guard",
                  afterSeam.hasPrefix("audio.stop()"))
            check("voice: the mic grant is true only for authorized (notDetermined and denied are not)",
                  DictationController.askVoiceMicGranted(.authorized) && !DictationController.askVoiceMicGranted(.notDetermined)
                    && !DictationController.askVoiceMicGranted(.denied))
            check("wiring (S4): askVoiceStart checks the microphone grant before audio.start(), with the exact default expression",
                  dc.contains("askSeams.micAuthorized?() ?? Self.askVoiceMicGranted(Permissions.microphoneAuthorization())")
                    && (dc.range(of: "Permissions.microphoneAuthorization()")?.lowerBound ?? dc.endIndex)
                    < (dc.range(of: "try audio.start(); return true")?.lowerBound ?? dc.startIndex))
            check("wiring (S2, S3): handleKeyDown calls askVoiceModifiersClear with the three masks and the autorepeat flag, and the tap-disabled branch releases a taken /",
                  down.contains("Self.askVoiceModifiersClear(command: f.contains(.maskCommand)")
                    && down.contains("control: f.contains(.maskControl)") && down.contains("option: f.contains(.maskAlternate)")
                    && down.contains("autorepeat: autorepeat")
                    && (hot.range(of: "tap DISABLED")
                        .map { String(hot[$0.lowerBound...].prefix(400)) } ?? "").contains("releaseAskVoiceKeyIfTaken()"))
        }

        // ---------------------------------------------------------------- VDASK-5: the ? toggle on the HUD
        do {
            let savedLevel = CleanupState.shared.cleanupLevel
            defer { CleanupState.shared.setLevel(savedLevel); Settings.askBackEnabled = true }
            let wasCleanupOn = CleanupState.shared.cleanupEnabled
            defer { if CleanupState.shared.cleanupEnabled != wasCleanupOn { CleanupState.shared.toggleCleanup() } }
            if !wasCleanupOn { CleanupState.shared.toggleCleanup() }
            let rig = TraceRig(); defer { rig.close() }
            // The ? state through the real controller: the setting, the level and the route's provider.
            var matrixOK = true
            let levelCases: [(String, CleanupLevel)] = [("cleanup", .cleanup), ("tighten", .tighten), ("summarize", .summarize)]
            let providerCases: [(String, LLMProviderBundle)] = [("claude", .claude("m")), ("codex", .codex("m")), ("local", .local("m"))]
            for (levelName, level) in levelCases {
                CleanupState.shared.setLevel(level)
                for (providerName, bundle) in providerCases {
                    for enabled in [true, false] {
                        Settings.askBackEnabled = enabled
                        rig.ctl.askSeams.resolve = { _ in .pinned(bundle) }
                        let s = rig.ctl.askBackToggleState()
                        let cloud = providerName != "local"
                        let want = AskBackToggleState(
                            clickable: cloud, bright: cloud && enabled && levelName != "cleanup",
                            outlined: cloud && levelName == "cleanup",
                            tooltip: !cloud ? "Ask-back needs Claude or Codex"
                                : (enabled ? "Ask-back on: questions before Tighten and Summarize" : "Ask-back off"))
                        if s != want { matrixOK = false; print("  matrix miss: \(levelName) \(providerName) enabled=\(enabled) got \(s)") }
                    }
                }
            }
            check("pill: the ? state for every setting x level x provider (Claude, Codex, local) matches the rules, through the controller", matrixOK)
            rig.ctl.askSeams.resolve = { _ in .off(reason: "no provider") }
            check("pill: a route that is off greys the ? like a local route", !rig.ctl.askBackToggleState().clickable)

            CleanupState.shared.setLevel(.tighten)
            Settings.askBackEnabled = true
            rig.ctl.askSeams.resolve = { _ in .pinned(.claude("claude-trace-model")) }
            rig.ctl.refreshAskBackToggle()
            check("pill: refreshing pushes the current state to the HUD", rig.hud.toggles.last == rig.ctl.askBackToggleState()
                  && rig.hud.toggles.last?.bright == true)
            rig.ctl.askSeams.resolve = { _ in .pinned(.local("m")) }
            rig.ctl.refreshAskBackToggle()
            check("pill: a route change to local, once refreshed, pushes a greyed ?", rig.hud.toggles.last?.clickable == false)
            CleanupState.shared.setLevel(.cleanup)
            rig.ctl.askSeams.resolve = { _ in .pinned(.claude("claude-trace-model")) }
            rig.ctl.refreshAskBackToggle()
            check("pill: a level change to Cleanup, once refreshed, pushes a clickable dim-outlined ?",
                  rig.hud.toggles.last?.clickable == true && rig.hud.toggles.last?.bright == false && rig.hud.toggles.last?.outlined == true)

            // VDASKCHIP b3: cleanup off (Raw) leaves the stored level alone; the controller's state must not be bright.
            // The toggle goes through the hotkey command, so these rows also pin that its path refreshes the ?.
            Settings.askBackEnabled = true
            rig.ctl.askSeams.resolve = { _ in .pinned(.claude("claude-trace-model")) }
            for level in [CleanupLevel.tighten, .summarize] {
                CleanupState.shared.setLevel(level)
                rig.hotkey.onCommand?(.cleanupToggle)   // off
                check("pill: cleanup off at \(level.label) pushes a clickable dim-outlined ? through the controller",
                      !CleanupState.shared.cleanupEnabled && rig.hud.toggles.last?.bright == false
                        && rig.hud.toggles.last?.clickable == true && rig.hud.toggles.last?.outlined == true)
                rig.hotkey.onCommand?(.cleanupToggle)   // on again, level unchanged
                check("pill: cleanup back on at \(level.label) pushes a bright ? through the controller",
                      CleanupState.shared.cleanupEnabled && rig.hud.toggles.last?.bright == true)
            }
            let savedPersistentIDs = Settings.persistentToggleModeIDs
            defer { Settings.persistentToggleModeIDs = savedPersistentIDs }
            Settings.setPersistentToggle(false, for: OneShotMode.email.id)   // per-take, whatever is installed
            rig.hotkey.onCommand?(.email)   // a one-shot mode takes cleanup's slot: that take never asks
            check("pill: an armed one-shot mode pushes a ? that is not bright",
                  TransformArmState.shared.armedOneShot != nil && rig.hud.toggles.last?.bright == false)
            rig.hotkey.onCommand?(.email)   // disarm: cleanup returns
            check("pill: disarming it brings the bright ? back",
                  TransformArmState.shared.armedOneShot == nil && rig.hud.toggles.last?.bright == true)

            Settings.setPersistentToggle(true, for: OneShotMode.email.id)
            rig.hotkey.onCommand?(.email)
            check("pill: an armed persistent mode pushes a ? that is not bright",
                  TransformArmState.shared.armedOneShot?.lifetime == .persistent && rig.hud.toggles.last?.bright == false)
            rig.hotkey.onCommand?(.email)
            check("pill: disarming the persistent mode brings the bright ? back",
                  TransformArmState.shared.armedOneShot == nil && rig.hud.toggles.last?.bright == true)

            // A click flips the one setting the Settings checkbox writes, and it reads back.
            CleanupState.shared.setLevel(.tighten)
            Settings.askBackEnabled = true
            rig.ctl.toggleAskBackFromHUD()
            check("pill: a click flips the setting on to off and it reads back (Settings and UserDefaults)",
                  Settings.askBackEnabled == false && UserDefaults.standard.bool(forKey: "askBackEnabled") == false
                    && rig.hud.toggles.last?.bright == false && rig.hud.toggles.last?.tooltip == "Ask-back off")
            rig.ctl.toggleAskBackFromHUD()
            check("pill: a second click flips it back on", Settings.askBackEnabled == true && rig.hud.toggles.last?.bright == true)
            CleanupState.shared.setLevel(.cleanup)
            rig.ctl.toggleAskBackFromHUD()
            check("pill: on Cleanup the ? still flips the setting", Settings.askBackEnabled == false)
            Settings.askBackEnabled = true
            CleanupState.shared.setLevel(.tighten)
            rig.ctl.askSeams.resolve = { _ in .pinned(.local("m")) }
            rig.ctl.toggleAskBackFromHUD()
            Settings.askBackEnabled = false
            rig.ctl.toggleAskBackFromHUD()
            check("pill: a greyed ? ignores a click, whether the setting is on or off", Settings.askBackEnabled == false)
            Settings.askBackEnabled = true
            rig.ctl.toggleAskBackFromHUD()
            check("pill: a greyed ? ignores a click while the setting is on", Settings.askBackEnabled == true)
            check("pill: a click on an idle controller starts, ends or cancels nothing", rig.state == "idle" && rig.reviews.isEmpty && rig.writes.isEmpty)
        }
        do {
            // VDASKFIX: releasing an armed take, both lifetimes, and Esc on an armed take. The rig has no Settings
            // observers, so every push seen here comes from the controller's own refresh calls.
            Settings.askBackEnabled = true
            let savedLevel = CleanupState.shared.cleanupLevel
            let savedPersistentIDs = Settings.persistentToggleModeIDs
            let wasCleanupOn = CleanupState.shared.cleanupEnabled
            CleanupState.shared.setLevel(.tighten)
            defer {
                CleanupState.shared.setLevel(savedLevel)
                Settings.persistentToggleModeIDs = savedPersistentIDs
                if CleanupState.shared.cleanupEnabled != wasCleanupOn { CleanupState.shared.toggleCleanup() }
                Settings.isDictationActive = false
            }
            if !CleanupState.shared.cleanupEnabled { CleanupState.shared.toggleCleanup() }
            for persistent in [false, true] {
                Settings.setPersistentToggle(persistent, for: OneShotMode.email.id)
                let rig = TraceRig(); defer { rig.close() }
                // A silent take falls back to the selection; none here, so nothing touches the real pasteboard.
                rig.ctl.traceSetSelectionCapture { nil }
                rig.pressDown()
                rig.hotkey.onCommand?(.email)
                let armed = TransformArmState.shared.armedOneShot?.lifetime == (persistent ? OneShotArmLifetime.persistent : .perTake)
                    && rig.state == "recording" && rig.hud.toggles.last?.bright == false
                let before = rig.hud.toggles.count
                rig.release()
                let released = armed && rig.state == "idle" && rig.reviews.isEmpty && rig.writes.isEmpty
                if persistent {
                    check("pill: releasing a take with a persistent arm reviews nothing and the ? stays dim, still armed",
                          released && TransformArmState.shared.armedOneShot?.lifetime == .persistent
                            && rig.hud.toggles.dropFirst(before).allSatisfy { !$0.bright }
                            && rig.hud.toggles.last?.bright == false && !rig.ctl.askBackToggleState().bright)
                    rig.hotkey.onCommand?(.email)   // disarm: cleanup returns for the rows after this
                } else {
                    check("pill: releasing a take with a per-take arm reviews nothing and pushes a bright ? for the restored cleanup",
                          released && TransformArmState.shared.armedOneShot == nil && CleanupState.shared.cleanupEnabled
                            && rig.hud.toggles.count > before && rig.hud.toggles.last?.bright == true)
                }
            }

            Settings.setPersistentToggle(false, for: OneShotMode.email.id)
            let rig = TraceRig(); defer { rig.close() }
            rig.pressDown()
            rig.hotkey.onCommand?(.email)
            let armed = TransformArmState.shared.armedOneShot?.lifetime == .perTake && rig.state == "recording"
            let before = rig.hud.toggles.count
            let swallowed = rig.key(TKey.esc, wakeup: true)
            check("pill: wakeup+Esc on an armed take pushes a fresh ? state after the arm is cleared",
                  armed && swallowed && rig.state == "idle" && TransformArmState.shared.armedOneShot == nil
                    && rig.hud.toggles.count > before && rig.hud.toggleSlotEmpty.last == true
                    && rig.hud.toggles.last == rig.ctl.askBackToggleState() && rig.hud.toggles.last?.bright == false)
        }
        do {
            // A click during reviewing, asking and writing changes the setting for the NEXT take only.
            Settings.askBackEnabled = true
            let savedLevel2 = CleanupState.shared.cleanupLevel
            CleanupState.shared.setLevel(.summarize)
            defer { CleanupState.shared.setLevel(savedLevel2); Settings.askBackEnabled = true; Settings.isDictationActive = false }
            let rig = TraceRig(); defer { rig.close() }
            rig.startTake()
            let gen = rig.ctl.traceGeneration
            rig.ctl.toggleAskBackFromHUD()
            check("pill: a click while reviewing flips the setting and leaves the review, its state and the generation alone",
                  Settings.askBackEnabled == false && rig.state == "reviewing" && rig.reviews.count == 1 && rig.writes.isEmpty
                    && rig.ctl.traceGeneration == gen && rig.hotkey.askReviewActive)
            rig.ctl.toggleAskBackFromHUD()   // back on
            rig.answerReview()
            check("pill: the review that was running still opens its card after a click", rig.state == "asking" && rig.card.shown.count == 1)
            let phase = rig.ctl.traceAskFlow?.phase
            rig.ctl.toggleAskBackFromHUD()   // off, while the card is up
            check("pill: a click while asking leaves the card up, the flow phase, the generation and the HUD alone",
                  Settings.askBackEnabled == false && rig.state == "asking" && rig.hotkey.askCardActive
                    && rig.card.shown.count == 1 && rig.card.hides == 0 && rig.ctl.traceAskFlow?.phase == phase
                    && rig.ctl.traceGeneration == gen && rig.writes.isEmpty && rig.newTakeStates.isEmpty)
            _ = rig.key(TKey.ret)
            check("pill: the running flow carries on after the click: the answer is written into its one write",
                  rig.state == "writing" && rig.writes.count == 1 && rig.reviews.count == 1
                    && rig.writes[0].request.systemPrompt.contains("already answered"))
            rig.ctl.toggleAskBackFromHUD()   // on again, while writing
            rig.ctl.toggleAskBackFromHUD()   // off again
            check("pill: a click while writing changes the setting only: still writing, one write",
                  Settings.askBackEnabled == false && rig.state == "writing" && rig.writes.count == 1 && rig.ctl.traceGeneration == gen)
            rig.finishWrite()
            check("pill: the take that was running pastes once, as it would have", rig.pastes == 1 && rig.state == "idle")

            let next = TraceRig(); defer { next.close() }
            next.startTake()
            check("pill: the NEXT take reads the new setting: ask-back off, so no review and its write starts at once",
                  next.reviews.isEmpty && next.writes.count == 1 && next.ctl.traceAskFlow == nil
                    && next.writes[0].request.systemPrompt.contains("already answered") == false)
            next.finishWrite()
            Settings.askBackEnabled = true
            Settings.isDictationActive = false
            let again = TraceRig(); defer { again.close() }
            again.startTake()
            check("pill: and with the setting back on, the next take reviews again", again.reviews.count == 1 && again.state == "reviewing")
        }

        do {
            // VDASK-5 repair round 1 (M1): the ? chip beside the pill is clickable WHILE RECORDING. The click flips
            // the one setting; the take being recorded reads it when it ends (the gate in deliver), not at its start.
            Settings.askBackEnabled = true
            let savedLevel3 = CleanupState.shared.cleanupLevel
            CleanupState.shared.setLevel(.summarize)
            defer { CleanupState.shared.setLevel(savedLevel3); Settings.askBackEnabled = true; Settings.isDictationActive = false }
            let wasCleanupOn = CleanupState.shared.cleanupEnabled
            defer { if CleanupState.shared.cleanupEnabled != wasCleanupOn { CleanupState.shared.toggleCleanup() } }
            if !wasCleanupOn { CleanupState.shared.toggleCleanup() }   // so "not bright" after the click means the setting
            let rig = TraceRig(); defer { rig.close() }
            rig.pressDown()
            check("chip: the take is recording when the ? is clicked", rig.state == "recording" && rig.hotkey.takeActive)
            let gen = rig.ctl.traceGeneration
            rig.ctl.toggleAskBackFromHUD()
            check("chip: a click while recording flips the setting and the take keeps recording (nothing started, ended or cancelled)",
                  Settings.askBackEnabled == false && rig.state == "recording" && rig.hotkey.takeActive
                    && rig.ctl.traceGeneration == gen && rig.reviews.isEmpty && rig.writes.isEmpty
                    && rig.hud.toggles.last?.bright == false)
            rig.startTake()   // the take ends and its transcript arrives
            check("chip: that take's ask flow follows the new value: off, so no review and the write starts at once",
                  rig.reviews.isEmpty && rig.writes.count == 1 && rig.ctl.traceAskFlow == nil)
            rig.finishWrite()
            Settings.isDictationActive = false

            Settings.askBackEnabled = true
            let on = TraceRig(); defer { on.close() }
            on.pressDown()
            on.ctl.toggleAskBackFromHUD()   // off
            on.ctl.toggleAskBackFromHUD()   // and on again before the take ends
            on.startTake()
            print("DIAG-R12 enabled=\(Settings.askBackEnabled) reviews=\(on.reviews.count) state=\(on.state)")
            check("chip: clicked back on while recording, that take reviews", Settings.askBackEnabled == true
                  && on.reviews.count == 1 && on.state == "reviewing")
        }


        // ---------------------------------------------------------------- VDASK-7: Option+P asks on the selected text
        do {
            Settings.askBackEnabled = true

            // A 64-word selection, Tighten, Claude: review -> card -> tap -> one write with the answer, landing
            // at the target captured before the card, latch released, one History entry with the record.
            let rig = TraceRig(); defer { rig.close() }
            rig.optionP(traceTranscript, level: .tighten,
                        resolution: .pinned(.claude("claude-trace-model")), noteId: "note-tap")
            check("oneshot trace: Option+P Tighten Claude 60+ words starts one review with the level picker already closed",
                  rig.reviews.count == 1 && rig.writes.isEmpty && rig.card.shown.isEmpty
                    && rig.picker.hides == 1 && !rig.hotkey.levelPickerActive && rig.ctl.traceOneShotBusy)
            let diagR13Input = rig.reviews.first?.input ?? ""
            let diagR13Expected = "TEXT:\n<<<\n" + traceTranscript + "\n>>>"
            print("DIAG-R13 inputPrefix=\(String(diagR13Input.prefix(8)).debugDescription) inputCount=\(diagR13Input.count) expectedCount=\(diagR13Expected.count) expectedMatch=\(diagR13Input == diagR13Expected)")
            check("oneshot trace: the review runs against the selected text, marked as a selection",
                  rig.reviews.first?.input == diagR13Expected
                    && rig.reviews.first?.system.contains("a piece of selected text") == true)
            rig.answerReview()
            check("oneshot trace: the review opens the card, and the level picker is not reopened",
                  rig.card.shown.count == 1 && rig.state == "asking" && rig.hotkey.askCardActive
                    && rig.picker.shows == 1 && rig.picker.hides == 1 && rig.writes.isEmpty)
            rig.pressDown(); rig.clock.advance(by: 0.1); traceSettle(); rig.release(); rig.clock.advance(by: 0.4); traceSettle()
            check("oneshot trace: one tap answers the card and starts exactly one write carrying that answer",
                  rig.writes.count == 1 && rig.state == "writing"
                    && rig.writes[0].request.systemPrompt.contains("1. Q: Which day?\n   A: Friday") == true)
            let retry = rig.ctl.traceSelectionRetryRequest(bundle: .claude("write-model"))
            check("oneshot trace: an explicit retry rebuilds the same request, so it reuses the same answers",
                  retry?.systemPrompt.contains("A: Friday") == true
                    && retry?.sourceText == traceTranscript && retry?.bundle == .claude("write-model"))
            rig.finishWrite(traceCleaned)
            let entries = rig.store.all()
            check("oneshot trace: the write lands once at the captured note target, never as a paste",
                  rig.notes.delivered.count == 1 && rig.notes.delivered[0].noteId == "note-tap"
                    && rig.notes.delivered[0].text == traceCleaned && rig.hook.finals.isEmpty)
            check("oneshot trace: the Option+P latch is released and the controller is idle",
                  !rig.ctl.traceOneShotBusy && rig.state == "idle" && !rig.hotkey.takeActive)
            check("oneshot trace: History has one entry with the landed text, status done and the tap answer",
                  entries.count == 1 && entries[0].status == "done" && entries[0].text == traceCleaned
                    && entries[0].mode == HistoryMode.cleanupSelection.rawValue
                    && entries[0].askBack?.questions.first?.answer == "Friday"
                    && entries[0].askBack?.questions.first?.how == AskBackAnswerHow.tap.rawValue)
        }
        do {
            // The same flow with a voice answer.
            Settings.askBackEnabled = true
            let rig = TraceRig(); defer { rig.close() }
            rig.optionP(traceTranscript, level: .summarize,
                        resolution: .pinned(.claude("claude-trace-model")), noteId: "note-voice")
            rig.answerReview()
            rig.holdSlash(0.5)
            rig.answerVoice("Monday")
            check("oneshot trace voice: a held / answers the Option+P card and starts one write with the transcript",
                  rig.writes.count == 1 && rig.state == "writing"
                    && rig.writes[0].request.systemPrompt.contains("A: Monday") == true)
            rig.finishWrite("Voice landed.")
            let entries = rig.store.all()
            check("oneshot trace voice: the answer lands at the captured target and History records how it was answered",
                  rig.notes.delivered.count == 1
                    && rig.notes.delivered[0].noteId == "note-voice"
                    && rig.notes.delivered[0].text == "Voice landed."
                    && rig.hook.finals.isEmpty
                    && entries.count == 1 && entries[0].status == "done"
                    && entries[0].askBack?.questions.first?.answer == "Monday"
                    && entries[0].askBack?.questions.first?.how == AskBackAnswerHow.voice.rawValue)
        }
        do {
            // M1/S1: a real explicit retry after a failed Option+P ask. The route is Codex and every write
            // goes to the fake Codex adapter, so neither the provider nor the CLI can run. The first write
            // fails, the REAL Retry center is confirmed with a provider bundle, and the retry succeeds with
            // the same answers, captured note destination and History id.
            Settings.askBackEnabled = true
            TextTransformRetryCenter.shared.invalidate()
            let rig = TraceRig(); defer { rig.close(); TextTransformRetryCenter.shared.invalidate() }
            rig.optionP(traceTranscript, level: .tighten,
                        resolution: .pinned(.codex("gpt-trace")), noteId: "note-retry")
            rig.answerReview()
            _ = rig.key(TKey.ret)
            check("oneshot retry: the first Option+P ask write goes to the fake Codex adapter with the answer",
                  rig.writes.count == 1 && rig.writes[0].request.bundle == .codex("gpt-trace")
                    && rig.writes[0].request.systemPrompt.contains("1. Q: Which day?\n   A: Friday"))
            rig.writes[0].done(.timedOut); traceSettle()
            let summary = TextTransformRetryCenter.shared.summary
            check("oneshot retry: a failed Option+P ask write arms the real Retry center",
                  summary != nil && summary?.route == .promptPrep && summary?.failedProvider == .codex
                    && summary?.modelID == "gpt-trace")
            var retried = false
            if let summary = summary {
                retried = TextTransformRetryCenter.shared.retry(
                    summaryID: summary.id, explicitlyUsing: .codex("gpt-trace"))
            }
            traceSettle()
            check("oneshot retry: confirming Retry dispatches the fake Codex once with the original answers",
                  retried && rig.writes.count == 2
                    && rig.writes[1].request.bundle == .codex("gpt-trace")
                    && rig.writes[1].request.sourceText == traceTranscript
                    && rig.writes[1].request.systemPrompt.contains("1. Q: Which day?\n   A: Friday"))
            rig.finishWrite("Retried answer.")
            let entries = rig.store.all()
            check("oneshot retry: exactly one successful landing reaches the captured note",
                  rig.notes.delivered.count == 1
                    && rig.notes.delivered[0].noteId == "note-retry"
                    && rig.notes.delivered[0].text == "Retried answer."
                    && rig.hook.finals.isEmpty)
            check("oneshot retry: History keeps the same entry and original answers, now done",
                  entries.count == 1 && entries[0].status == "done" && entries[0].text == "Retried answer."
                    && entries[0].askBack?.questions.first?.answer == "Friday"
                    && entries[0].askBack?.questions.first?.how == AskBackAnswerHow.arrows.rawValue)
        }
        do {
            // M2: the selection is in another app. Notes becomes key during the card; the answer must still
            // go to the captured foreign field, never to the now-active note.
            Settings.askBackEnabled = true
            let rig = TraceRig(); defer { rig.close() }
            rig.ctl.traceSetForeignTarget(DictationTarget(
                element: AXUIElementCreateApplication(getpid()), pid: getpid(),
                label: "captured foreign field A", isTextLike: true))
            rig.optionP(traceTranscript, level: .tighten,
                        resolution: .pinned(.claude("claude-trace-model")), noteId: nil)
            rig.answerReview()
            rig.notesKey = true   // focus moved into Notes while the card was up
            _ = rig.key(TKey.ret)
            rig.finishWrite("Captured target answer.")
            let entries = rig.store.all()
            check("oneshot target: Notes becoming key during the card cannot redirect the captured foreign selection",
                  rig.capturedTargets.count == 1
                    && rig.capturedTargets[0].label == "captured foreign field A"
                    && rig.capturedTargets[0].text == "Captured target answer."
                    && rig.notes.activeInserted.isEmpty && rig.notes.delivered.isEmpty)
            check("oneshot target: the captured foreign landing records its one History entry with the answer",
                  entries.count == 1 && entries[0].status == "done"
                    && entries[0].text == "Captured target answer."
                    && entries[0].askBack?.questions.first?.answer == "Friday")
        }
        do {
            // Esc on the card: the agent decides, one write, the normal landing.
            Settings.askBackEnabled = true
            let rig = TraceRig(); defer { rig.close() }
            rig.optionP(traceTranscript, level: .tighten,
                        resolution: .pinned(.codex("gpt-trace")), noteId: "note-esc")
            rig.answerReview()
            check("oneshot trace: Esc on an Option+P card is swallowed and writes with the agent deciding",
                  rig.key(TKey.esc) && rig.writes.count == 1
                    && rig.writes[0].request.systemPrompt.contains(AskBackAnswersBlock.noAnswer))
            rig.finishWrite("Decided by the agent.")
            check("oneshot trace: the agent-decided Option+P write lands once at the captured target",
                  rig.notes.delivered.count == 1
                    && rig.notes.delivered[0].noteId == "note-esc"
                    && rig.notes.delivered[0].text == "Decided by the agent."
                    && rig.hook.finals.isEmpty
                    && rig.store.all().first?.askBack?.questions.first?.how == AskBackAnswerHow.agentDecided.rawValue)
        }
        do {
            // The four no-review cases: local route, Cleanup level, 49 words, ask-back off.
            Settings.askBackEnabled = true
            let local = TraceRig(); defer { local.close() }
            local.optionP(traceTranscript, level: .tighten,
                          resolution: .pinned(.local("local-trace")), noteId: "note-local")
            check("oneshot trace: a local Option+P route never reviews and writes at once",
                  local.reviews.isEmpty && local.writes.count == 1 && local.ctl.traceAskFlow == nil)
            local.finishWrite("Local landed.")
            check("oneshot trace: the local write still lands through Option+P's normal path",
                  local.notes.delivered.count == 1
                    && local.notes.delivered[0].noteId == "note-local"
                    && local.notes.delivered[0].text == "Local landed."
                    && local.store.all().first?.askBack == nil)

            let cleanup = TraceRig(); defer { cleanup.close() }
            cleanup.optionP(traceTranscript, level: .cleanup,
                            resolution: .pinned(.claude("claude-trace-model")), noteId: "note-cleanup")
            check("oneshot trace: Cleanup picked on Option+P never reviews",
                  cleanup.reviews.isEmpty && cleanup.writes.count == 1 && cleanup.ctl.traceAskFlow == nil)
            cleanup.finishWrite("Cleanup landed.")

            let short = TraceRig(); defer { short.close() }
            let words49 = (1...49).map { "selected\($0)" }.joined(separator: " ")
            short.optionP(words49, level: .summarize,
                          resolution: .pinned(.claude("claude-trace-model")), noteId: "note-49")
            check("oneshot trace: 49 selected words never review",
                  short.reviews.isEmpty && short.writes.count == 1 && short.ctl.traceAskFlow == nil)
            short.finishWrite("Short landed.")

            Settings.askBackEnabled = false
            let off = TraceRig(); defer { off.close() }
            off.optionP(traceTranscript, level: .summarize,
                        resolution: .pinned(.claude("claude-trace-model")), noteId: "note-off")
            check("oneshot trace: ask-back off never reviews even on a long selection",
                  off.reviews.isEmpty && off.writes.count == 1 && off.ctl.traceAskFlow == nil)
            off.finishWrite("Off landed.")
            Settings.askBackEnabled = true
        }
        do {
            // Review timeout: no card, one write with no answers block.
            Settings.askBackEnabled = true
            let rig = TraceRig(); defer { rig.close() }
            rig.optionP(traceTranscript, level: .tighten,
                        resolution: .pinned(.claude("claude-trace-model")), noteId: "note-timeout")
            check("oneshot trace: the timeout case starts the review and no card", rig.reviews.count == 1 && rig.card.shown.isEmpty)
            rig.clock.advance(by: 90); traceSettle()
            check("oneshot trace: a timed-out review writes once with no questions and opens no card",
                  rig.card.shown.isEmpty && rig.writes.count == 1
                    && rig.writes[0].request.systemPrompt.contains("already answered") == false)
            rig.finishWrite("Timeout landed.")
            check("oneshot trace: the timed-out review's write lands normally",
                  rig.notes.delivered.count == 1
                    && rig.notes.delivered[0].noteId == "note-timeout"
                    && rig.notes.delivered[0].text == "Timeout landed."
                    && rig.ctl.traceAskFlow?.phase == .finished)
        }
        do {
            // A right-Option hold on an Option+P card: the card closes, the latch drops at once, the old
            // write becomes a detached save-only job (agent decides, History only, no landing, no HUD).
            Settings.askBackEnabled = true
            let rig = TraceRig(); defer { rig.close() }
            rig.optionP(traceTranscript, level: .tighten,
                        resolution: .pinned(.claude("claude-trace-model")), noteId: "note-hold")
            rig.answerReview()
            let hidesBefore = rig.card.hides
            rig.pressDown(); rig.clock.advance(by: 0.6); traceSettle()
            check("oneshot trace hold: the hold closes the card, starts the new take and releases the Option+P latch at once",
                  rig.card.hides > hidesBefore && !rig.hotkey.askCardActive && !rig.ctl.traceOneShotBusy
                    && rig.state == "recording" && rig.newTakeStates == ["idle"]
                    && rig.ctl.traceParkedFlow?.phase == .parked && rig.writes.isEmpty)
            let hudBeforeRelease = rig.hud.log.count
            rig.release()
            check("oneshot trace hold: the release detaches the old take's one write with the agent deciding",
                  rig.writes.count == 1 && rig.ctl.traceParkedFlow == nil
                    && rig.writes[0].request.systemPrompt.contains(AskBackAnswersBlock.noAnswer))
            let hudBeforeDetached = rig.hud.log.count
            rig.writes.last?.done(.ok("Detached selection.")); traceSettle()
            check("oneshot trace hold: the detached Option+P write touches no HUD, lands nowhere and is not held for a paste",
                  rig.hud.log.count == hudBeforeDetached && rig.notes.delivered.isEmpty && rig.hook.finals.isEmpty
                    && rig.heldCount() == 0 && !rig.ctl.traceOneShotBusy)
            let entries = rig.store.all()
            check("oneshot trace hold: History has the detached result, status done, with the open question marked new take",
                  entries.count == 1 && entries[0].status == "done" && entries[0].text == "Detached selection."
                    && entries[0].askBack?.questions.first?.how == AskBackAnswerHow.newTake.rawValue)
            check("oneshot trace hold: the parked new take still ended on its own (nothing heard), not torn down by the job",
                  rig.state == "idle" && rig.toasts.contains("toast:Nothing heard") && hudBeforeRelease < hudBeforeDetached)
        }

        print(check.summaryLine(prefix: "[askback-controller-selftest]"))
        return check.passed
    }
}
