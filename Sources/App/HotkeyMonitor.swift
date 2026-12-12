import Cocoa
import CoreGraphics

/// Global key listener via a CGEventTap. The grammar is now fully **data-driven** by a `HotkeyMap`
/// (ADR 0003 — the fixed-grammar invariant is retired): hold the wakeup key, tap a chord key.
///   - The **wakeup** may be a modifier (default right-Option, tracked via the device flag) OR a
///     regular key (tracked via keyDown/keyUp and *consumed* — it can no longer type while held).
///   - Each **chord** fires its command while the wakeup is held and is swallowed so the bare key
///     never types. Chords are regular keys by default but may also be modifiers.
/// A **capture** mode (used by the Settings rebinding table) swallows the next key press and reports
/// it as a `KeySpec` instead of running any command — so binding a key never triggers a dictation.
/// Capture arms only once no key is down and no take or ask card is active, and reports only once every
/// key is up again, so a rebind never happens under a held press. Until it arms, keys act as if nothing had
/// been asked. A press that began inside a capture stays the capture's until it ends, even after a cancel.
/// Requires Input Monitoring + Accessibility.
final class HotkeyMonitor {
    private struct ModalPicker {
        let active: Bool
        let onLeft: (() -> Void)?
        let onRight: (() -> Void)?
        let onCommit: (() -> Void)?
        let onCancel: (() -> Void)?
    }

    /// The binding map in force. Assign a new one (then nothing else) to apply a rebind; reads are lock-free on
    /// the main thread where the tap callback dispatches. Assign while keys may be down only through `whenClear`.
    var map = HotkeyMap.defaults()

    var onRightOptionDown: (() -> Void)?   // wakeup down
    var onRightOptionUp: (() -> Void)?     // wakeup up

    /// Single sink for every built-in chord command. `fire()` forwards the matched `HotkeyCommand` here
    /// instead of through one bespoke closure per command; the controller switches on it once. Adding a
    /// built-in hotkey no longer touches this file - it is a new `HotkeyCommand` case (HotkeyMap) plus one
    /// dispatch arm in the controller (review item 3).
    var onCommand: ((HotkeyCommand) -> Void)?

    /// User-defined custom-mode chords, matched after the built-in map. Snapshot of (id, spec) refreshed
    /// alongside `map` on `reloadHotkeys`. Conflict detection keeps these disjoint from the built-in keys,
    /// so at most one of `map`/`customChords` matches a given press.
    var customChords: [(id: String, spec: KeySpec)] = []
    /// Sink for a matched custom-mode chord (the mode's id). The controller resolves it to the descriptor
    /// and runs it through the shared one-shot engine.
    var onCustomCommand: ((String) -> Void)?

    /// Rebinding capture (Settings Hotkeys tab). While `captureActive`, the tap swallows the next key
    /// press and reports it instead of running any command — Escape cancels. `beginCapture` arms it once clear.
    private(set) var captureActive = false
    /// What waits for the gate (`runIfClear`): arming a capture, delivering a captured key, or a Settings restore.
    private var onClear: (() -> Void)?
    private var clearTimer: Timer?
    /// Restores waiting for the gate, in the order asked. A recording request drops them.
    private var waitingRestores: [() -> Void] = []
    /// Keys whose press a capture (or the wakeup, ahead of the gate) swallowed: their repeats and release never
    /// reach anything else. Outlives a cancel.
    private var swallowedByCapture: Set<Int64> = []
    /// Modifiers that went down inside a capture and have not come up: not a wakeup press. Outlives a cancel.
    private var modifiersFromCapture: Int64 = 0
    /// The keyboard as the system has it now, not as the tap last saw it: a release can be lost. Either state
    /// table counts, so a press the tap itself swallowed still reads as down.
    var readKeyDown: (CGKeyCode) -> Bool = {
        CGEventSource.keyState(.combinedSessionState, key: $0) || CGEventSource.keyState(.hidSystemState, key: $0)
    }
    var readModifierFlags: () -> CGEventFlags = {
        CGEventFlags(rawValue: CGEventSource.flagsState(.combinedSessionState).rawValue
                        | CGEventSource.flagsState(.hidSystemState).rawValue)
    }
    /// Caps Lock is a lock, not a held modifier: neither its flag nor its key holds the gate.
    private static let capsLockKeyCode: CGKeyCode = 57
    private static let heldModifierFlags: UInt64 = UInt64(KeyNaming.allModifierBits)
        | CGEventFlags.maskShift.rawValue | CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskCommand.rawValue | CGEventFlags.maskSecondaryFn.rawValue
    private var onKeyCaptured: ((KeySpec) -> Void)?
    private var onCaptureCancelled: (() -> Void)?
    /// The shift bit pressed during a capture but not yet committed (see `handleCapture`): shift doubles as a
    /// chord qualifier, so capture waits to see whether a key follows it (⇧key) or it is released alone (Shift
    /// itself as the chord). Nil whenever no capture is in flight.
    private var pendingShiftMask: Int64?
    /// The device shift bits (left + right), the only modifiers that also act as a chord qualifier.
    private static let shiftMasks: Int64 = 0x04 | 0x02
    /// Real Return/Enter key-downs from the user (own synthetic events never reach this).
    static var realReturnCount = 0

