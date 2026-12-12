import Cocoa

// BEGIN askback-toggle-rules
/// VDASK-5: what the HUD's ? button shows and whether it takes a click. A pure function of the ask-back setting,
/// cleanup on/off, the active level and the provider the level's route resolves to (nil: the route is off).
/// Foundation only.
struct AskBackToggleState: Equatable {
    /// False means greyed: the button ignores a click.
    let clickable: Bool
    /// Drawn in the active (bright) colour. Only when the setting is on and it applies to this level.
    let bright: Bool
    /// Drawn dim with an outline: Raw and Cleanup never ask, so the setting does not apply to the next take.
    let outlined: Bool
    let tooltip: String
}

enum AskBackToggleRules {
    static let greyedTooltip = "Ask-back needs Claude or Codex"
    static let onTooltip = "Ask-back on: questions before Tighten and Summarize"
    static let offTooltip = "Ask-back off"

    static func state(enabled: Bool, cleanupOn: Bool, level: AskBackLevel,
                      provider: AskBackProvider?) -> AskBackToggleState {
        guard let provider, provider != .local else {
            return AskBackToggleState(clickable: false, bright: false, outlined: false, tooltip: greyedTooltip)
        }
        let tip = enabled ? onTooltip : offTooltip
        if !cleanupOn || level == .cleanup {
            return AskBackToggleState(clickable: true, bright: false, outlined: true, tooltip: tip)
        }
        return AskBackToggleState(clickable: true, bright: enabled, outlined: false, tooltip: tip)
    }

    /// The setting after a click: flipped when the button is clickable, otherwise unchanged (nil).
    static func settingAfterClick(enabled: Bool, state: AskBackToggleState) -> Bool? {
        state.clickable ? !enabled : nil
    }
}
// END askback-toggle-rules

// MARK: - HUD presenting (vdtpwg4 repair, master ruling item iv)

/// The HUD surface `DictationController` drives, abstracted away from the concrete `HUDPanel` class.
/// JW3 traced a crash to `HUDPanel.init(forTesting:)` itself (`NSTextField.labelWithString` ->
/// AppKit screen registration -> `_RegisterApplication`) in a headless test process with no window-
/// server session -- vdtpwg3's `isHeadlessForTesting` guard around `orderFrontRegardless`/`orderOut`
/// never reached that site, because the crash is in CONSTRUCTING the real AppKit controls
/// (`NSPanel`/`NSTextField`/`NSVisualEffectView`...), not in ordering them on screen. Per the master
/// ruling: "inject a no-op presenter at the TEST HOST level so the REAL HUDPanel class is never
/// instantiated at all." This protocol is that seam -- `DictationController.hud` is typed against it,
/// so a headless test fixture can supply a plain no-op conformer (`NullHUDPresenter`, in
/// `TailCheckSelfTest.swift`) that never touches AppKit, while production's own construction site
/// (`AppDelegate`) still gets the exact real `HUDPanel()` as before. Surface is exactly the methods/
/// properties `DictationController` calls on `hud` today -- no more, no less. The old
/// `isHeadlessForTesting`/`makeHeadlessForTesting()` machinery is removed: it never fixed the crash
/// (construction itself was the crash site, not the ordering calls it guarded) and the master ruling
/// explicitly rules out a "headless-safe HUDPanel that still constructs real AppKit controls."
protocol HUDPresenting: AnyObject {
    var onLock: (() -> Void)? { get set }
    var onStop: (() -> Void)? { get set }
    var onSettings: (() -> Void)? { get set }
    var samplesProvider: (() -> [Float])? { get set }
    var onSetLevel: ((Int) -> Void)? { get set }
    /// VDASK-5: the ? button was clicked. Defaulted below so a conformer that has no such button needs nothing.
    var onToggleAskBack: (() -> Void)? { get set }

    func show()
    func hide()
    func setTakeActive(_ active: Bool)
    func setRecoveryPending(takeID: UUID, pending: Bool)
    func setHotkeyMap(_ map: HotkeyMap)
    func flashModeBadge(glyph: String, label: String)
    func flashCleanupBadge(label: String)
    func setThinking(_ on: Bool)
    func setCleanup(enabled: Bool, level: Int)
    func setArmedMode(glyph: String?)
    func setBullseyeArmed(_ armed: Bool)
    func update(state: String, target: String?, text: String, locked: Bool)
    /// Full-arity requirement (protocol requirements cannot carry default parameter values); the
    /// extension below restores the shorthand call shapes every real call site already uses.
    func toast(_ message: String, duration: TimeInterval, forceFull: Bool, action: (() -> Void)?)
    func answer(_ text: String)
    /// VDASK-5: the ? button's look and whether it takes a click. Defaulted to a no-op below.
    func setAskBackToggle(_ state: AskBackToggleState)
}

extension HUDPresenting {
    var onToggleAskBack: (() -> Void)? { get { nil } set {} }
    func setAskBackToggle(_ state: AskBackToggleState) {}
    /// Mirrors `HUDPanel.toast`'s own defaults so every existing shorthand `hud.toast(...)` call site
    /// (message-only, message+duration, or message+duration+forceFull -- the three shapes real call
    /// sites in `AppDelegate`/`OneShotRegistry` actually use; nothing calls `action:` outside
    /// `HUDPanel` itself) keeps compiling unchanged against the protocol type. Separate, smaller-arity
    /// overloads (not a default-valued redeclaration of the full requirement above) so there is no
    /// ambiguity between the requirement and these conveniences.
    func toast(_ message: String) {
        toast(message, duration: 3.5, forceFull: false, action: nil)
    }
    func toast(_ message: String, duration: TimeInterval) {
        toast(message, duration: duration, forceFull: false, action: nil)
    }
    func toast(_ message: String, duration: TimeInterval, forceFull: Bool) {
        toast(message, duration: duration, forceFull: forceFull, action: nil)
    }
    func toast(_ message: String, duration: TimeInterval, action: (() -> Void)?) {
        toast(message, duration: duration, forceFull: false, action: action)
    }
}

// MARK: - HUD display mode

/// What the HUD is currently showing — HUDPanel's single source of truth for its layout (BUG 1 fix).
/// `relayout()` switches on this EXHAUSTIVELY (compiler-checked, so a new mode can't silently fall through
/// to the full-HUD branch), and every transition (`show`/`toast`/`dismissToast`/`setThinking`/`hide`/
/// `update`) sets it. It replaces the old loose booleans (`thinking`/`toasting`/`toastForceFull` +
/// `panel.isVisible`) that independently drove the layout — the tangle that let a dismissing mid-take
/// toast order the whole HUD off-screen for the rest of an actively-recording take.
enum HUDDisplayMode {
    case pillScope       // the Final-only scope pill: just the oscilloscope
    case pillToast       // the Final-only in-pill status toast: a capsule grown to fit the message
    case fullToast       // a full-box toast: a forced-full / `answer()` toast
    case thinking        // the post-release cleanup-wait spinner
}

/// Logical owners of the one shared thinking ring. Processing and retained-take recovery can overlap,
/// and several retained takes may be pending at once; the HUD still renders one ring until the final
/// owner clears. The take IDs make repeated begin/end signals idempotent instead of reference-counting
/// a duplicate notification twice.
struct HUDThinkingActivity {
    private(set) var processing = false
    private(set) var recoveryTakeIDs: Set<UUID> = []

    var isActive: Bool { processing || !recoveryTakeIDs.isEmpty }

    mutating func setProcessing(_ active: Bool) {
        processing = active
    }

    mutating func setRecovery(takeID: UUID, pending: Bool) {
        if pending {
            recoveryTakeIDs.insert(takeID)
        } else {
            recoveryTakeIDs.remove(takeID)
        }
    }
}

// MARK: - The ? (ask-back) button

/// VDASK-5: the HUD's ask-back toggle, in the same frosted style as Lock and Stop (`GlassButton`, which this
/// file may not change, so the look is repeated here). Bright phosphor when on, dim when off, dim with an
/// outline for Cleanup, and greyed (disabled, so it ignores a click) when the route is local. Like Lock and
/// Stop it sits on the non-activating HUD panel; it also refuses first responder, so a click can never move
/// key focus off the paste target.
final class AskBackToggleButton: NSButton {
    private var toggleState = AskBackToggleState(clickable: false, bright: false, outlined: false,
                                           tooltip: AskBackToggleRules.greyedTooltip)
    private var hovering = false { didSet { updateStyle() } }
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        bezelStyle = .regularSquare
        imagePosition = .noImage
        refusesFirstResponder = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        apply(toggleState)
    }
    required init?(coder: NSCoder) { fatalError("no coder") }

    var appliedState: AskBackToggleState { toggleState }

    /// A click works while another app is frontmost (the chip panel never activates the app).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ s: AskBackToggleState) {
        toggleState = s
        isEnabled = s.clickable
        toolTip = s.tooltip
        if !s.clickable { hovering = false }
        updateStyle()
    }

    private func updateStyle() {
        let lit = toggleState.clickable && toggleState.bright
        let color: NSColor = lit || (hovering && toggleState.clickable) ? Phosphor.green : NSColor(white: 1, alpha: 0.65)
        let alpha: CGFloat = !toggleState.clickable ? 0.3 : (lit ? 1.0 : 0.55)
        let para = NSMutableParagraphStyle(); para.alignment = .center
        attributedTitle = NSAttributedString(string: "?", attributes: [
            .font: NSFont(name: Phosphor.font, size: 11) ?? .systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: color.withAlphaComponent(alpha), .kern: 2.0, .paragraphStyle: para,
        ])
        let bg = hovering && toggleState.clickable
            ? Phosphor.themed(NSColor(srgbRed: 0, green: 0.08, blue: 0.03, alpha: 0.7))
            : NSColor(white: 0, alpha: 0.55)
        let border: NSColor
        if lit { border = Phosphor.green.withAlphaComponent(0.4) }
        else if toggleState.outlined { border = NSColor(white: 1, alpha: 0.35) }
        else if hovering && toggleState.clickable { border = Phosphor.green.withAlphaComponent(0.4) }
        else { border = NSColor(white: 1, alpha: 0.10) }
        layer?.backgroundColor = bg.cgColor
        layer?.borderColor = border.cgColor
        if lit || (hovering && toggleState.clickable) {
            layer?.shadowColor = Phosphor.green.cgColor; layer?.shadowRadius = 7
            layer?.shadowOpacity = 0.5; layer?.shadowOffset = .zero; layer?.masksToBounds = false
        } else {
            layer?.shadowOpacity = 0
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(t); tracking = t
    }
    override func mouseEntered(with event: NSEvent) { hovering = toggleState.clickable }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width + 26, height: 28) }
}

// MARK: - HUD panel

/// The panel's content view. Its ONLY job is to turn a click on a toast that carries an action into
/// that action. With no action (`onClick == nil`) it forwards to `super` exactly as a plain `NSView`
/// would, so every existing caller keeps its byte-for-byte behavior and no new hit-testing happens.
private final class HUDToastClickView: NSView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if let onClick {
            onClick()
            return
        }
        super.mouseDown(with: event)
    }
}

final class HUDPanel: NSObject, HUDPresenting {
    var onLock: (() -> Void)?
    var onStop: (() -> Void)?
    var onSettings: (() -> Void)?
    var onToggleAskBack: (() -> Void)?
    var samplesProvider: (() -> [Float])?

    private let panel: NSPanel
    private let effect = NSVisualEffectView()
    private let display = DisplayView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let settingsButton = NSButton()
    private let wave = WaveformView(frame: .zero)
    private let transcription = NSTextField(wrappingLabelWithString: "")
    /// Low-power pill-toast text: a short status `toast()` renders INSIDE a pill-styled capsule grown
    /// to fit the message (the scope is hidden for the dwell) instead of popping the full box.
    private let pillToastLabel = NSTextField(wrappingLabelWithString: "")
    /// How tall the in-pill toast may grow before it ellipsizes. Three, not two, because EVERY failure
    /// toast rides in this capsule now (LD3) and the longest allowlisted capacity sentence plus its
    /// mode noun and recovery suffix needs a third line. The cap is still a cap: a custom mode's
    /// user-supplied name is unbounded, and the capsule must stay a pill rather than become the box.
    static let pillToastMaxLines = 3
    static let toastFadeDuration: TimeInterval = 0.3
    /// Whether the last `layoutPillToast()` had to clip the message at the line cap. Read by the
    /// offscreen render gate so "the pill carries this sentence whole" is an assertion, not an opinion.
    private(set) var pillToastTruncatedForTesting = false
    private let lockButton: GlassButton
    private let stopButton: GlassButton
    /// VDASK-5: the ask-back on/off button beside Lock and Stop.
    private let askBackButton = AskBackToggleButton()

    private let badge = ModeBadgePanel()
    /// The universal transform-slot indicators in the info bar: one reused KeycapView for Cleanup or
    /// an armed one-shot mode, plus the compact 3-stop strength slider when Cleanup owns the slot.
    private let keycap = KeycapView()
    private let slider = StrengthSlider()
    /// The low-power INFO PILL (Item B): a separate content-gated capsule beside the scope pill on its
    /// row, holding the lock glyph + `?` keycap + labeled slider. Its own panel, so the scope pill never moves.
    private let infoPill = InfoPillPanel()
    /// VDASK-5 repair round 1: the clickable ? beside the info pill (the pill's own panel ignores the mouse).
    private let askBackChip = AskBackToggleChip()
    /// The spinning green-phosphor wheel that replaces the whole HUD during the cleanup wait.
    private let spinner = ThinkingSpinner()
    /// Forwarded when the user drags the HUD slider, so the controller can set the level.
    var onSetLevel: ((Int) -> Void)?
    private var cleanupEnabled = false
    private var cleanupLevel = 0
    /// Cleanup's rebound glyph is the Raw-state keycap. An armed one-shot temporarily replaces it.
    private var cleanupGlyph = "?"
    private var armedModeGlyph: String?
    /// Latched from `update(...locked:)` so `layoutPill` / the info pill can read it (it was previously
    /// only used transiently inside `update`). Drives the info pill's lock glyph.
    private var lockedState = false
    /// Latched armed state of the sticky-note bullseye (notes-bullseye BT2). Drives the info pill's bullseye
    /// glyph, content-gated exactly like the lock glyph / `?` keycap.
    private var bullseyeArmed = false