    /// A/B picker (cleanup-suspect guard) navigation. While `abPickerActive`, the tap swallows the
    /// arrow / Return / Escape keys and routes them here instead of letting them reach the focused
    /// field — so the picker is keyboard-driven without ever stealing focus from the user's text field
    /// (the chosen text then pastes straight back into that still-focused field).
    var abPickerActive = false
    var onABLeft: (() -> Void)?
    var onABRight: (() -> Void)?
    var onABCommit: (() -> Void)?
    var onABCancel: (() -> Void)?

    /// Cleanup-selection level picker. Same keyboard-over-the-tap pattern as the A/B picker but for the
    /// 3-level Cleanup / Tighten / Summarize pick: while `levelPickerActive`, the tap swallows the
    /// arrow / Return / Escape keys and routes them here, so the user's text field keeps focus and the
    /// transformed text pastes straight back into it. The two pickers are never up simultaneously.
    var levelPickerActive = false
    var onLevelLeft: (() -> Void)?
    var onLevelRight: (() -> Void)?
    var onLevelCommit: (() -> Void)?
    var onLevelCancel: (() -> Void)?

    /// The point-of-use install offer (B13/B14). Same keyboard-over-the-tap pattern as the two pickers
    /// above, and for a sharper reason: this panel appears immediately after a raw transcript has been
    /// pasted into the user's document, so taking key focus would leave their next keystroke going
    /// somewhere they did not expect.
    var installOfferActive = false
    var onInstallOfferLeft: (() -> Void)?
    var onInstallOfferRight: (() -> Void)?
    var onInstallOfferCommit: (() -> Void)?
    var onInstallOfferCancel: (() -> Void)?

    /// One-shot clipboard restore for the click-away delivery fallback. When a dictation can't reach a
    /// field it is parked on the clipboard; while `pasteRestoreArmed` the tap OBSERVES (never swallows)
    /// the next Cmd+V and reports it, so the controller can snap the clipboard back to its pre-dictation
    /// contents once the paste has landed.
    var pasteRestoreArmed = false
    var onPasteWhileArmed: (() -> Void)?

    /// Take controls (notes-bullseye BT5). While `takeActive` (a dictation take is recording / locked / in its
    /// final processing) the tap swallows wakeup+Esc and routes it to `onCancelTake`, so wakeup+Esc aborts the
    /// in-progress take instead of reaching the focused app. When no take is active, or the wakeup is not held,
    /// Escape passes through as a normal key. Mirrored from the controller's `setActive`. The transient pickers
    /// above take Escape priority (their blocks run first), so an Esc during the A/B / level pick cancels the
    /// pick, not the whole take.
    /// DictationController.State mirrors the lifecycle split, but this flag — not that enum — gates Esc here.
    var takeActive = false
    var onCancelTake: (() -> Void)?

    /// VDASK-3 ask-back. `askCardActive`: a question card is up. The tap then swallows up / down / Return / Esc
    /// (wakeup+Esc too) and routes them to `onAskBackKey`, and sends the wakeup key's press and release to
    /// `onAskCardOptionDown` / `onAskCardOptionUp` (tap counting and hold detection live in `AskBackFlow`)
    /// instead of `onRightOptionDown` / `onRightOptionUp`. `askReviewActive`: the review call is running; only
    /// plain Esc is taken (it skips the review). With both false nothing here swallows or reroutes anything.
    var askCardActive = false
    var askReviewActive = false
    var onAskBackKey: ((AskBackKeyAction) -> Void)?
    var onAskCardOptionDown: (() -> Void)?
    var onAskCardOptionUp: (() -> Void)?
    /// VDASK-4 voice answer. The `/` key (keycode 44, Shift allowed) is taken only while `askCardActive`: its
    /// press and release go to `onAskVoiceKey(down)` and the key never types. A release is taken only when its
    /// press was, so no `/` is ever half-delivered. With no card up the key is never touched.
    var onAskVoiceKey: ((Bool) -> Void)?
    static let slashKeyCode: Int64 = 44
    private var askVoiceKeyTaken = false
    /// A taken press the tap timeout released early: its autorepeats and keyUp are still swallowed.
    private var askVoiceReleasedEarly = false