    private var origin = NSPoint.zero
    /// Set at the top of every `toast(...)` so a new toast is placed beside the CURRENT pointer even
    /// when a previous panel is still on screen; consumed (cleared) by `presentBox`.
    private var toastPlacePending = false
    private var currentText = ""
    private var toastTimer: Timer?
    /// When a plain toast should finish fading (nil for held toasts, which never fade).
    private var toastDeadline: Date?
    /// The length of the fade at the end of a plain toast's dwell (min of `toastFadeDuration` and dwell).
    private var toastFadeLength: TimeInterval = 0.3
    /// The 30 Hz pointer-follow loop (VDCURB1). At most ONE exists: started when a following mode
    /// (`.pillScope` / `.thinking`) comes on screen, invalidated on `hide()` and on every
    /// non-following mode. It lives here rather than in a display link so it is a plain RunLoop timer
    /// in `.common` mode, which keeps ticking while the panel is up and the app is inactive.
    private var followTimer: Timer?
    /// VDASK-5 repair round 2 (M1): freezes the scope/info/chip row while the pointer is at the chip, so the
    /// ? can actually be reached. Reset on hide and every display-mode change below.
    private var chipHold = AskBackChipHold()
    private var lastFollowPointer: NSPoint?
    /// The optional action a clickable toast runs. Set by `toast(_:duration:forceFull:action:)` and
    /// cleared on every new toast, dismiss, or hide, so a stale action can never fire.
    private var toastAction: (() -> Void)?
    /// The panel content view, kept so the click handler can be installed only while a toast carries an
    /// action (and removed again on dismiss), leaving existing toasts untouched.
    private var toastClickView: HUDToastClickView?
    /// The single source of truth for the current layout (see `HUDDisplayMode`). Every transition sets it;
    /// `relayout()` switches on it. Replaces the old thinking/toasting/toastForceFull booleans.
    private var mode: HUDDisplayMode = .pillScope {
        didSet { if mode != oldValue { resetChipHold() } }
    }
    /// All logical owners share the existing ring. Recovery IDs prevent one completed take from hiding
    /// progress for another take that is still waiting.
    private var thinkingActivity = HUDThinkingActivity()
    /// Whether a take is live. DictationController pushes this at its `State` transitions (recording/locked →
    /// true; idle/finishing → false). `dismissToast()` reads it to decide whether a dismissing toast reverts
    /// to the recording scope (take still live) or hides outright (no take) — the core of the BUG 1 fix.
    private var takeActive = false

    private var W: CGFloat
    private var waveH: CGFloat = 72
    private var scale: CGFloat = 1
    private let PADX: CGFloat = 24
    private let padTop: CGFloat = 9, padBottom: CGFloat = 11
    private let statusH: CGFloat = 13
    private let gap1: CGFloat = 7, gap2: CGFloat = 7
    private let buttonsH: CGFloat = 28, gapDB: CGFloat = 8

    /// The toast layout: a plain toast rides in a pill; a forced-full toast (`answer()`) uses the
    /// readable full box.
    private func toastMode(forceFull: Bool) -> HUDDisplayMode { forceFull ? .fullToast : .pillToast }

    override init() {
        W = min(1080, (NSScreen.main?.visibleFrame.width ?? 1100) - 80)
        lockButton = GlassButton(title: "Lock", symbol: "lock.fill", isStop: false, target: nil, action: #selector(noop))
        stopButton = GlassButton(title: "Stop", symbol: "stop.fill", isStop: true, target: nil, action: #selector(noop))
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: W, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()

        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        CaptureExclusion.register(panel)

        let root = HUDToastClickView(frame: panel.contentRect(forFrameRect: panel.frame))
        root.wantsLayer = true
        toastClickView = root

        effect.wantsLayer = true
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true

        statusLabel.maximumNumberOfLines = 1

        transcription.maximumNumberOfLines = 0
        transcription.lineBreakMode = .byWordWrapping
        transcription.cell?.wraps = true
        transcription.cell?.isScrollable = false
        // Belt-and-suspenders for the body color: the attributed string already carries phosphor green
        // (transcriptionAttr), but on current macOS the multi-line wrapping-label layout path can drop
        // the attributed .foregroundColor and fall back to the field's textColor (= labelColor, ~white
        // on the dark HUD) — which is what turned the transcript white. Pin textColor to green so the
        // body stays green whichever path AppKit takes. (The single-line status label is unaffected.)
        transcription.textColor = Phosphor.green.withAlphaComponent(0.9)

        // The low-power pill-toast text: centered, up to `pillToastMaxLines`, truncating tail. Pin textColor to
        // phosphor green (same reason as `transcription` above — the wrapping-label path can otherwise
        // drop the attributed foreground color).
        pillToastLabel.maximumNumberOfLines = HUDPanel.pillToastMaxLines
        pillToastLabel.alignment = .center
        pillToastLabel.lineBreakMode = .byWordWrapping     // wrap up to `pillToastMaxLines`...
        pillToastLabel.cell?.truncatesLastVisibleLine = true   // ...then ellipsize the tail of the last line
        pillToastLabel.cell?.wraps = true
        pillToastLabel.cell?.isScrollable = false
        pillToastLabel.textColor = Phosphor.green.withAlphaComponent(0.92)
        pillToastLabel.isHidden = true

        lockButton.target = self; lockButton.action = #selector(lockClicked)
        stopButton.target = self; stopButton.action = #selector(stopClicked)
        askBackButton.target = self; askBackButton.action = #selector(askBackClicked)
        askBackChip.onClick = { [weak self] in self?.onToggleAskBack?() }
        infoPill.onPlacement = { [weak self] placement in self?.askBackChip.place(placement) }
        // The scope only ever shows live mic input now; the cleanup wait is a separate spinner that
        // replaces the whole HUD (see setThinking), not a sine in this box.
        wave.samplesProvider = { [weak self] in self?.samplesProvider?() ?? [] }

        // Persistent cleanup keycap (small, matches the pop-up badge) + the compact strength slider.
        // Its glyph is installed from the live HotkeyMap below and on every Settings rebind.
        keycap.fontSize = 10; keycap.cornerRadius = 3; keycap.glowRadius = 5
        keycap.tint = Phosphor.green
        keycap.lit = false; keycap.isHidden = false
        slider.isHidden = true
        slider.onSetLevel = { [weak self] lvl in self?.onSetLevel?(lvl) }
        spinner.isHidden = true

        settingsButton.isBordered = false
        settingsButton.bezelStyle = .regularSquare
        settingsButton.imagePosition = .imageOnly
        settingsButton.toolTip = "Settings"
        let gearCfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        settingsButton.image = NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "Settings")?
            .withSymbolConfiguration(gearCfg)
        settingsButton.contentTintColor = Phosphor.green.withAlphaComponent(0.55)
        settingsButton.target = self
        settingsButton.action = #selector(settingsClicked)

        display.addSubview(statusLabel)
        display.addSubview(settingsButton)
        display.addSubview(keycap)
        display.addSubview(slider)
        display.addSubview(wave)
        display.addSubview(transcription)
        display.addSubview(pillToastLabel)
        root.addSubview(effect)
        root.addSubview(display)
        root.addSubview(lockButton)
        root.addSubview(stopButton)
        root.addSubview(askBackButton)
        root.addSubview(spinner)
        panel.contentView = root
        setHotkeyMap(.defaults())
    }

    @objc private func noop() {}
    @objc private func lockClicked() { onLock?() }
    @objc private func stopClicked() { onStop?() }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func askBackClicked() { onToggleAskBack?() }

    /// VDASK-5: the controller pushes the ? button's look whenever the setting, the level or the route changes.
    func setAskBackToggle(_ state: AskBackToggleState) {
        askBackButton.apply(state)
        askBackChip.apply(state)   // the chip and the full-box ? always show the same state
    }

    private func toastClicked() {
        let action = toastAction
        toastAction = nil
        action?()
        dismissToast()
    }

    // MARK: layout

    private func transcriptionAttr(_ s: String) -> NSAttributedString {
        let shadow = NSShadow()
        shadow.shadowColor = Phosphor.green.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 10
        let para = NSMutableParagraphStyle(); para.lineSpacing = 3
        // The body font follows the HUD size setting (floored so a shrunken HUD stays readable).
        let fontSize = max(11, round(14 * scale))
        return NSAttributedString(string: s, attributes: [
            .font: NSFont(name: Phosphor.font, size: fontSize) ?? .systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: Phosphor.green.withAlphaComponent(0.9),
            .shadow: shadow, .paragraphStyle: para,
        ])
    }

    /// Re-read the display settings that shape the panel (called at each show, so settings changes
    /// apply from the next take). The one size setting scales the full HUD, the pill, the ring and the
    /// toasts together.
    private func refreshDisplaySettings() {
        scale = CGFloat(Settings.hudUIScale)
        W = min(1080 * scale, (NSScreen.main?.visibleFrame.width ?? 1100) - 80)
        waveH = round(72 * scale)
        // Re-read the accent so a theme change recolors the one-shot-tinted chrome from the next take
        // (these are set once at init; the per-relayout body text already reads Phosphor.green live).
        keycap.tint = Phosphor.green
        settingsButton.contentTintColor = Phosphor.green.withAlphaComponent(0.55)
        transcription.textColor = Phosphor.green.withAlphaComponent(0.9)
        pillToastLabel.textColor = Phosphor.green.withAlphaComponent(0.92)
    }

    // MARK: pointer following (VDCURB1)

    /// The modes that ride with the pointer every tick: the scope pill and the thinking ring.
    private var followsPointer: Bool { mode == .pillScope || mode == .thinking }

    /// A plain toast (in the pill capsule, no action) trails the pointer and fades; every other
    /// toast state (a clickable pill toast or an `answer()` full toast) holds still.
    private var trailsPointer: Bool { mode == .pillToast && toastAction == nil }

    /// The scale the placement offset is multiplied by: the one size setting for every following mode.
    /// Read live so a settings change applies from the next tick.
    private func followScale() -> CGFloat {
        switch mode {
        case .pillScope, .thinking, .pillToast: return CGFloat(Settings.hudUIScale)
        case .fullToast: return scale
        }
    }

    /// The live pointer, unless a test provider replaces it.
    private func followPointer() -> NSPoint {
        pointerProviderForTesting?() ?? NSEvent.mouseLocation
    }

    /// Every screen as `HUDPointerPlacement.Screen`, unless a test provider replaces the list.
    private func followScreens() -> [HUDPointerPlacement.Screen] {
        screensProviderForTesting?() ?? NSScreen.screens.map {
            HUDPointerPlacement.Screen(frame: $0.frame, visible: $0.visibleFrame)
        }
    }

    /// The seam screen (the one a pointer INSIDE two frames prefers). A test provider list has no
    /// notion of a main screen, so it is index 0; production uses `NSScreen.main`'s index, or 0.
    private func followFallbackIndex() -> Int {
        if screensProviderForTesting != nil { return 0 }
        guard let main = NSScreen.main,
              let index = NSScreen.screens.firstIndex(where: { $0 === main }) else { return 0 }
        return index
    }

    /// The target origin for `panelSize` under the current pointer/screens/scale. Both `presentBox`
    /// and `followTick` go through here so the first placement and every later tick cannot drift.
    private func followOrigin(panelSize: NSSize) -> NSPoint {
        HUDPointerPlacement.origin(pointer: followPointer(), size: panelSize, scale: followScale(),
                                   screens: followScreens(), fallback: followFallbackIndex())
    }

    /// One pointer-follow tick (30 Hz). A no-op when the panel is off screen or the mode no longer
    /// follows, so a stale timer can never move a toast or a hidden panel.
    private func followTick() {
        guard panel.isVisible && (followsPointer || trailsPointer) else { return }
        if trailsPointer {
            let target = followOrigin(panelSize: panel.frame.size)
            let next = HUDPointerPlacement.trailStep(current: panel.frame.origin, target: target)
            panel.setFrameOrigin(next)
            origin = next
            if let deadline = toastDeadline {
                let left = deadline.timeIntervalSinceNow
                panel.alphaValue = left >= toastFadeLength ? 1 : CGFloat(max(0, left / toastFadeLength))
            }
        } else {
            // VDASK-5 repair round 2 (M1): decide the chip hold BEFORE re-anchoring the row. Once the pointer
            // is on or entering the chip's halo, returning here leaves the scope, info pill and chip exactly
            // where they are, so the pointer can finish the approach and click. Outside the halo the normal
            // follow/anchor path below resumes unchanged.
            let pointer = followPointer()
            if mode == .pillScope {
                let holding = chipHold.update(pointer: pointer, previousPointer: lastFollowPointer,
                                              chip: askBackChip.onScreenFrame)
                lastFollowPointer = pointer
                if holding { return }
            }
            let target = followOrigin(panelSize: panel.frame.size)
            panel.setFrameOrigin(target)
            origin = target
            // Re-anchor the info pill beside the (moving) scope pill without animating every tick.
            if mode == .pillScope { updateInfoPill(animated: false) }
        }
    }

    /// Drop a chip hold and the pointer sample behind it. Called on hide and on every display-mode change (the
    /// mode property's didSet), so a new take, a toast or the thinking spinner can never inherit a stale hold.
    private func resetChipHold() {
        chipHold.reset()
        lastFollowPointer = nil
    }

    private func startFollowTimer() {
        guard followTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.followTick() }
        RunLoop.main.add(t, forMode: .common)
        followTimer = t
    }

    private func stopFollowTimer() {
        followTimer?.invalidate()
        followTimer = nil
    }