    private(set) var wakeupHeld = false
    /// Set true once a regular-key wakeup's keyDown latched, so autorepeat keyDowns are swallowed
    /// silently and only the first one fires `onRightOptionDown`.
    private var regularWakeupLatched = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var sawAnyEvent = false

    /// Running snapshot of the known device-modifier bits currently set, so a flagsChanged can tell a
    /// NEW press (for a modifier chord or a capture) from a release or a still-held modifier.
    private var currentModifierBits: Int64 = 0

    // Fixed picker / paste navigation keys (NOT rebindable — they drive transient panels).
    private let vKeyCode: Int64 = 9           // Cmd+V, observed for one-shot clipboard restore
    private let leftArrowKeyCode: Int64 = 123
    private let rightArrowKeyCode: Int64 = 124
    private let returnKeyCode: Int64 = 36
    private let escapeKeyCode: Int64 = 53

    func start() -> Bool {
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)   // needed to release a regular-key wakeup
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                let me = Unmanaged<HotkeyMonitor>.fromOpaque(refcon!).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// Force the tap back on (e.g. after the Mac wakes, where the system may have disabled it).
    func reEnable() {
        guard let tap = tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        Log.write("tap re-enabled")
    }

    // MARK: capture (rebinding)

    /// Ask to record the next key press: it is reported via `onCapture` (or `onCancel` on Escape while recording)
    /// instead of running a command. Safe to call from the main thread (the Settings UI). Replaces any prior request.
    /// `onWaiting(true)` means a key is down or a take or card is active; `onWaiting(false)` means recording.
    func beginCapture(onWaiting: @escaping (Bool) -> Void = { _ in },
                      onCapture: @escaping (KeySpec) -> Void, onCancel: @escaping () -> Void) {
        cancelCapture()
        onKeyCaptured = onCapture
        request(onWaiting: { onWaiting(true) }, onCancel: onCancel) { [unowned self] in
            captureActive = true
            onWaiting(false)
        }
    }

    /// Run a restore once no key or modifier is down and no take or ask card is active: now if that is already so,
    /// else after `onWaiting`. `cancelCapture` drops it. Replaces a recording; restores already waiting run first.
    func whenClear(onWaiting: () -> Void, onCancel: @escaping () -> Void, _ restore: @escaping () -> Void) {
        let earlier = waitingRestores
        cancelCapture()
        waitingRestores = earlier + [restore]
        request(onWaiting: onWaiting, onCancel: onCancel) { [unowned self] in
            let restores = waitingRestores
            waitingRestores = []
            restores.forEach { $0() }
        }
    }

    private func request(onWaiting: () -> Void, onCancel: @escaping () -> Void, _ action: @escaping () -> Void) {
        onCaptureCancelled = onCancel
        holdUntilClear(action)
        runIfClear()
        if onClear != nil { onWaiting() }
    }

    func cancelCapture() {
        captureActive = false
        onClear = nil
        waitingRestores = []
        clearTimer?.invalidate()
        clearTimer = nil
        onKeyCaptured = nil
        onCaptureCancelled = nil
        pendingShiftMask = nil
    }