    /// Apply the shared window/content/display framing used by every HUD mode. Placement comes from
    /// the pointer helper; a visible held or trailing toast keeps its current origin through relayouts.
    @discardableResult
    private func presentBox(panelSize: NSSize, displayBox: NSRect? = nil,
                            cornerRadius: CGFloat, visibleOrigin: NSPoint? = nil) -> NSRect {
        if followsPointer || toastPlacePending {
            origin = followOrigin(panelSize: panelSize)
            toastPlacePending = false
        } else if panel.isVisible, let visibleOrigin {
            origin = visibleOrigin
        } else if panel.isVisible {
            origin = panel.frame.origin
        } else {
            origin = followOrigin(panelSize: panelSize)
        }
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: panelSize)
        let box = displayBox ?? NSRect(origin: .zero, size: panelSize)
        effect.frame = box
        display.frame = box
        display.cornerRadius = cornerRadius
        effect.layer?.cornerRadius = cornerRadius
        return box
    }

    private func relayout() {
        // The cleanup-wait spinner floats free: hide the frosted panel + CRT box and drop the window
        // shadow so the ring is fully transparent (you can see the UI behind it). Every other layout
        // below restores them (a plain assignment each relayout, so leaving the spinner is self-healing).
        let thinking = (mode == .thinking)
        effect.isHidden = thinking
        display.isHidden = thinking
        panel.hasShadow = !thinking
        switch mode {
        case .thinking:  infoPill.hide(); layoutThinking(); return
        case .pillToast: infoPill.hide(); layoutPillToast(); return   // in-pill status toast
        case .pillScope: layoutPill(); return                         // layoutPill drives the info pill
        case .fullToast: break                                        // fall through to the full CRT box below
        }
        layoutFullBox()
    }

    private func layoutFullBox() {
        infoPill.hide()   // full HUD carries the same indicators inline; no separate info pill
        pillToastLabel.isHidden = true

        let innerW = W - 2 * PADX
        let attr = transcriptionAttr(currentText.isEmpty ? "…" : currentText)
        let textH = max(24, ceil(attr.boundingRect(
            with: NSSize(width: innerW, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).height))
        let displayH = padTop + statusH + gap1 + waveH + gap2 + textH + padBottom
        let winH = displayH + gapDB + buttonsH
        let dispRect = NSRect(x: 0, y: buttonsH + gapDB, width: W, height: displayH)
        presentBox(panelSize: NSSize(width: W, height: winH), displayBox: dispRect, cornerRadius: 10)

        let rowY = displayH - padTop - statusH
        let rowMidY = rowY + statusH / 2
        let gearW: CGFloat = 18
        statusLabel.frame = NSRect(x: PADX + 24, y: rowY - 1, width: W * 0.5, height: statusH + 2)
        wave.frame = NSRect(x: PADX, y: padBottom + textH + gap2, width: innerW, height: waveH)
        transcription.frame = NSRect(x: PADX, y: padBottom, width: innerW, height: textH)

        // Right cluster, laid out right-to-left: gear, transform keycap (FIXED spot),
        // [Cleanup slider when Cleanup owns the slot].
        settingsButton.frame = NSRect(x: W - PADX - gearW, y: rowY - 2, width: gearW, height: statusH + 4)
        var rx = W - PADX - gearW - 10
        let kcW: CGFloat = 14
        keycap.frame = NSRect(x: rx - kcW, y: rowMidY - 7.5, width: kcW, height: 15)
        keycap.lit = cleanupEnabled || armedModeGlyph != nil
        keycap.isHidden = false
        rx -= kcW + 8
        if cleanupEnabled {
            let sw2 = ceil(slider.intrinsicWidthValue)
            slider.frame = NSRect(x: rx - sw2, y: rowMidY - 7.5, width: sw2, height: 15)
            slider.level = cleanupLevel; slider.enabled = true; slider.isHidden = false
            rx -= sw2 + 10
        } else {
            slider.isHidden = true
        }

        let lw = lockButton.intrinsicContentSize.width, sw = stopButton.intrinsicContentSize.width
        let aw = askBackButton.intrinsicContentSize.width
        let total = lw + 12 + sw + 12 + aw
        let startX = (W - total) / 2
        lockButton.frame = NSRect(x: startX, y: 0, width: lw, height: buttonsH)
        stopButton.frame = NSRect(x: startX + lw + 12, y: 0, width: sw, height: buttonsH)
        askBackButton.frame = NSRect(x: startX + lw + 12 + sw + 12, y: 0, width: aw, height: buttonsH)

        spinner.isHidden = true
        statusLabel.isHidden = false; settingsButton.isHidden = false
        wave.isHidden = false; transcription.isHidden = false
        lockButton.isHidden = false; stopButton.isHidden = false; askBackButton.isHidden = false
    }

    // MARK: public API (unchanged shape for DictationController)

    func show() {
        refreshDisplaySettings()         // re-read scales for this take
        resetChipHold()                  // a fresh take never inherits the previous take's hold
        mode = .pillScope                // a fresh take is always the scope pill
        presentForCurrentMode()
    }

    /// Order the panel on screen and start/stop the wave + caret to match the CURRENT `mode`. Shared by
    /// `show()` (a fresh take), `toast()`, and `dismissToast()`'s revert so the on-screen bring-up is
    /// identical however the mode was reached. It does NOT choose the mode or re-read settings — the caller
    /// sets `mode` first (this is what lets `dismissToast()` re-summon the recording scope after a toast).
    private func presentForCurrentMode() {
        relayout()                       // sizes the panel; placement comes from the pointer helper
        if mode == .pillScope { updateInfoPill() }   // re-anchor the info pill to the scope frame
        Log.write("HUD present frame=\(panel.frame) mode=\(mode) screen=\(NSScreen.main?.visibleFrame ?? .zero)")
        switch mode {
        case .pillToast:
            wave.stop()                                  // the pill-toast hides the scope for its dwell
        case .pillScope:
            // The Final-only pill's scope runs at half rate.
            wave.start(fps: 30)
        case .fullToast:
            wave.start(fps: 60)
        case .thinking:
            break                                        // setThinking owns the spinner bring-up
        }
        panel.orderFrontRegardless()
        if followsPointer || trailsPointer { startFollowTimer() } else { stopFollowTimer() }
    }

    func hide() {
        toastDeadline = nil
        panel.alphaValue = 1
        resetChipHold()
        stopFollowTimer()
        toastTimer?.invalidate()
        toastAction = nil
        toastClickView?.onClick = nil
        thinkingActivity.setProcessing(false)
        mode = .pillScope                // neutral resting mode; the next show()/toast() re-derives it
        pillToastLabel.isHidden = true
        wave.stop()
        spinner.stop(); spinner.isHidden = true
        badge.hide()
        infoPill.hide()
        panel.orderOut(nil)              // the genuine take-end path; dismissToast reserves this for takeActive == false
    }

    /// Take-liveness signal. DictationController pushes this at its `State` transitions (recording/locked →
    /// true; idle/finishing → false). `dismissToast()` reads it so a mid-take toast's dwell reverts to the
    /// recording scope instead of stranding the HUD off-screen for the rest of the take (BUG 1).
    func setTakeActive(_ active: Bool) { takeActive = active }

    // MARK: cleanup mode — badge + thinking spinner

    /// Refresh both cleanup indicators from the same live binding map used by HotkeyMonitor.
    /// DictationController calls this after loading and after every Settings rebind.
    func setHotkeyMap(_ map: HotkeyMap) {
        cleanupGlyph = map.key(for: .cleanupToggle)?.keycapGlyph ?? "?"
        if armedModeGlyph == nil { keycap.glyph = cleanupGlyph }
        keycap.needsDisplay = true
        infoPill.setHotkeyMap(map)
    }

    /// Pop the keycap mode badge above the HUD the instant the `?` chord registers.
    func flashModeBadge(glyph: String, label: String) {
        badge.flash(glyph: glyph, label: label, above: panel.frame)
    }

    /// Pop the badge for a Raw/Cleanup state change. Deliberately takes NO glyph: the cleanup keycap
    /// glyph comes from the same live `HotkeyMap` snapshot the two persistent keycaps already read, so
    /// a rebound cleanup key cannot flash a stale `?` in the toast while the info pill shows the new
    /// key. Every caller that used to pass `ProcessingMode.glyph` — which is hardcoded `"?"` — goes
    /// through here, so there is no call site left holding its own copy of the glyph.
    func flashCleanupBadge(label: String) {
        badge.flash(glyph: cleanupGlyph, label: label, above: panel.frame)
    }

    /// Enter/leave the post-release cleanup wait. The ENTIRE recording HUD collapses to a small box
    /// containing only the spinning green-phosphor wheel (the mic has stopped; nothing should imply it
    /// is still listening), and restores to normal when the cleaned text is about to land.
    func setThinking(_ on: Bool) {
        thinkingActivity.setProcessing(on)
        applyThinkingActivity()
    }

    /// Retained-take recovery shares the cleanup ring. A set of take IDs produces one unstacked spinner,
    /// and the last completion owns the clear. A visible retry/failure toast is allowed to finish its dwell;
    /// `dismissToast()` returns to this ring when any owner remains.
    func setRecoveryPending(takeID: UUID, pending: Bool) {
        thinkingActivity.setRecovery(takeID: takeID, pending: pending)
        applyThinkingActivity()
    }

    private func applyThinkingActivity() {
        guard thinkingActivity.isActive else {
            spinner.stop()
            spinner.isHidden = true
            if mode == .thinking {
                mode = .pillScope
                relayout()
            }
            return
        }

        // Toast text is visible progress too. Keep it for its dwell, then dismissToast() resumes the ring.
        guard mode != .pillToast && mode != .fullToast else { return }
        presentThinking()
    }

    private func presentThinking() {
        let wasThinking = (mode == .thinking)
        mode = .thinking
        wave.stop()
        badge.hide()
        if panel.isVisible { origin = panel.frame.origin }  // else followOrigin positions it
        relayout()
        if !wasThinking { spinner.start() }
        panel.orderFrontRegardless()
        startFollowTimer()               // the ring follows the pointer too
    }

    /// Update the persistent cleanup indicators in the info bar: the `?` keycap lights when cleanup is
    /// ON, and the strength slider appears at the current level (hidden when OFF).
    func setCleanup(enabled: Bool, level: Int) {
        cleanupEnabled = enabled
        cleanupLevel = CleanupLevel.clamped(level).rawValue
        keycap.glyph = armedModeGlyph ?? cleanupGlyph
        keycap.lit = enabled || armedModeGlyph != nil
        keycap.needsDisplay = true
        slider.level = cleanupLevel
        slider.enabled = enabled
        if panel.isVisible && mode != .thinking { relayout() }
    }

    /// Show or clear the Family-2 occupant of the transform slot. Cleanup exclusivity and arm lifetime
    /// are owned by TransformArmState; this method renders that state on both full-HUD and info-pill paths.
    func setArmedMode(glyph: String?) {
        armedModeGlyph = glyph
        keycap.glyph = glyph ?? cleanupGlyph
        keycap.lit = cleanupEnabled || glyph != nil
        keycap.needsDisplay = true
        if panel.isVisible && mode != .thinking { relayout() }
    }

    /// Show/hide the whole recording chrome in one shot (used when collapsing to / from the spinner).
    private func setRecordingChrome(hidden: Bool) {
        statusLabel.isHidden = hidden; settingsButton.isHidden = hidden
        wave.isHidden = hidden; transcription.isHidden = hidden; keycap.isHidden = hidden
        lockButton.isHidden = hidden; stopButton.isHidden = hidden; askBackButton.isHidden = hidden
        pillToastLabel.isHidden = true   // never part of the recording chrome; the pill-toast shows it explicitly
        slider.isHidden = hidden || !cleanupEnabled
    }

    /// The compact "thinking" layout: a small CRT box centered where the HUD was, holding only the
    /// spinning wheel. When the HUD isn't up, it homes to the pointer anchor like every layout.
    private func layoutThinking() {
        // The spinner rides in a transparent square whose size (and thus the ring's radius) follows the
        // single size setting. The frosted box + CRT fill are hidden (see relayout), so only the ring
        // shows — a bigger square just gives a bigger ring, centered where the HUD was.
        let ss = CGFloat(Settings.hudUIScale)
        let tw = round(200 * ss), th = round(130 * ss)
        let visibleOrigin: NSPoint?
        if panel.isVisible {
            let f = panel.frame
            visibleOrigin = NSPoint(x: f.midX - tw / 2, y: f.minY)
        } else {
            visibleOrigin = nil
        }
        let box = presentBox(panelSize: NSSize(width: tw, height: th), cornerRadius: 10,
                             visibleOrigin: visibleOrigin)
        panel.invalidateShadow()   // force the (now-off) window shadow to drop cleanly around the ring
        spinner.frame = box
        spinner.isHidden = false
        setRecordingChrome(hidden: true)
    }

    /// The Final-only layout: the narrow (112-pt) scope capsule holding ONLY the live oscilloscope —
    /// roughly an eighth of the full HUD's width. No REC dot, no status line, no transcript preview,
    /// no buttons; the chords still drive everything. This surface only says "the mic is hot and
    /// hearing you." The scope spans the FULL capsule width and `WaveformView` alpha-fades the trace
    /// at both rounded ends (no hard bounding box). The content-gated info pill sits beside it on the
    /// same row.
    private func layoutPill() {
        let ps = CGFloat(Settings.hudUIScale)
        let pw = round(HUDPillMetrics.scopeWidth * ps), ph = round(HUDPillMetrics.baseHeight * ps)
        presentBox(panelSize: NSSize(width: pw, height: ph), cornerRadius: ph / 2)
        spinner.isHidden = true
        setRecordingChrome(hidden: true)   // the pill is strictly the scope now
        // The scope fills the whole capsule interior; the trace's alpha fade (WaveformView) softens
        // the left/right ends into the rounded caps.
        wave.isHidden = false
        wave.frame = NSRect(x: 0, y: 6, width: pw, height: ph - 12)
        updateInfoPill()   // the second, content-gated capsule beside the scope on its row
    }

    /// Phosphor-green attributed text for the low-power pill-toast — centered, with the same soft green
    /// glow as the full-box body, truncating tail so an over-long message clips gracefully at the
    /// `pillToastMaxLines` cap.
    private func pillToastAttr(_ s: String, size: CGFloat) -> NSAttributedString {
        let shadow = NSShadow()
        shadow.shadowColor = Phosphor.green.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 8
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineSpacing = 2
        para.lineBreakMode = .byWordWrapping   // measure + render wrap up to the line cap (see label config)
        return NSAttributedString(string: s, attributes: [
            .font: NSFont(name: Phosphor.font, size: size) ?? .systemFont(ofSize: size, weight: .regular),
            .foregroundColor: Phosphor.green.withAlphaComponent(0.92),
            .shadow: shadow, .paragraphStyle: para,
        ])
    }

    /// The low-power IN-PILL status toast: a pill-styled capsule (same phosphor CRT look as the scope
    /// pill) grown ONLY as much as the message needs — wider for a longer line, taller up to
    /// `pillToastMaxLines` — with the oscilloscope + info pill hidden for the dwell. It floors at the
    /// scope pill's own size so a short notice ("Nothing heard") is the same capsule the scope lived in
    /// (no jarring jump), and it homes to the same anchor as the scope pill so the anchored edge never
    /// moves as it grows.
    ///
    /// LD3: this capsule carries the whole provider-failure family, including the longest allowlisted
    /// capacity sentence, so no member of that family needs to escape to the full box to stay readable.
    /// Callers that pass `forceFull: true` (paragraph-length answers, high-salience advisories) are a
    /// separate, deliberate choice and are unaffected.
    private func layoutPillToast() {
        let ps = CGFloat(Settings.hudUIScale)
        let baseW = round(HUDPillMetrics.baseWidth * ps)          // toast floor width (the old pill width, wider than the scope pill now)
        let baseH = round(HUDPillMetrics.baseHeight * ps)           // scope-pill height — the floor
        let padX = round(26 * ps)
        let padY = round(12 * ps)
        let fontSize = max(12, round(15 * ps))
        // The font floors at 12pt (below ps 0.8 it stops shrinking), so the WIDTH cap has to floor with
        // it. Scaling the cap by `ps` while the glyphs stayed 12pt is what made a small pill truncate a
        // message a large pill rendered fine — the text needed the same columns in a narrower capsule.
        let textScale = fontSize / 15
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = min(round(660 * textScale), vf.width - 96)   // cap so the toast stays pill-ish, never the full box

        let attr = pillToastAttr(currentText.isEmpty ? "…" : currentText, size: fontSize)
        let naturalW = ceil(attr.size().width)           // unconstrained single-line width
        let innerMaxW = maxW - 2 * padX
        let capW: CGFloat, textW: CGFloat
        if naturalW <= baseW - 2 * padX {
            capW = baseW; textW = baseW - 2 * padX       // fits within the base capsule (one line)
        } else if naturalW <= innerMaxW {
            capW = naturalW + 2 * padX; textW = naturalW // one line, grown wider than the base
        } else {
            capW = maxW; textW = innerMaxW               // wraps within the line cap at the max width
        }

        // Wrapped height within textW, capped to `pillToastMaxLines`.
        let lineH = ceil(attr.size().height)
        let maxTextH = lineH * CGFloat(HUDPanel.pillToastMaxLines)
            + 2 * CGFloat(HUDPanel.pillToastMaxLines - 1)     // + lineSpacing between lines
        let bounds = attr.boundingRect(with: NSSize(width: textW, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        let wrappedH = ceil(bounds.height)
        let textH = min(wrappedH, maxTextH)
        pillToastTruncatedForTesting = wrappedH > maxTextH
        let capH = max(baseH, textH + 2 * padY)

        presentBox(panelSize: NSSize(width: capW, height: capH), cornerRadius: capH / 2)
        display.borderColor = nil                        // same borderless CRT look as the scope pill
        spinner.isHidden = true
        setRecordingChrome(hidden: true)                 // scope + buttons hidden for the dwell

        pillToastLabel.attributedStringValue = attr
        pillToastLabel.frame = NSRect(x: (capW - textW) / 2, y: (capH - textH) / 2, width: textW, height: textH)
        pillToastLabel.isHidden = false
    }

    /// The visible frame of the screen that contains the panel's middle point, read through the same
    /// screen seam the follow code reads (so a probe's screen provider governs it). Falls back to the
    /// main screen's visible frame, then a 1440x900 default.
    private func infoVisibleFrame() -> NSRect {
        let screens = followScreens()
        guard let index = HUDPointerPlacement.screenIndex(
            for: NSPoint(x: panel.frame.midX, y: panel.frame.midY),
            in: screens, fallback: followFallbackIndex()) else {
            return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        }
        return screens[index].visible
    }

    /// Refresh the low-power info pill (Item B) from the latched live state, anchored beside the current
    /// scope-pill frame on its row. Content-gated inside `InfoPillPanel`: nothing locked and cleanup off
    /// ⇒ no pill.
    private func updateInfoPill(animated: Bool = true) {
        infoPill.apply(locked: lockedState, cleanupEnabled: cleanupEnabled, level: cleanupLevel,
                       bullseyeArmed: bullseyeArmed, armedModeGlyph: armedModeGlyph,
                       scope: panel.frame, visible: infoVisibleFrame(), ps: CGFloat(Settings.hudUIScale),
                       animated: animated)
    }

    /// Latch the sticky-note bullseye armed state and refresh the info pill so its bullseye glyph appears /
    /// disappears (notes-bullseye BT2). Content-gated inside `InfoPillPanel`. Re-anchors beside the current
    /// scope only while the low-power pill is up; otherwise just latches for the next take.
    func setBullseyeArmed(_ armed: Bool) {
        bullseyeArmed = armed
        // Only the live scope pill carries the info pill; `mode == .pillScope` already excludes toast/thinking.
        if mode == .pillScope, panel.isVisible { updateInfoPill() }
    }

    func update(state: String, target: String?, text: String, locked: Bool) {
        lockedState = locked   // latch so the pill's info capsule can gate its lock glyph
        relayout()
    }

    /// Show a transient status message. In Final-only a plain toast renders inside the scope pill (a
    /// capsule grown to fit); pass `forceFull: true` (as `answer()` does) to keep the full readable box
    /// even in Final-only. Live mode always uses the full box.
    func toast(_ message: String, duration: TimeInterval = 3.5, forceFull: Bool = false,
               action: (() -> Void)? = nil) {
        toastPlacePending = true
        toastTimer?.invalidate()
        toastAction = action
        toastClickView?.onClick = (action != nil || forceFull) ? { [weak self] in self?.toastClicked() } : nil
        toastFadeLength = min(HUDPanel.toastFadeDuration, duration)
        toastDeadline = (action == nil && !forceFull) ? Date(timeIntervalSinceNow: duration) : nil
        panel.alphaValue = 1
        refreshDisplaySettings()          // re-read scales so the pill sizing is current
        mode = toastMode(forceFull: forceFull)
        statusLabel.attributedStringValue = NSAttributedString(string: "")
        currentText = message
        transcription.attributedStringValue = transcriptionAttr(message)   // full-box path (forceFull / full mode)
        presentForCurrentMode()
        settleToastPlacement()
        // The dwell fires dismissToast(), NOT hide(): while a take is live it reverts to the recording
        // scope so the oscilloscope returns; only with no take live does it hide (BUG 1).
        toastTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in self?.dismissToast() }
    }

    /// Place a toast once more after its full layout has finished: the complete box is taller than the
    /// size `presentBox` was handed when layout began, so the origin computed then is off by the extra
    /// height. Called once from `toast(...)`, so a relayout of a toast already on screen never moves it.
    private func settleToastPlacement() {
        let settled = followOrigin(panelSize: panel.frame.size)
        panel.setFrameOrigin(settled)
        origin = settled
    }

    /// End a toast's dwell. If a take is still live (DictationController pushed `setTakeActive(true)`), the
    /// toast was a transient overlay ON TOP of an actively-recording take, so revert to the recording scope —
    /// re-summon the panel and restart the wave/caret — and the oscilloscope returns while audio keeps
    /// capturing. Only when no take is live is the toast the last thing on screen; then `hide()` as before,
    /// reserving `panel.orderOut(nil)` for the genuine take-end. Deciding this in HUDPanel (rather than
    /// auditing every toast call site) means it holds for every current and future toast.
    private func dismissToast() {
        toastDeadline = nil
        panel.alphaValue = 1
        toastTimer?.invalidate(); toastTimer = nil
        toastAction = nil
        toastClickView?.onClick = nil
        if thinkingActivity.isActive {
            presentThinking()
            return
        }
        guard takeActive else { hide(); return }
        refreshDisplaySettings()          // re-read scales so the revert target matches the take
        mode = .pillScope
        presentForCurrentMode()           // re-orderFrontRegardless + restart the wave for the recording scope
    }

    /// Land a web-search answer (Option+L / Option+G) in the read-only CRT box. Reuses the proven toast
    /// rendering (auto-sizes to the answer, non-activating, non-destructive — it never pastes into the
    /// focused field), but with a generous length-scaled dwell so a paragraph stays up long enough to
    /// read. The caller also copies the answer to the clipboard. Dismisses on its own timer.
    func answer(_ text: String) {
        // ~0.06s per character on top of a 12s floor, capped at 45s — a one-liner gets ~12s, a full
        // paragraph ~30-40s.
        let dwell = min(45.0, max(12.0, 12.0 + Double(text.count) * 0.06))
        toast(text, duration: dwell, forceFull: true)   // a paragraph stays in the full box
    }

    /// Offscreen render seam for `--hud-render`: lay out a plain `toast()` (in-pill capsule) or a
    /// forced-full toast / `answer()` (full box) for `message` WITHOUT ordering the panel on screen, and
    /// return a bitmap of the CRT `display` composite (capsule/box + text). In-process — no screen
    /// capture. The caller sets the display scales via Settings before calling.
    func renderToastForSeam(message: String, forceFull: Bool) -> CGImage? {
        refreshDisplaySettings()
        mode = toastMode(forceFull: forceFull)
        statusLabel.attributedStringValue = NSAttributedString(string: "")
        currentText = message
        transcription.attributedStringValue = transcriptionAttr(message)
        relayout()
        display.layoutSubtreeIfNeeded()
        let b = display.bounds
        guard b.width > 0, b.height > 0, let rep = display.bitmapImageRepForCachingDisplay(in: b) else { return nil }
        display.cacheDisplay(in: b, to: rep)
        return rep.cgImage
    }

    /// Test seam for `--hud-probe`: the live panel frame, so the layout probe can assert
    /// position/size numerically without reaching into the private panel.
    var frameForTesting: NSRect { panel.frame }

    // MARK: pointer-follow test seams (VDCURB1)

    /// Replaces `NSEvent.mouseLocation` when set, so a probe can place the pointer deterministically.
    var pointerProviderForTesting: (() -> NSPoint)?
    /// Replaces `NSScreen.screens` when set (`fallback` is then 0), so a probe can describe any
    /// screen arrangement — including two screens — without a second display.
    var screensProviderForTesting: (() -> [HUDPointerPlacement.Screen])?
    /// Run one follow tick synchronously, without waiting for the 30 Hz timer.
    func followTickForTesting() { followTick() }
    var followTimerIsActiveForTesting: Bool { followTimer?.isValid == true }
    var followTimerIntervalForTesting: TimeInterval? { followTimer?.timeInterval }

    /// Test seam for `--hud-probe`: the live panel alpha (toast fade coverage).
    var panelAlphaForTesting: CGFloat { panel.alphaValue }
    /// Test seam for `--hud-probe`: whether a plain toast has scheduled its end-of-dwell fade.
    var toastFadeScheduledForTesting: Bool { toastDeadline != nil }
    /// Test seam for `--hud-probe`: simulate a click on the toast click view.
    func simulateToastClickForTesting() { toastClickView?.onClick?() }

    /// Test seams for the Item-A scope pill: the scope's frame (to assert it now spans the full pill
    /// width).
    var pillWaveFrameForTesting: NSRect { wave.frame }

    /// Test seams for the BUG 1 revert pin: whether the panel is on screen, and whether the scope
    /// oscilloscope is animating. After a mid-take toast dwell reverts to the recording scope, BOTH must
    /// be true (under the old code the dwell called `hide()`, leaving the panel off-screen + wave stopped).
    var panelVisibleForTesting: Bool { panel.isVisible }
    var pillWaveActiveForTesting: Bool { wave.isRunningForTesting }

    /// Test seams for the Item-B info pill: whether it is currently shown (content-gated), and its
    /// capsule's on-screen frame (so the probe can assert more active elements ⇒ a wider pill). Both
    /// are synchronous logical targets, valid even mid-animation.
    var infoPillShownForTesting: Bool { infoPill.isShown }
    var askBackChipShownForTesting: Bool { askBackChip.isOnScreen }
    /// The real button hit frame in screen points (read back from the live chip window + button).
    var askBackChipFrameForTesting: NSRect { askBackChip.frame }
    /// The real chip window's frame/visibility (includes the S2 glow padding), for S1 reachability rows.
    var askBackChipPanelFrameForTesting: NSRect { askBackChip.panelFrame }
    var askBackChipPanelVisibleForTesting: Bool { askBackChip.isOnScreen }
    var askBackChipHoldingForTesting: Bool { chipHold.isHolding }
    var askBackChipStateForTesting: AskBackToggleState { askBackChip.appliedState }
    var askBackButtonStateForTesting: AskBackToggleState { askBackButton.appliedState }
    func clickAskBackChipForTesting() { askBackChip.onClick?() }
    var infoPillFrameForTesting: NSRect { infoPill.capsuleTargetFrame }
    /// GUI-render seam: both HUD paths must consume the same rebound cleanup glyph.
    /// Offscreen render seam for `--hud-render` (V1): the pop-up mode badge, which is the keycap
    /// proportion REFERENCE the info pill was brought into line with. Returns the composite bitmap and
    /// the keycap geometry the badge laid out, so a change to the shared `KeycapView` has to prove it
    /// did not regress the surface that already looked right.
    func renderBadgeForSeam(glyph: String, label: String) -> CGImage? {
        badge.renderForSeam(glyph: glyph, label: label)
    }
    var badgeKeycapGeometryForTesting: (box: NSSize, fontSize: CGFloat, frame: NSRect, canvasHeight: CGFloat) {
        badge.keycapGeometryForTesting
    }
    /// The glyph the toast badge will draw for a Raw/Cleanup change — the live bound key, not `?`.

    var cleanupGlyphsForTesting: (full: String, pill: String) {
        (keycap.glyph, infoPill.cleanupGlyphForTesting)
    }
    /// GUI-render seam for S2: an armed one-shot replaces Cleanup's glyph, lights the full-HUD keycap,
    /// and leaves the Cleanup-only slider hidden.
    var armedModeIndicatorForTesting: (glyph: String, lit: Bool, sliderHidden: Bool) {
        (keycap.glyph, keycap.lit, slider.isHidden)
    }
    /// Elements the info pill's state says should be showing but are effectively invisible (hidden or
    /// alpha≈0). Empty = healthy. Guards the cancelled-fade-in class (see HUDProbe).
    var infoPillInvisibleContentForTesting: [String] { infoPill.invisibleContentForTesting }
    /// Elements NOT in the info pill's current set that are still visible on screen (stray leak under
    /// the capsule). Empty = healthy. Symmetric to `infoPillInvisibleContentForTesting`; guards the
    /// stranded-content class (item 1a bleed / item 2 jumble). See HUDProbe.
    var infoPillStrayVisibleContentForTesting: [String] { infoPill.strayVisibleContentForTesting }
}