    /// The timer covers what no key event announces: a take or card ending, and a release the tap never got.
    private func holdUntilClear(_ action: @escaping () -> Void) {
        onClear = action
        clearTimer?.invalidate()
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.runIfClear() }
        RunLoop.main.add(timer, forMode: .common)
        clearTimer = timer
    }

    /// The gate. Never called from inside the tap callback.
    private func runIfClear() {
        guard let action = onClear, !takeActive, !askCardActive, !askReviewActive, !anythingHeld() else { return }
        onClear = nil
        clearTimer?.invalidate()
        clearTimer = nil
        forgetHeldKeys()
        action()
    }

    private func anythingHeld() -> Bool {
        if readModifierFlags().rawValue & Self.heldModifierFlags != 0 { return true }
        return (0..<CGKeyCode(128)).contains { $0 != Self.capsLockKeyCode && readKeyDown($0) }
    }

    /// Every key is physically up, so anything still latched lost its release.
    /// Its key-up may still be on the way to the tap, so a swallowed press keeps its key-up swallowed.
    private func forgetHeldKeys() {
        if regularWakeupLatched { swallowedByCapture.insert(map.wakeup.code) }
        if askVoiceKeyTaken || askVoiceReleasedEarly { swallowedByCapture.insert(Self.slashKeyCode) }
        if wakeupHeld { releaseWakeup() }
        currentModifierBits = 0
        modifiersFromCapture = 0
        releaseAskVoiceKeyIfTaken()
        askVoiceReleasedEarly = false
    }

    // MARK: tap

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if !sawAnyEvent { sawAnyEvent = true; Log.write("tap: first event received (type=\(type.rawValue))") }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Log.write("tap DISABLED (\(type == .tapDisabledByTimeout ? "timeout" : "userInput")) — re-enabling")
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
            releaseAskVoiceKeyIfTaken()      // the keyUp of a held `/` may have been lost with the tap
            modifiersFromCapture &= Int64(bitPattern: readModifierFlags().rawValue)
            return Unmanaged.passUnretained(event)
        }

        // A waiting action looks again once this event has been handled.
        if onClear != nil { DispatchQueue.main.async { self.runIfClear() } }

        let own = SyntheticKeystroke.isOwn(event)
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        // A captured modifier is forgotten once any key event shows it up: its own release may have been lost.
        // Our own events carry the flags we gave them, not the keyboard's.
        if !own { modifiersFromCapture &= Int64(bitPattern: event.flags.rawValue) }
        if !own, type == .keyUp, swallowedByCapture.remove(code) != nil { return nil }
        if !own, type == .keyDown, swallowedByCapture.contains(code) {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
            swallowedByCapture.remove(code)          // a fresh press: the release was lost
        }

        // Rebinding capture takes absolute priority so binding a key never starts a dictation.
        if captureActive {
            if own {
                return Unmanaged.passUnretained(event)
            }
            return handleCapture(type: type, event: event)
        }

        if type == .flagsChanged {
            return handleFlagsChanged(event)
        }
        if type == .keyUp {
            if SyntheticKeystroke.isOwn(event) {
                return Unmanaged.passUnretained(event)
            }
            // Only meaningful for a regular-key wakeup release.
            if takeAskVoiceKey(keyCode: event.getIntegerValueField(.keyboardEventKeycode), down: false,
                               modifiersClear: true) { return nil }
            let w = map.wakeup
            if !w.isModifier, event.getIntegerValueField(.keyboardEventKeycode) == w.code, wakeupHeld {
                Log.write("wakeup (regular) UP")
                releaseWakeup()
                return nil   // consumed
            }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown {
            return handleKeyDown(event)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChanged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let bits = Int64(bitPattern: UInt64(event.flags.rawValue)) & KeyNaming.allModifierBits
        let newlySet = bits & ~currentModifierBits
        defer { currentModifierBits = bits }

        let w = map.wakeup
        // Wakeup held-state when the wakeup is a modifier.
        if w.isModifier {
            let held = (bits & ~modifiersFromCapture & w.code) != 0
            if held != wakeupHeld {
                Log.write("wakeup (mod) \(held ? "DOWN" : "UP")")
                wakeupHeld = held
                fireWakeup(down: held)
            }
        }
        // Modifier-as-chord: a newly-pressed modifier (other than the wakeup) while the wakeup is held.
        if wakeupHeld, newlySet != 0 {
            for (mask, _) in KeyNaming.modifiers where (newlySet & mask) != 0 {
                if w.isModifier && mask == w.code { continue }
                if let c = map.command(forModifierMask: mask) {
                    Log.write("chord (mod 0x\(String(mask, radix: 16))) -> \(c.rawValue)")
                    fire(c)
                    break
                }
                if let id = customChords.first(where: { $0.spec.isModifier && $0.spec.code == mask })?.id {
                    Log.write("chord (mod 0x\(String(mask, radix: 16))) -> custom \(id)")
                    fireCustom(id)
                    break
                }
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // One-shot clipboard restore: observe (never swallow) the next Cmd+V after a click-away
        // clipboard park, so the controller can restore the prior clipboard once the paste lands.
        if pasteRestoreArmed, keyCode == vKeyCode, event.flags.contains(.maskCommand) {
            pasteRestoreArmed = false
            DispatchQueue.main.async { self.onPasteWhileArmed?() }
            // fall through and pass the event so the paste itself still happens
        }

        if SyntheticKeystroke.isOwn(event) {
            return Unmanaged.passUnretained(event)
        }
        if keyCode == returnKeyCode || keyCode == 76 { HotkeyMonitor.realReturnCount += 1 }

        let f = event.flags
        let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // The wakeup is never a card key: not `/` here, not Return or an arrow in `takeAskBackKey`.
        if !isRegularWakeup(keyCode), takeAskVoiceKey(keyCode: keyCode, down: true,
                           modifiersClear: Self.askVoiceModifiersClear(command: f.contains(.maskCommand),
                                                                       control: f.contains(.maskControl),
                                                                       option: f.contains(.maskAlternate)),
                           autorepeat: autorepeat) { return nil }
        if keyTakenBeforeWakeup(keyCode: keyCode, wakeupDown: wakeupDown(for: f),
                                optionHeld: f.contains(.maskAlternate)) { return nil }

        let w = map.wakeup
        // Regular-key wakeup: latch on its keyDown (swallow autorepeat), fire once.
        if !w.isModifier, keyCode == w.code {
            if !regularWakeupLatched {
                regularWakeupLatched = true
                wakeupHeld = true
                Log.write("wakeup (regular) DOWN")
                fireWakeup(down: true)
            }
            return nil   // consumed — a regular wakeup key never types while the app runs
        }

        // Chords: while the wakeup is held, a regular chord key fires its command and is swallowed. The shift
        // state is read from the live event because a chord may be SHIFT-QUALIFIED (Option+Shift+N reveal),
        // which is a different binding from the same key unshifted (Option+N).
        if wakeupHeld, let hit = resolveChord(keyCode: keyCode, shiftHeld: event.flags.contains(.maskShift)) {
            switch hit {
            case .builtIn(let c):
                guard HotkeyMap.shouldDispatchChord(c, autorepeat: autorepeat) else { return nil }
                Log.write("chord (key \(keyCode)) -> \(c.rawValue)")
                fire(c)
            case .custom(let id):
                Log.write("chord (key \(keyCode)) -> custom \(id)")
                fireCustom(id)
            }
            return nil   // swallow so the bare key never types into the field
        }
        return Unmanaged.passUnretained(event)
    }

    /// The first three key steps of the tap, in priority order; true means the key is swallowed. Internal so the
    /// headless controller trace test can drive the routing without a CGEvent tap.
    func keyTakenBeforeWakeup(keyCode: Int64, wakeupDown: Bool, optionHeld: Bool = false) -> Bool {
        // Transient pickers take priority over take-cancel and normal hotkeys. Matching navigation
        // keys are swallowed so they never reach the focused field.
        if dispatchModalPickerKey(keyCode) { return true }

        // An Option that is not the wakeup is no key of ours: that Esc is the focused app's. It is neither a cancel
        // nor a plain Esc (which would skip a review or decide a card).
        if keyCode == escapeKeyCode, optionHeld, !wakeupDown { return false }

        // VDASK-3: the ask-back card (and, for plain Esc, the review wait). Nothing is taken when neither is up.
        if takeAskBackKey(keyCode: keyCode, wakeupDown: wakeupDown) { return true }

        // BT5: wakeup+Esc aborts an in-progress take. Only while a take is active (recording / locked / final
        // processing) AND the configured wakeup is held; otherwise Esc is a normal key and passes through. Placed AFTER the
        // picker blocks so an Esc during the A/B / level pick cancels the pick (handled above), not the whole take.
        if NotesUndoLogic.escapeAborts(keyCode: keyCode, wakeupDown: wakeupDown, isTakeActive: takeActive) {
            DispatchQueue.main.async { self.onCancelTake?() }
            return true   // swallow so Esc never reaches the focused app while a take is being canceled
        }
        return false
    }

    /// The ask-back key step of the tap: true means the key is swallowed (and the action is sent to the flow on
    /// main); false means it passes on to the normal handling untouched. Internal for the trace test.
    func takeAskBackKey(keyCode: Int64, wakeupDown: Bool) -> Bool {
        guard !isRegularWakeup(keyCode),
              let action = AskBackKeyRouter.route(keyCode: keyCode, wakeupDown: wakeupDown,
                                                  cardUp: askCardActive, reviewing: askReviewActive) else { return false }
        DispatchQueue.main.async { self.onAskBackKey?(action) }
        return true
    }

    private func isRegularWakeup(_ keyCode: Int64) -> Bool {
        !map.wakeup.isModifier && keyCode == map.wakeup.code
    }

    private func releaseWakeup() {
        wakeupHeld = false
        regularWakeupLatched = false
        fireWakeup(down: false)
    }

    /// Whether the CONFIGURED wakeup is down for a key event carrying `flags`: the one modifier of ViddyDictate's
    /// own key controls. `wakeupHeld` is the tracked state and tells left from right. A modifier wakeup must also
    /// still show in the event's own flags: its release can be lost (tap timeout, rebinding capture), and a stale
    /// `wakeupHeld` must not turn a plain Esc into a cancel. A regular-key wakeup has only the tracked state.
    func wakeupDown(for flags: CGEventFlags) -> Bool {
        guard wakeupHeld else { return false }
        guard map.wakeup.isModifier, let family = Self.modifierFamily(deviceMask: map.wakeup.code) else { return true }
        return flags.contains(family)
    }

    /// The side-less flag that goes with a `KeyNaming.modifiers` device mask.
    private static func modifierFamily(deviceMask: Int64) -> CGEventFlags? {
        switch deviceMask {
        case 0x40, 0x20:   return .maskAlternate
        case 0x10, 0x08:   return .maskCommand
        case 0x2000, 0x01: return .maskControl
        case 0x04, 0x02:   return .maskShift
        case 0x800000:     return .maskSecondaryFn
        default:           return nil
        }
    }

    // BEGIN askvoice-step (the Linux oracle cuts this region out and runs it)
    /// Whether `/` may start a voice answer: Command, Control or Option held means the key is somebody's shortcut
    /// (Cmd+/ toggles comments, Option+/ types a symbol) and passes. Shift alone is clear (`?`), as is no modifier.
    static func askVoiceModifiersClear(command: Bool, control: Bool, option: Bool) -> Bool {
        !command && !control && !option
    }

    /// The `/` step of the tap: true means the key is swallowed. A press is taken only while a card is up and with
    /// no Command, Control or Option held. A press that was taken stays taken: its autorepeat and its release are
    /// swallowed whatever the card or the modifiers are by then, so a card that closes under a held `/` (the 60 s
    /// cap, a transcript that answers the last card) or an Option pressed mid-hold never lets a `/` or a symbol
    /// type into the focused app. A fresh (non-autorepeat) press while the flag is still set means the earlier
    /// release was lost: the pairing is reset first (the flow is told the old press ended). Internal for the trace test.
    func takeAskVoiceKey(keyCode: Int64, down: Bool, modifiersClear: Bool, autorepeat: Bool = false) -> Bool {
        guard keyCode == Self.slashKeyCode else { return false }
        if down {
            if askVoiceKeyTaken {
                if autorepeat { return true }
                releaseAskVoiceKeyIfTaken()              // a lost release: close the old press, then look at this one
                askVoiceReleasedEarly = false            // (this press is new; the old one's swallow ends here)
            } else if askVoiceReleasedEarly {
                if autorepeat { return true }            // the rest of a press the tap timeout already released
                askVoiceReleasedEarly = false            // a fresh press: the old physical press is over
            } else if autorepeat {
                return false                             // the repeat of a press the app already got
            }
            guard askCardActive, modifiersClear else { return false }
            askVoiceKeyTaken = true
            askVoiceSend(true)
            return true
        }
        if askVoiceKeyTaken {
            askVoiceKeyTaken = false
            askVoiceSend(false)
            return true
        }
        if askVoiceReleasedEarly {                       // the keyUp of a press already released: swallowed, no second release
            askVoiceReleasedEarly = false
            return true
        }
        return false
    }

    /// The tap was disabled (timeout or user input) or the pairing was lost: a taken `/` press whose release may
    /// never arrive ends here, so the flow stops and transcribes (or discards) as it does on a release. The
    /// physical key may still be down, so the rest of that press (autorepeats, keyUp) stays swallowed: only its
    /// keyUp or a fresh non-autorepeat `/` press ends that.
    func releaseAskVoiceKeyIfTaken() {
        guard askVoiceKeyTaken else { return }
        askVoiceKeyTaken = false
        askVoiceReleasedEarly = true
        askVoiceSend(false)
    }
    // END askvoice-step

    private func askVoiceSend(_ down: Bool) {
        DispatchQueue.main.async { self.onAskVoiceKey?(down) }
    }

    /// The wakeup key went down or up. While a card is up the press belongs to the card (decided now, on the tap
    /// thread, so a press that starts a card gesture is always released into the same gesture).
    /// Internal so the headless controller trace test can drive the routing without a CGEvent tap.
    func fireWakeup(down: Bool) {
        let toCard = askCardActive
        DispatchQueue.main.async {
            if toCard { down ? self.onAskCardOptionDown?() : self.onAskCardOptionUp?() }
            else { down ? self.onRightOptionDown?() : self.onRightOptionUp?() }
        }
    }

    private enum ChordHit {
        case builtIn(HotkeyCommand)
        case custom(String)
    }

    /// Resolve a regular chord keyDown to the command (or custom mode) it fires, in two passes.
    ///
    /// **Pass 1 — exact.** When Shift is held, a binding explicitly qualified with Shift wins. This is what
    /// lets Option+Shift+N reach the bullseye reveal while Option+N still sets/arms.
    /// **Pass 2 — unshifted.** Otherwise fall back to the plain binding for that keycode. This is what keeps
    /// every pre-existing chord behaving exactly as before: nothing claims Shift+P, so right-Option+Shift+P
    /// still fires Cleanup selection, as it always did.
    ///
    /// Built-ins are checked before custom modes within each pass, matching the pre-shift precedence (conflict
    /// detection keeps the two namespaces disjoint, so at most one can match anyway).
    private func resolveChord(keyCode: Int64, shiftHeld: Bool) -> ChordHit? {
        if shiftHeld {
            if let c = map.command(forKeyCode: keyCode, shift: true) { return .builtIn(c) }
            if let id = customChord(forKeyCode: keyCode, shift: true) { return .custom(id) }
        }
        if let c = map.command(forKeyCode: keyCode, shift: false) {
            // Recent dictations is plain right-Option+H only (Ben, 2026-11-07): a Shift chord never falls back
            // to it, so right-Option+Shift+H reaches History instead of firing the plain-H pop-up.
            if shiftHeld && (c == .recentDictations || c == .recentClipboard) { return nil }
            return .builtIn(c)
        }
        if let id = customChord(forKeyCode: keyCode, shift: false) { return .custom(id) }
        return nil
    }

    private func customChord(forKeyCode keyCode: Int64, shift: Bool) -> String? {
        customChords.first { !$0.spec.isModifier && $0.spec.code == keyCode && $0.spec.shift == shift }?.id
    }

    /// Route transient picker keys in declared priority order. A/B intentionally wins if both
    /// pickers are ever active despite their normal mutual-exclusion invariant.
    func dispatchModalPickerKey(_ keyCode: Int64) -> Bool {
        let pickersInPriorityOrder = [
            ModalPicker(
                active: abPickerActive,
                onLeft: onABLeft,
                onRight: onABRight,
                onCommit: onABCommit,
                onCancel: onABCancel
            ),
            ModalPicker(
                active: levelPickerActive,
                onLeft: onLevelLeft,
                onRight: onLevelRight,
                onCommit: onLevelCommit,
                onCancel: onLevelCancel
            ),
            // Last in priority. The offer only ever appears after a flow has finished and released the
            // stage, so it cannot be up at the same time as either picker; declaring it last means that
            // if the invariant were ever broken, the in-flight transform's pick still wins.
            ModalPicker(
                active: installOfferActive,
                onLeft: onInstallOfferLeft,
                onRight: onInstallOfferRight,
                onCommit: onInstallOfferCommit,
                onCancel: onInstallOfferCancel
            ),
        ]

        for picker in pickersInPriorityOrder where picker.active {
            switch keyCode {
            case leftArrowKeyCode:
                DispatchQueue.main.async { picker.onLeft?() }
                return true
            case rightArrowKeyCode:
                DispatchQueue.main.async { picker.onRight?() }
                return true
            case returnKeyCode:
                DispatchQueue.main.async { picker.onCommit?() }
                return true
            case escapeKeyCode:
                DispatchQueue.main.async { picker.onCancel?() }
                return true
            default:
                continue
            }
        }
        return false
    }

    private func handleCapture(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Captured and waiting for the release: nothing pressed now changes it, and no regular key types.
        if onClear != nil {
            if type == .flagsChanged {
                noteCaptureModifiers(Int64(bitPattern: UInt64(event.flags.rawValue)) & KeyNaming.allModifierBits)
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                swallowedByCapture.insert(event.getIntegerValueField(.keyboardEventKeycode))
                return nil
            }
            return Unmanaged.passUnretained(event)   // a key-up of a press the app already has
        }
        if type == .flagsChanged {
            let bits = Int64(bitPattern: UInt64(event.flags.rawValue)) & KeyNaming.allModifierBits
            let newlySet = bits & ~currentModifierBits
            noteCaptureModifiers(bits)
            // Shift is DEFERRED, every other modifier commits on the spot. Shift is the one modifier that is
            // also a chord QUALIFIER (Option+Shift+N), so committing it the instant it goes down would make a
            // shift-qualified binding uncapturable — the user could never get past pressing Shift. Instead we
            // remember it and wait: a following keyDown becomes ⇧key; releasing Shift on its own (bits back to
            // no shift with no key pressed) commits Shift itself, so binding a bare Shift chord still works.
            let newShift = newlySet & Self.shiftMasks
            if pendingShiftMask == nil, newShift != 0 {
                pendingShiftMask = KeyNaming.modifiers.first { ($0.mask & newShift) != 0 }?.mask
                return Unmanaged.passUnretained(event)
            }
            if let pending = pendingShiftMask, (bits & Self.shiftMasks) == 0 {
                pendingShiftMask = nil
                finishCapture(with: .modifier(mask: pending, label: KeyNaming.modifierLabel(forMask: pending)))
                return Unmanaged.passUnretained(event)
            }
            // A held Shift was the first press: only a regular key joins it.
            for (mask, label) in KeyNaming.modifiers where pendingShiftMask == nil && (newlySet & mask) != 0 {
                let spec = KeySpec.modifier(mask: mask, label: label)
                finishCapture(with: spec)
                break
            }
            return Unmanaged.passUnretained(event)   // modifiers don't type — safe to pass through
        }
        // A key-up reaching here is of a press the app already has (the capture's own are taken in `handle`): it
        // passes, also when the gate armed before the tap got it.
        if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            swallowedByCapture.insert(keyCode)
            if keyCode == escapeKeyCode {
                abandonCapture()
                return nil
            }
            let shift = pendingShiftMask != nil || event.flags.contains(.maskShift)
            let char = unicodeString(from: event)
            let spec = KeySpec.regular(keyCode: keyCode,
                                       label: KeyNaming.regularLabel(keyCode: keyCode, char: char, shift: shift),
                                       shift: shift)
            finishCapture(with: spec)
            return nil   // swallow so the captured key never types
        }
        return Unmanaged.passUnretained(event)
    }

    private func noteCaptureModifiers(_ bits: Int64) {
        modifiersFromCapture = (modifiersFromCapture | (bits & ~currentModifierBits)) & bits
        currentModifierBits = bits
    }

    private func abandonCapture() {
        let cancel = onCaptureCancelled
        cancelCapture()
        DispatchQueue.main.async { cancel?() }
    }

    /// The first press is the capture. It is reported, and so can be applied, only once everything is up.
    private func finishCapture(with spec: KeySpec) {
        let cb = onKeyCaptured
        pendingShiftMask = nil
        holdUntilClear { [unowned self] in
            cancelCapture()
            cb?(spec)
        }
    }

    /// Dispatch a chord command to the single sink (on the main thread, as the rest of the tap does).
    private func fire(_ command: HotkeyCommand) {
        DispatchQueue.main.async { self.onCommand?(command) }
    }

    /// Dispatch a matched custom-mode chord (by id) to its sink (main thread, as the rest of the tap does).
    private func fireCustom(_ id: String) {
        DispatchQueue.main.async { self.onCustomCommand?(id) }
    }

    private func unicodeString(from event: CGEvent) -> String {
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        return length > 0 ? String(utf16CodeUnits: chars, count: length) : ""
    }

#if SELFTEST
    func selfTestHandle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        handle(type: type, event: event)
    }

    func selfTestInstallCustomChord(id: String, keyCode: Int64) {
        customChords.append((id: id, spec: .regular(keyCode: keyCode, label: "self-test")))
    }
#endif
}
