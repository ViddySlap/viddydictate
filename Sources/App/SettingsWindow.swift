import Cocoa

/// Flipped container so we can lay out top-to-bottom with increasing y.
private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// L9 merged Models into Hotkeys, as L3 merged Display into Appearance: one hotkey, one card, chord and
/// routing together. Nothing was dropped in either merge — only regrouped.
enum SettingsTab: String, CaseIterable {
    case setup = "Setup"
    case hotkeys = "Hotkeys"
    case stickySkills = "Sticky Skills"
    case audio = "Audio"
    case speech = "Speech"
    case appearance = "Appearance"
    case dictionary = "Dictionary"
    case history = "History"
    case notes = "Notes"
}

/// The settings panel: three meter sliders with a live mic preview, and the transcription toggle.
/// Opened from the menu-bar "Settings…" item or the gear on the HUD.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var tabView: NSTabView?
    private weak var appearanceView: AppearanceSettingsView?

    // Live preview meter (its own recorder so it never touches the dictation recorder's buffer).
    private let previewRecorder = AudioRecorder()
    private let previewWave = WaveformView(frame: .zero)
    private var previewing = false

    private var micPopup: NSPopUpButton!
    private var micInUseLabel: NSTextField!
    private var micMeterNote: NSTextField!
    /// One 3 s timer keeps the idle prediction fresh while the window is visible.
    private var micNoteTimer: Timer?
    private var micNoteGeneration = 0
    private var micNoteBusy = false
    private var micNotePending = false
    private let micNoteQueue = DispatchQueue(label: "ViddyDictate.settings.micnote")
    private var inputStateToken: NSObjectProtocol?
    private var sensitivity: NSSlider!
    private var gain: NSSlider!
    private var reactivity: NSSlider!
    private var sensitivityVal: NSTextField!
    private var gainVal: NSTextField!
    private var reactivityVal: NSTextField!
    private var reduceSwitch: NSSwitch!
    private var retainAudioSwitch: NSSwitch!
    private var keepHistorySwitch: NSSwitch!

    /// Hotkey-rebinding plumbing: the Hotkeys tab arms/cancels capture in the live tap and reports
    /// persisted changes, all routed through the controller (which owns the tap). Wired by AppDelegate.
    var onBeginHotkeyCapture: ((@escaping (Bool) -> Void, @escaping (KeySpec) -> Void, @escaping () -> Void) -> Void)?
    var onWhenHotkeysClear: ((@escaping () -> Void, @escaping () -> Void, @escaping () -> Void) -> Void)?
    var onCancelHotkeyCapture: (() -> Void)?
    var onHotkeysChanged: (() -> Void)?

    private var dictationToken: NSObjectProtocol?
    private var retryToken: NSObjectProtocol?
    private let contentWidth: CGFloat = 640
    private weak var modelsPowerView: ModelsPowerSettingsView?
    private weak var stickySkillsView: StickySkillsSettingsView?
    private weak var speechView: WhisperSpeechSettingsView?
    private weak var setupView: SetupSettingsView?
    private weak var hotkeysView: HotkeysSettingsView?
    /// One flow for getting a provider connected (Public V1 spec W4, item P9), shared by the Setup tab's
    /// per-provider sign-in buttons - both of them, since L4 moved Codex's here - and the Hotkeys tab's
    /// inline rescue (D6). The first-run window owns a second presenter only because it outlives no window
    /// this controller has; it drives the same `ProviderSignInPresenter` type.
    private let providerSignIn = ProviderSignInPresenter()
    private let retryConfirmationPresenter = RetryConfirmationPresenter()
    /// The embedded History pane (dictation + clipboard). Formerly a standalone window + menu item;
    /// now hosted as the "History" tab. Built once when the tab view is assembled.
    private let historyPane = HistoryWindowController()

    override init() {
        super.init()
        previewRecorder.captureSamples = false
        previewWave.samplesProvider = { [weak self] in self?.previewRecorder.scopeSamples ?? [] }
        // queue: nil = deliver synchronously on the poster's (main) thread, so the preview mic is
        // released BEFORE the dictation recorder starts its own input tap (no two-engine race).
        dictationToken = NotificationCenter.default.addObserver(
            forName: Settings.dictationActive, object: nil, queue: nil) { [weak self] note in
            guard let self = self else { return }
            let active = (note.object as? NSNumber)?.boolValue ?? false
            // Release the mic while a real dictation runs; resume when it ends if still visible.
            if active { self.stopPreview() }
            else if self.window?.isVisible == true { self.startPreview() }
        }
        retryToken = NotificationCenter.default.addObserver(
            forName: TextTransformRetryCenter.didChange,
            object: TextTransformRetryCenter.shared, queue: .main) { [weak self] _ in
                self?.retryConfirmationPresenter.syncPendingRetry()
            }
        inputStateToken = NotificationCenter.default.addObserver(
            forName: DictationInputState.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.refreshMicNote()
            }
        // A sign-in attempt is never assumed to have worked: when the flow returns, the surface re-MEASURES.
        providerSignIn.onFinished = { [weak self] in self?.setupView?.check() }
    }
    deinit {
        if let t = dictationToken { NotificationCenter.default.removeObserver(t) }
        if let t = retryToken { NotificationCenter.default.removeObserver(t) }
        if let t = inputStateToken { NotificationCenter.default.removeObserver(t) }
        micNoteTimer?.invalidate()
    }

    // MARK: show

    func show(tab: SettingsTab? = nil) {
        if window == nil { build() }
        if let tab {
            tabView?.selectTabViewItem(withIdentifier: tab.rawValue)
        }
        populateMicPopup()   // refresh the device list each open (a mic may have been (un)plugged)
        historyPane.refresh()   // pull any dictations/clips added while Settings was closed
        // Preflight is re-runnable by contract (W5): every open measures the machine again rather than
        // showing whatever was true the first time Settings was built.
        setupView?.check()
        modelsPowerView?.refresh()
        modelsPowerView?.refreshAvailableLocalModels()
        stickySkillsView?.refresh()
        stickySkillsView?.refreshAvailableLocalModels()
        speechView?.refresh()
        CodexConnectionController.shared.refreshAvailability()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        // Don't grab the mic if a dictation is already running; the observer resumes it on end.
        if !Settings.isDictationActive { startPreview() }
        startMicNoteTimer()
    }

    func showTraySettings() {
        show(tab: .appearance)
        window?.contentView?.layoutSubtreeIfNeeded()
        appearanceView?.scrollTrayIntoView()
    }

    private func startPreview() {
        guard !previewing else { return }
        do { try previewRecorder.start(); previewWave.start(); previewing = true }
        catch { Log.write("settings preview mic start failed: \(error.localizedDescription)") }
    }
    private func stopPreview() {
        guard previewing else { return }
        previewWave.stop(); previewRecorder.stop(); previewing = false
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let w = window else { return }
        if w.occlusionState.contains(.visible) { startMicNoteTimer() }
        else { stopMicNoteTimer() }
    }

    func windowWillClose(_ notification: Notification) {
        stopPreview()
        micNoteTimer?.invalidate()
        micNoteTimer = nil
        micNoteGeneration += 1      // an in-flight read is dropped
        micNotePending = false      // and nothing re-runs after close
        CodexConnectionController.shared.cancelDeviceLogin()
        // The wait sheet dies with its host window, so the poll behind it has to stop too rather than keep
        // spawning a status check every two seconds for the rest of its 15-minute bound.
        ClaudeConnectionController.shared.cancelSignIn()
        hotkeysView?.endCapture()
        onCancelHotkeyCapture?()   // never leave the tap armed for capture after the window closes
    }

    // MARK: build

    private func build() {
        let WIN = NSSize(width: 700, height: 680)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: WIN),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "ViddyDictate Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self

        let root = NSView(frame: NSRect(origin: .zero, size: WIN))   // non-flipped: bottom-origin chrome

        let tabView = NSTabView(frame: NSRect(x: 10, y: 50, width: WIN.width - 20, height: WIN.height - 62))
        tabView.autoresizingMask = [.width, .height]
        // Setup leads: it is the tab that tells a half-installed machine what is wrong, so burying it
        // behind the others would defeat the point of a self-diagnosing install (W5).
        for tab in SettingsTab.allCases {
            let content: NSView
            switch tab {
            case .setup: content = scrollWrap(buildSetupContent())
            case .hotkeys: content = scrollWrap(buildHotkeysContent())
            case .stickySkills: content = scrollWrap(buildStickySkillsContent())
            case .audio: content = scrollWrap(buildAudioContent())
            case .speech: content = scrollWrap(buildSpeechContent())
            case .appearance: content = scrollWrap(buildAppearanceContent())
            case .dictionary: content = scrollWrap(buildDictionaryContent())
            // History manages its own internal scrolling, so it is embedded directly (no scrollWrap).
            case .history: content = buildHistoryContent()
            case .notes: content = scrollWrap(buildNotesContent())
            }
            tabView.addTabViewItem(tabItem(tab.rawValue, content))
        }
        root.addSubview(tabView)
        self.tabView = tabView

        let reset = NSButton(title: "Reset audio defaults", target: self, action: #selector(resetDefaults))
        reset.bezelStyle = .rounded
        reset.frame = NSRect(x: 14, y: 12, width: 170, height: 30)
        root.addSubview(reset)

        let done = NSButton(title: "Done", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.frame = NSRect(x: WIN.width - 14 - 90, y: 12, width: 90, height: 30)
        root.addSubview(done)

        w.contentView = root
        window = w
        refreshValueLabels()
    }

    // MARK: tab scaffolding

    private func tabItem(_ label: String, _ view: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: label)
        item.label = label
        item.view = view
        return item
    }

    /// Wrap a (flipped, content-height-sized) view in a vertically-scrolling, transparent scroll view
    /// that fills the tab content area.
    private func scrollWrap(_ content: NSView) -> NSScrollView {
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: contentWidth + 30, height: 480))
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = false
        sv.drawsBackground = false
        sv.autohidesScrollers = true
        sv.autoresizingMask = [.width, .height]
        sv.documentView = content
        return sv
    }

    /// The consolidated Hotkeys tab (L9): the binding page and the routing page composed into one scroll
    /// document, sharing `CustomModeStore.shared`, so every hotkey's chord and its provider/model/effort/
    /// prompt are edited in the same card without leaving the tab.
    private func buildHotkeysContent() -> NSView {
        let v = HotkeysSettingsView(width: contentWidth)
        v.beginCapture = { [weak self] onWait, onCap, onCancel in self?.onBeginHotkeyCapture?(onWait, onCap, onCancel) }
        v.whenKeysClear = { [weak self] onWait, onCancel, run in self?.onWhenHotkeysClear?(onWait, onCancel, run) }
        v.cancelCapture = { [weak self] in self?.onCancelHotkeyCapture?() }
        v.onChanged = { [weak self] in self?.onHotkeysChanged?() }
        hotkeysView = v
        return HotkeysTabView(hotkeys: v, routing: buildModelsPowerContent())
    }

    private func buildSetupContent() -> NSView {
        let v = SetupSettingsView(width: contentWidth)
        v.onConnect = { [weak self] provider in
            guard let self else { return }
            self.providerSignIn.begin(provider, in: self.window)
        }
        setupView = v
        return v
    }

    private func buildStickySkillsContent() -> NSView {
        let view = StickySkillsSettingsView(width: contentWidth)
        stickySkillsView = view
        return view
    }

    private func buildSpeechContent() -> NSView {
        let view = WhisperSpeechSettingsView(width: contentWidth)
        view.onAction = { [weak view] action, repo in
            view?.model.perform(action, repo: repo)
            view?.render()
        }
        speechView = view
        return view
    }

    /// The routing half of the Hotkeys tab. Kept a builder of its own: every wire it owns — the shared
    /// sign-in presenter, the retry presenter, the weak ref `show()` re-measures through — survives the
    /// merge unchanged, and the surface is still constructible on its own for probes and renders.
    private func buildModelsPowerContent() -> ModelsPowerSettingsView {
        let v = ModelsPowerSettingsView(width: contentWidth)
        // D6: the inline rescue enters the SAME presenter the Setup tab does, for either provider. One
        // `providerSignIn` object serves both tabs, so there is no second connect implementation to keep in
        // step with this one.
        v.onConnectProvider = { [weak self] provider in
            guard let self else { return }
            self.providerSignIn.begin(provider, in: self.window)
        }
        v.onRetry = { [weak self] route, provider in
            guard let self else { return }
            self.retryConfirmationPresenter.present(
                route: route, failedProvider: provider, in: self.window)
        }
        modelsPowerView = v
        retryConfirmationPresenter.bind(v)
        return v
    }

    private func buildDictionaryContent() -> NSView {
        DictionarySettingsView(width: contentWidth)
    }

    private func buildNotesContent() -> NSView {
        NotesSettingsView(width: contentWidth)
    }

    private func buildHistoryContent() -> NSView {
        historyPane.makeEmbeddedView(size: NSSize(width: contentWidth, height: 500))
    }

    /// The Audio tab content (the former flat window: mic + meter + transcription + history), laid out
    /// top-to-bottom in a flipped view sized to its content.
    private func buildAudioContent() -> NSView {
        let AW = contentWidth
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: AW, height: 420))
        let L: CGFloat = 20, labelW: CGFloat = 92
        let sliderX: CGFloat = 116, sliderW: CGFloat = AW - sliderX - 72
        let valX: CGFloat = AW - 72, valW: CGFloat = 64
        let WIN = NSSize(width: AW, height: 420)

        root.addSubview(sectionHeader("METER", y: 16))

        // Microphone picker (option 0 = follow the system default; below it each input device by name).
        // Sits atop the METER block — the meter below previews the chosen mic. Shifts the rest of the
        // block down by `dy`.
        root.addSubview(plainLabel("Microphone", x: L, y: 45, w: labelW, bold: false))
        micPopup = NSPopUpButton(frame: NSRect(x: sliderX, y: 42, width: WIN.width - sliderX - L, height: 25),
                                 pullsDown: false)
        micPopup.target = self
        micPopup.action = #selector(micChanged)
        root.addSubview(micPopup)
        populateMicPopup()
        // Interop callout (ADR 0004, L3): local voice integrations follow this pin read-only through
        // shared defaults. ViddyDictate remains the only writer.
        micInUseLabel = noteLine(y: 68, height: 18, x: L, width: WIN.width - 2 * L)
        root.addSubview(micInUseLabel)
        micMeterNote = noteLine(y: 86, height: 16, x: L, width: WIN.width - 2 * L)
        micMeterNote.isHidden = true
        root.addSubview(micMeterNote)
        root.addSubview(hint("Available read-only to local voice integrations.",
                             y: 104, width: WIN.width - 2 * L, x: L))

        let dy: CGFloat = 94   // vertical shift applied to the meter rows below the mic picker + interop callout

        sensitivity = slider(at: 44 + dy, value: Settings.sensitivity, action: #selector(metersChanged),
                             label: "Sensitivity", L: L, labelW: labelW, sx: sliderX, sw: sliderW, into: root)
        sensitivityVal = valueLabel(at: 44 + dy, x: valX, w: valW, into: root)

        gain = slider(at: 74 + dy, value: Settings.gain, action: #selector(metersChanged),
                      label: "Gain", L: L, labelW: labelW, sx: sliderX, sw: sliderW, into: root)
        gainVal = valueLabel(at: 74 + dy, x: valX, w: valW, into: root)

        reactivity = slider(at: 104 + dy, value: Settings.reactivity, action: #selector(metersChanged),
                            label: "Reactivity", L: L, labelW: labelW, sx: sliderX, sw: sliderW, into: root)
        reactivityVal = valueLabel(at: 104 + dy, x: valX, w: valW, into: root)

        // live preview box
        let box = NSView(frame: NSRect(x: L, y: 138 + dy, width: WIN.width - 2 * L, height: 60))
        box.wantsLayer = true
        box.layer?.backgroundColor = Phosphor.panelBG.withAlphaComponent(0.85).cgColor
        box.layer?.cornerRadius = 8
        box.layer?.borderWidth = 1
        box.layer?.borderColor = Phosphor.green.withAlphaComponent(0.18).cgColor
        previewWave.frame = box.bounds
        previewWave.autoresizingMask = [.width, .height]
        box.addSubview(previewWave)
        root.addSubview(box)
        root.addSubview(hint("Speak to test the meter — adjust the sliders until it moves the way you like.",
                             y: 202 + dy, width: WIN.width - 2 * L, x: L))

        root.addSubview(sectionHeader("TRANSCRIPTION", y: 240 + dy))
        reduceSwitch = NSSwitch(frame: NSRect(x: L, y: 264 + dy, width: 40, height: 22))
        reduceSwitch.state = Settings.reduceRepeats ? .on : .off
        reduceSwitch.target = self
        reduceSwitch.action = #selector(toggleReduce)
        root.addSubview(reduceSwitch)
        root.addSubview(plainLabel("Reduce repeated-word hallucinations", x: L + 52, y: 266 + dy, w: WIN.width - L - 52 - L, bold: true))
        root.addSubview(hint("Turns off Whisper's condition-on-previous-text and cleans repeated / end-of-clip garbage before pasting.",
                             y: 290 + dy, width: WIN.width - 2 * L, x: L))

        root.addSubview(hint("Hotkeys — and the provider, model, effort and prompt each one runs — are editable on the Hotkeys tab; correction words on the Dictionary tab; past transcriptions on the History tab.",
                             y: 330 + dy, width: WIN.width - 2 * L, x: L))

        // The exact post-trim WAV sent to Whisper is retained locally under the same take UUID History
        // stores. ON by default so a future hallucination investigation has evidence; the user can stop new
        // retention or purge the ring without deleting any transcript rows.
        root.addSubview(sectionHeader("RECORDING DIAGNOSTICS", y: 382 + dy))
        retainAudioSwitch = NSSwitch(frame: NSRect(x: L, y: 406 + dy, width: 40, height: 22))
        retainAudioSwitch.state = Settings.retainDictationAudio ? .on : .off
        retainAudioSwitch.target = self
        retainAudioSwitch.action = #selector(toggleRetainAudio)
        root.addSubview(retainAudioSwitch)
        root.addSubview(plainLabel("Retain recent dictation audio", x: L + 52, y: 408 + dy,
                                   w: 270, bold: true))
        let purgeAudio = NSButton(title: "Delete retained audio…", target: self,
                                  action: #selector(purgeRetainedAudio))
        purgeAudio.bezelStyle = .rounded
        purgeAudio.frame = NSRect(x: WIN.width - L - 184, y: 402 + dy, width: 184, height: 30)
        root.addSubview(purgeAudio)
        root.addSubview(hint("Keeps only the 100 newest final takes in Application Support/"
            + "ViddyDictate/recordings. Files never leave this Mac; History rows with audio get a Play button.",
                             y: 438 + dy, width: WIN.width - 2 * L, x: L))

        // FULL HISTORY (L4): opt-in infinite per-day dictation log, separate from the rolling
        // "Past Transcriptions" window above. The hint says where the data lives (app-local, outside the
        // vaults) and that local search tools can read it.
        root.addSubview(sectionHeader("FULL HISTORY", y: 500 + dy))
        keepHistorySwitch = NSSwitch(frame: NSRect(x: L, y: 524 + dy, width: 40, height: 22))
        keepHistorySwitch.state = Settings.keepFullHistory ? .on : .off
        keepHistorySwitch.target = self
        keepHistorySwitch.action = #selector(toggleKeepHistory)
        root.addSubview(keepHistorySwitch)
        root.addSubview(plainLabel("Keep full dictation history", x: L + 52, y: 526 + dy, w: WIN.width - L - 52 - L, bold: true))
        let historyHint = NSTextField(wrappingLabelWithString:
            "When on, every dictation (all modes) is appended forever to a private per-day log at "
            + "~/Library/Application Support/ViddyDictate/history. That folder is outside your Obsidian "
            + "vaults and never synced; local tools can search this history. Off by default; the "
            + "\"Past Transcriptions\" list above is unaffected.")
        historyHint.font = .systemFont(ofSize: 10.5)
        historyHint.textColor = .tertiaryLabelColor
        historyHint.frame = NSRect(x: L, y: 550 + dy, width: WIN.width - 2 * L, height: 72)
        root.addSubview(historyHint)

        let finalH: CGFloat = 634 + dy   // content height for the scroll document view
        root.frame = NSRect(x: 0, y: 0, width: WIN.width, height: finalH)
        return root
    }

    /// One scroll document for the Appearance tab: the theme + size settings view at the top of the
    /// document.
    private func buildAppearanceContent() -> NSView {
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: 10))
        let appearance = AppearanceSettingsView(width: contentWidth)
        appearanceView = appearance
        appearance.frame.origin = .zero
        root.addSubview(appearance)
        root.frame.size.height = appearance.frame.maxY
        return root
    }

    // MARK: builders

    private func sectionHeader(_ s: String, y: CGFloat) -> NSTextField {
        SettingsSectionKit.sectionHeader(s, x: 20, y: y, width: contentWidth - 40)
    }

    private func plainLabel(_ s: String, x: CGFloat, y: CGFloat, w: CGFloat, bold: Bool) -> NSTextField {
        SettingsSectionKit.label(
            s, x: x, y: y, width: w, size: 12,
            weight: bold ? .medium : .regular, color: .labelColor)
    }

    /// A one-line grey note that truncates in the middle rather than wrapping.
    private func noteLine(y: CGFloat, height: CGFloat, x: CGFloat, width: CGFloat) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: 10.5)
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingMiddle
        field.usesSingleLineMode = true
        field.frame = NSRect(x: x, y: y, width: width, height: height)
        return field
    }

    private func hint(_ s: String, y: CGFloat, width: CGFloat, x: CGFloat) -> NSTextField {
        let field = SettingsSectionKit.wrapped(
            s, x: x, y: y, width: width, size: 10.5, color: .tertiaryLabelColor)
        field.frame.size.height = max(30, field.frame.height)
        return field
    }

    private func slider(at y: CGFloat, value: Float, action: Selector, label: String,
                        L: CGFloat, labelW: CGFloat, sx: CGFloat, sw: CGFloat, into root: NSView) -> NSSlider {
        root.addSubview(plainLabel(label, x: L, y: y + 1, w: labelW, bold: false))
        let s = NSSlider(value: Double(value), minValue: 0, maxValue: 1, target: self, action: action)
        s.frame = NSRect(x: sx, y: y, width: sw, height: 20)
        s.isContinuous = true
        root.addSubview(s)
        return s
    }

    private func valueLabel(at y: CGFloat, x: CGFloat, w: CGFloat, into root: NSView) -> NSTextField {
        let t = NSTextField(labelWithString: "")
        t.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        t.textColor = .secondaryLabelColor
        t.alignment = .right
        t.frame = NSRect(x: x, y: y + 1, width: w, height: 16)
        root.addSubview(t)
        return t
    }

    // MARK: actions

    @objc private func metersChanged() {
        Settings.sensitivity = Float(sensitivity.doubleValue)
        Settings.gain = Float(gain.doubleValue)
        Settings.reactivity = Float(reactivity.doubleValue)
        refreshValueLabels()
    }

    @objc private func toggleReduce() { Settings.reduceRepeats = (reduceSwitch.state == .on) }

    @objc private func toggleRetainAudio() {
        Settings.retainDictationAudio = (retainAudioSwitch.state == .on)
        Log.write("settings: retain-dictation-audio -> \(Settings.retainDictationAudio ? "ON" : "OFF")")
    }

    @objc private func purgeRetainedAudio() {
        let alert = NSAlert()
        alert.messageText = "Delete all retained dictation audio?"
        alert.informativeText = "This deletes the local WAV files only. Your transcription History rows remain. This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete Audio")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        AudioRetentionStore.shared.purge()
        Log.write("settings: retained dictation audio purge requested")
    }

    @objc private func toggleKeepHistory() {
        Settings.keepFullHistory = (keepHistorySwitch.state == .on)
        Log.write("settings: keep-full-dictation-history -> \(Settings.keepFullHistory ? "ON" : "OFF")")
    }

    // MARK: mic picker

    /// Fill the popup: option 0 = follow the system default, then each present input device by name.
    /// Each item carries its device UID in `representedObject` ("" for follow). If the pinned device is
    /// currently unplugged, add a disabled item for it so the choice stays visible (and persists) until
    /// the device returns; the recorder still falls back to the default in the meantime.
    private func populateMicPopup() {
        guard micPopup != nil else { return }
        micPopup.removeAllItems()
        micPopup.addItem(withTitle: "System Default (follow)")
        micPopup.lastItem?.representedObject = ""

        let pinned = Settings.inputDeviceUID
        var matched = pinned.isEmpty
        for dev in AudioDevices.inputDevices() {
            micPopup.addItem(withTitle: dev.name)
            micPopup.lastItem?.representedObject = dev.uid
            if dev.uid == pinned { matched = true }
        }
        if !pinned.isEmpty && !matched {
            let label = Settings.inputDeviceName.isEmpty ? "Pinned mic" : Settings.inputDeviceName
            micPopup.addItem(withTitle: "\(label) (unavailable)")
            micPopup.lastItem?.representedObject = pinned
            micPopup.lastItem?.isEnabled = false
        }
        if let item = micPopup.itemArray.first(where: { ($0.representedObject as? String) == pinned }) {
            micPopup.select(item)
        }
    }

    @objc private func micChanged() {
        let uid = (micPopup.selectedItem?.representedObject as? String) ?? ""
        Settings.inputDeviceUID = uid
        Settings.inputDeviceName = uid.isEmpty ? "" : (micPopup.selectedItem?.title ?? "")
        Log.write("settings: input device -> \(uid.isEmpty ? "system default" : uid)")
        // Re-point the live preview at the chosen mic so the meter previews the right device.
        if previewing { stopPreview(); startPreview() }
        refreshMicNote()
    }

    // MARK: which mic dictation uses

    private func startMicNoteTimer() {
        micNoteTimer?.invalidate()
        micNoteTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refreshMicNote()
        }
        refreshMicNote()
    }

    private func stopMicNoteTimer() {
        micNoteTimer?.invalidate()
        micNoteTimer = nil
    }

    private func setMicNote(_ text: String, meterNeeded: Bool) {
        micInUseLabel.stringValue = text
        micInUseLabel.toolTip = text
        micMeterNote.stringValue = "The meter below uses the picker."
        micMeterNote.isHidden = !meterNeeded
    }

    /// Shows the take's own device while one records; otherwise predicts the next take from a background
    /// read. Never writes a setting and never touches the picker.
    private func refreshMicNote() {
        micNoteGeneration += 1
        if window == nil { return }   // the controls are built on the first show()
        if let active = DictationInputState.current {
            setMicNote(DeckMicModel.activeText(name: active.name, followsDefault: active.followsDefault,
                                               viaDeck: active.viaDeck),
                       meterNeeded: DeckMicModel.meterNoteNeeded(nextDiffersFromPicker: false,
                                                                 activeDiffersFromPicker: active.differsFromPicker))
            return
        }
        guard window?.isVisible == true else { return }
        if micNoteBusy { micNotePending = true; return }
        micNoteBusy = true
        let uid = Settings.inputDeviceUID
        let gen = micNoteGeneration
        micNoteQueue.async { [weak self] in
            let signal = DeckMicSignal.read()
            let devices = AudioDevices.inputDevices().map { DeckMicModel.InputDevice(uid: $0.uid, name: $0.name) }
            let text = DeckMicModel.nextTakeText(signal: signal, devices: devices, userUID: uid,
                                                 defaultName: AudioDevices.defaultInputName())
            let differs = DeckMicModel.nextDiffersFromPicker(signal: signal, devices: devices, userUID: uid)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.micNoteBusy = false
                if gen == self.micNoteGeneration, self.window?.isVisible == true,
                   DictationInputState.current == nil {
                    self.setMicNote(text, meterNeeded: DeckMicModel.meterNoteNeeded(
                        nextDiffersFromPicker: differs, activeDiffersFromPicker: nil))
                }
                if self.micNotePending {
                    self.micNotePending = false
                    self.refreshMicNote()
                }
            }
        }
    }

    @objc private func resetDefaults() {
        Settings.resetToDefaults()
        sensitivity.doubleValue = Double(Settings.sensitivity)
        gain.doubleValue = Double(Settings.gain)
        reactivity.doubleValue = Double(Settings.reactivity)
        reduceSwitch.state = Settings.reduceRepeats ? .on : .off
        retainAudioSwitch.state = Settings.retainDictationAudio ? .on : .off
        refreshValueLabels()
    }

    @objc private func closeWindow() { window?.close() }

    private func refreshValueLabels() {
        sensitivityVal.stringValue = String(format: "%.0f dB", Settings.floorDb)
        gainVal.stringValue = String(format: "x%.1f", Settings.linearGain)
        reactivityVal.stringValue = "\(Int(Settings.reactivity * 100))%"
    }
}

/// The visual half of the consolidated Appearance tab: the one monochromatic theme color (the macOS
/// color panel via a color well), a live preview of the derived shades, and the one HUD-size slider
/// with a drawn size preview.
private final class AppearanceSettingsView: NSView {
    private weak var trayCardView: NSView?

    func scrollTrayIntoView() {
        guard let card = trayCardView else { return }
        card.scrollToVisible(card.bounds.insetBy(dx: 0, dy: -12))
    }

    private static func trayPositionSummary() -> String {
        guard ScreenshotTrayModel.position(Settings.screenshotTrayCorner) == .custom,
              let savedID = Settings.screenshotTrayCustomLocations.lastDisplay else { return "" }
        let screen = NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return false }
            return UUID(uuidString: CFUUIDCreateString(nil, uuid) as String) == savedID
        }
        return "Custom · " + (screen?.localizedName ?? "Saved display unavailable")
    }

    override var isFlipped: Bool { true }

    private var uiSizeSlider: NSSlider!
    private var uiSizeVal: NSTextField!
    private var sizePreview: HUDSizePreviewView!
    private var colorWell: NSColorWell!
    private var themePreview: ThemePreviewView!
    private var hideCaptureSwitch: NSSwitch!

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        let L: CGFloat = 20

        addSubview(sectionHeader("THEME COLOR", y: 16))
        let themeCard = SettingsSectionKit.card(
            frame: NSRect(x: L, y: 38, width: width - 2 * L, height: 188),
            identifier: "card.appearance-theme")
        addSubview(themeCard)
        themeCard.addSubview(plainLabel("Color", x: 14, y: 13, w: 82, bold: false))
        colorWell = NSColorWell(frame: NSRect(x: 96, y: 8, width: 50, height: 26))
        colorWell.identifier = NSUserInterfaceItemIdentifier("theme-color")
        colorWell.color = Phosphor.accent
        colorWell.target = self
        colorWell.action = #selector(themeColorChanged)
        themeCard.addSubview(colorWell)
        let resetColor = NSButton(title: "Reset to green", target: self, action: #selector(resetThemeColor))
        resetColor.bezelStyle = .rounded
        resetColor.identifier = NSUserInterfaceItemIdentifier("theme-color-reset")
        resetColor.frame = NSRect(x: 158, y: 7, width: 140, height: 28)
        themeCard.addSubview(resetColor)
        themeCard.addSubview(hint("Pick one color; the whole app derives its shades from it — the panels, the dictation HUD, and the sticky notes. Opens the macOS color panel (wheel, brightness/saturation, hex, eyedropper).",
                                  y: 42, width: themeCard.bounds.width - 28, x: 14))

        themePreview = ThemePreviewView(
            frame: NSRect(x: 14, y: 82, width: themeCard.bounds.width - 28, height: 92))
        themePreview.identifier = NSUserInterfaceItemIdentifier("theme-preview")
        themeCard.addSubview(themePreview)

        let sizeHeaderY = themeCard.frame.maxY + 16
        addSubview(sectionHeader("UI SIZE", y: sizeHeaderY))
        let sizeCard = SettingsSectionKit.card(
            frame: NSRect(x: L, y: sizeHeaderY + 22, width: width - 2 * L, height: 176),
            identifier: "card.appearance-size")
        addSubview(sizeCard)
        let labelW: CGFloat = 82
        let sliderX: CGFloat = 96
        let valX = sizeCard.bounds.width - 58
        let valW: CGFloat = 44
        let sliderW = valX - sliderX - 8

        sizeCard.addSubview(plainLabel("UI size", x: 14, y: 14, w: labelW, bold: false))
        uiSizeSlider = NSSlider(value: Settings.hudUIScale,
                                minValue: Settings.hudUIScaleRange.lowerBound,
                                maxValue: Settings.hudUIScaleRange.upperBound,
                                target: self, action: #selector(uiSizeChanged))
        uiSizeSlider.identifier = NSUserInterfaceItemIdentifier("hud-ui-scale")
        uiSizeSlider.frame = NSRect(x: sliderX, y: 13, width: sliderW, height: 20)
        uiSizeSlider.isContinuous = true
        sizeCard.addSubview(uiSizeSlider)
        uiSizeVal = valueLabel(at: 13, x: valX, w: valW, into: sizeCard)
        uiSizeVal.stringValue = "\(Int(round(Settings.hudUIScale * 100)))%"
        sizeCard.addSubview(hint("Size of the dictation pill, its toasts, the answer box and the thinking ring, all together. 100% is today's size.",
                                 y: 37, width: sizeCard.bounds.width - 28, x: 14))

        sizePreview = HUDSizePreviewView(
            frame: NSRect(x: 14, y: 78, width: sizeCard.bounds.width - 28, height: 84))
        sizeCard.addSubview(sizePreview)

        let captureHeaderY = sizeCard.frame.maxY + 16
        addSubview(sectionHeader("SCREEN CAPTURE", y: captureHeaderY))
        let captureCard = SettingsSectionKit.card(
            frame: NSRect(x: L, y: captureHeaderY + 22, width: width - 2 * L, height: 10),
            identifier: "card.appearance-capture")
        addSubview(captureCard)
        hideCaptureSwitch = NSSwitch(frame: NSRect(x: 14, y: 12, width: 40, height: 22))
        hideCaptureSwitch.identifier = NSUserInterfaceItemIdentifier("hide-hud-from-capture")
        hideCaptureSwitch.state = Settings.hideHUDFromCapture ? .on : .off
        hideCaptureSwitch.target = self
        hideCaptureSwitch.action = #selector(toggleHideHUDFromCapture)
        captureCard.addSubview(hideCaptureSwitch)
        captureCard.addSubview(plainLabel("Hide HUD from screenshots and recordings",
                                          x: 66, y: 14, w: captureCard.bounds.width - 80, bold: true))
        let captureHint = hint("Hidden from screenshots and recordings. Still shown while you're in RustDesk on the Steam Deck.",
                               y: 42, width: captureCard.bounds.width - 28, x: 14)
        captureCard.addSubview(captureHint)
        captureCard.frame.size.height = captureHint.frame.maxY + 10

        let trayY = captureCard.frame.maxY + 16
        addSubview(sectionHeader("SCREENSHOT TRAY", y: trayY))
        let trayCard = SettingsSectionKit.card(frame: NSRect(x: L, y: trayY + 22, width: width - 2 * L, height: 360), identifier: "card.screenshot-tray")
        addSubview(trayCard)
        trayCardView = trayCard
        let enabled = NSSwitch(frame: NSRect(x: 14, y: 12, width: 40, height: 22)); enabled.state = Settings.screenshotTrayEnabled ? .on : .off
        enabled.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-enabled"); enabled.target = self; enabled.action = #selector(toggleScreenshotTray(_:)); trayCard.addSubview(enabled)
        trayCard.addSubview(plainLabel("Show new screenshots", x: 66, y: 14, w: 210, bold: true))
        let duration = NSComboBox(frame: NSRect(x: 14, y: 44, width: 190, height: 26))
        duration.isEditable = true
        duration.addItems(withObjectValues: ["10 seconds", "30 seconds", "1 minute", "5 minutes", "Until I dismiss it"])
        if let preset = ScreenshotTrayModel.durationPresets.firstIndex(of: Settings.screenshotTrayDurationSeconds) { duration.selectItem(at: preset) }
        else { duration.stringValue = String(Settings.screenshotTrayDurationSeconds) }
        duration.target = self; duration.action = #selector(screenshotDurationChanged(_:)); trayCard.addSubview(duration)
        trayCard.addSubview(plainLabel("Position", x: 214, y: 47, w: 60, bold: false))
        let corner = NSPopUpButton(frame: NSRect(x: 278, y: 44, width: 150, height: 26), pullsDown: false)
        corner.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-position")
        for position in ScreenshotTrayModel.Position.allCases {
            let title: String
            switch position {
            case .lowerRight: title = "Lower right"
            case .lowerLeft: title = "Lower left"
            case .upperRight: title = "Upper right"
            case .upperLeft: title = "Upper left"
            case .custom: title = "Custom"
            }
            corner.addItem(withTitle: title)
            corner.lastItem?.representedObject = position.rawValue
        }
        corner.target = self; corner.action = #selector(screenshotCornerChanged(_:)); trayCard.addSubview(corner)
        let place = NSButton(title: "Place the tray now", target: self, action: #selector(placeScreenshotTray))
        place.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-place")
        place.frame = NSRect(x: 14, y: 78, width: 160, height: 26)
        trayCard.addSubview(place)
        let reset = NSButton(title: "Reset position", target: self, action: #selector(resetScreenshotTrayPosition))
        reset.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-reset-position")
        reset.frame = NSRect(x: 184, y: 78, width: 140, height: 26)
        trayCard.addSubview(reset)
        let moveStatus = ScreenshotFolderStatusLabel(labelWithString: "")
        moveStatus.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-move-status")
        moveStatus.font = .systemFont(ofSize: 10.5); moveStatus.textColor = .secondaryLabelColor
        moveStatus.frame = NSRect(x: 14, y: 110, width: trayCard.bounds.width - 28, height: 16)
        moveStatus.maximumNumberOfLines = 1
        moveStatus.lineBreakMode = .byTruncatingTail
        trayCard.addSubview(moveStatus)
        let refreshMoveStatus = { [weak moveStatus] in
            let summary = Self.trayPositionSummary()
            let status = (NSApp.delegate as? AppDelegate)?.trayPlacementStatus ?? ""
            // The retained controller status can already be the healthy Custom summary.
            // Keep distinct failure/fallback details alongside the saved-display summary.
            let message = [summary, status == summary ? "" : status]
                .filter { !$0.isEmpty }.joined(separator: " — ")
            moveStatus?.stringValue = message
            moveStatus?.toolTip = message
        }
        refreshMoveStatus()
        moveStatus.statusObserver = NotificationCenter.default.addObserver(forName: Notification.Name("VDScreenshotTrayMoveStatus"), object: nil, queue: .main) { _ in
            refreshMoveStatus()
        }
        moveStatus.settingsObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            refreshMoveStatus()
        }
        let hover = NSSwitch(frame: NSRect(x: 14, y: 140, width: 40, height: 22)); hover.state = Settings.screenshotTrayHoverEnlarge ? .on : .off
        hover.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-hover-enlarge"); hover.target = self; hover.action = #selector(toggleScreenshotHover(_:)); trayCard.addSubview(hover)
        trayCard.addSubview(plainLabel("Enlarge while hovering", x: 66, y: 142, w: 230, bold: false))
        trayCard.addSubview(hint("Off by default. Turn on to enlarge previews.", y: 166, width: trayCard.bounds.width - 80, x: 66))
        let cleanup = NSSwitch(frame: NSRect(x: 14, y: 210, width: 40, height: 22)); cleanup.state = Settings.screenshotTrayCleanup ? .on : .off
        cleanup.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-cleanup"); cleanup.target = self; cleanup.action = #selector(toggleScreenshotCleanup(_:)); trayCard.addSubview(cleanup)
        trayCard.addSubview(plainLabel("Clean up screenshots I use", x: 66, y: 212, w: 250, bold: false))
        trayCard.addSubview(hint("Enter 5–3600 seconds (0 = until dismissed). Drag copies stay available for 24 hours.", y: 237, width: trayCard.bounds.width - 28, x: 14))
        let folderRow = NSTextField(labelWithString: "")
        folderRow.frame = NSRect(x: 14, y: 270, width: trayCard.bounds.width - 28, height: 18)
        folderRow.font = .systemFont(ofSize: 11)
        folderRow.lineBreakMode = .byTruncatingMiddle
        trayCard.addSubview(folderRow)
        let chooseFolder = NSButton(title: "Choose…", target: self, action: #selector(chooseScreenshotFolder))
        chooseFolder.frame = NSRect(x: 14, y: 292, width: 100, height: 26)
        trayCard.addSubview(chooseFolder)
        let automaticFolder = NSButton(title: "Use automatic", target: self, action: #selector(automaticScreenshotFolder))
        automaticFolder.frame = NSRect(x: 124, y: 292, width: 130, height: 26)
        trayCard.addSubview(automaticFolder)
        let initialFolderStatus = ScreenshotFolder.status(custom: Settings.screenshotTrayFolderPath,
            enabled: Settings.screenshotTrayEnabled, readable: ScreenshotFolder.lastListingReadable)
        let folderStatus = ScreenshotFolderStatusLabel(labelWithString: initialFolderStatus)
        folderStatus.identifier = NSUserInterfaceItemIdentifier("screenshot-tray-folder-status")
        folderStatus.font = .systemFont(ofSize: 10.5); folderStatus.textColor = .secondaryLabelColor
        folderStatus.frame = NSRect(x: 14, y: 330, width: trayCard.bounds.width - 28, height: 16)
        trayCard.addSubview(folderStatus)
        let refreshFolderControls = { [weak folderRow, weak chooseFolder, weak automaticFolder, weak folderStatus, weak enabled, weak duration, weak corner, weak place, weak reset, weak hover, weak cleanup] in
            let active = Settings.screenshotTrayEnabled
            enabled?.state = active ? .on : .off
            duration?.isEnabled = active
            corner?.isEnabled = true
            place?.isEnabled = true
            reset?.isEnabled = !Settings.screenshotTrayCustomLocations.displays.isEmpty
            refreshMoveStatus()
            hover?.isEnabled = active
            hover?.state = Settings.screenshotTrayHoverEnlarge ? .on : .off
            cleanup?.isEnabled = active
            if let item = corner?.itemArray.first(where: { ($0.representedObject as? String) == Settings.screenshotTrayCorner }) { corner?.select(item) }
            let custom = Settings.screenshotTrayFolderPath
            let folder = (Settings.screenshotTrayEnabled ? (NSApp.delegate as? AppDelegate)?.watchedScreenshotFolder : nil)
                ?? ScreenshotFolder.resolve(custom: custom)
            let path = ((folder?.path ?? custom) as NSString).abbreviatingWithTildeInPath
            let mode = custom.isEmpty ? "Automatic: follows macOS" : "Custom"
            folderRow?.stringValue = "Folder: \(path) (\(mode))"
            folderRow?.toolTip = folder?.path ?? custom
            chooseFolder?.isEnabled = Settings.screenshotTrayEnabled
            automaticFolder?.isEnabled = Settings.screenshotTrayEnabled && !custom.isEmpty
            folderStatus?.stringValue = ScreenshotFolder.status(custom: custom,
                enabled: Settings.screenshotTrayEnabled, readable: ScreenshotFolder.lastListingReadable)
        }
        folderStatus.statusObserver = NotificationCenter.default.addObserver(forName: Notification.Name("VDScreenshotFolderStatus"), object: nil, queue: .main) { _ in
            refreshFolderControls()
        }
        refreshFolderControls()
        folderStatus.settingsObserver = NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { _ in refreshFolderControls() }
        frame = NSRect(x: 0, y: 0, width: width, height: trayCard.frame.maxY + 16)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func sectionHeader(_ text: String, y: CGFloat) -> NSTextField {
        SettingsSectionKit.sectionHeader(text, x: 20, y: y, width: frame.width - 40)
    }

    private func plainLabel(
        _ text: String,
        x: CGFloat,
        y: CGFloat,
        w: CGFloat,
        bold: Bool
    ) -> NSTextField {
        SettingsSectionKit.label(
            text, x: x, y: y, width: w, size: 12,
            weight: bold ? .medium : .regular, color: .labelColor)
    }

    private func hint(_ text: String, y: CGFloat, width: CGFloat, x: CGFloat) -> NSTextField {
        let field = SettingsSectionKit.wrapped(
            text, x: x, y: y, width: width, size: 10.5, color: .tertiaryLabelColor)
        field.frame.size.height = max(30, field.frame.height)
        return field
    }

    private func valueLabel(at y: CGFloat, x: CGFloat, w: CGFloat, into parent: NSView) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.textColor = .secondaryLabelColor
        field.alignment = .right
        field.frame = NSRect(x: x, y: y + 1, width: w, height: 16)
        parent.addSubview(field)
        return field
    }

    @objc private func uiSizeChanged() {
        Settings.hudUIScale = uiSizeSlider.doubleValue
        uiSizeVal.stringValue = "\(Int(round(Settings.hudUIScale * 100)))%"
        sizePreview.needsDisplay = true
    }

    /// The color well changed (continuous, so this fires while the user drags in the color panel). Persist the
    /// hex value through Settings and repaint the local preview.
    @objc private func themeColorChanged() {
        Settings.themeColorHex = Phosphor.hexString(colorWell.color)
        themePreview?.needsDisplay = true
    }

    /// Restore the default phosphor green.
    @objc private func resetThemeColor() {
        Settings.themeColorHex = Phosphor.defaultAccentHex
        colorWell.color = Phosphor.accent
        themePreview?.needsDisplay = true
    }

    @objc private func chooseScreenshotFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = (Settings.screenshotTrayEnabled ? (NSApp.delegate as? AppDelegate)?.watchedScreenshotFolder : nil)
            ?? ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Settings.screenshotTrayFolderPath = url.path
    }
    @objc private func automaticScreenshotFolder() { Settings.screenshotTrayFolderPath = "" }
    @objc private func toggleScreenshotTray(_ sender: NSSwitch) { Settings.screenshotTrayEnabled = sender.state == .on }
    @objc private func screenshotDurationChanged(_ sender: NSComboBox) {
        if let n = Int(sender.stringValue) { Settings.screenshotTrayDurationSeconds = ScreenshotTrayModel.duration(n) }
        else if sender.indexOfSelectedItem >= 0 && sender.indexOfSelectedItem < ScreenshotTrayModel.durationPresets.count {
            Settings.screenshotTrayDurationSeconds = ScreenshotTrayModel.durationPresets[sender.indexOfSelectedItem]
        }
        else { Settings.screenshotTrayDurationSeconds = 60 }
        if let preset=ScreenshotTrayModel.durationPresets.firstIndex(of:Settings.screenshotTrayDurationSeconds) { sender.selectItem(at:preset) }
        else { sender.stringValue=String(Settings.screenshotTrayDurationSeconds) }
    }
    @objc private func screenshotCornerChanged(_ sender: NSPopUpButton) {
        guard let value = sender.selectedItem?.representedObject as? String else { return }
        let locations = Settings.screenshotTrayCustomLocations
        if ScreenshotTrayModel.position(value) == .custom && locations.lastDisplay == nil {
            // Keep the committed selection until a successful drop; cancellation changes nothing.
            sender.select(sender.itemArray.first { ($0.representedObject as? String) == Settings.screenshotTrayCorner })
            placeScreenshotTray()
        } else {
            Settings.screenshotTrayCorner = value
        }
    }
    @objc private func placeScreenshotTray() { (NSApp.delegate as? AppDelegate)?.startTrayMove(on: window?.screen) }
    @objc private func resetScreenshotTrayPosition() { Settings.resetScreenshotTrayPosition() }
    @objc private func toggleScreenshotHover(_ sender: NSSwitch) { Settings.screenshotTrayHoverEnlarge = sender.state == .on }
    @objc private func toggleScreenshotCleanup(_ sender: NSSwitch) { Settings.screenshotTrayCleanup = sender.state == .on }

    @objc private func toggleHideHUDFromCapture() {
        Settings.hideHUDFromCapture = (hideCaptureSwitch.state == .on)
        Log.write("settings: hide-hud-from-capture -> \(Settings.hideHUDFromCapture ? "ON" : "OFF")")
    }
}

/// Rendering contract for the device-authorization code, owned in one place so the presenter and its
/// GUI probe cannot drift apart.
///
/// An `NSAlert` computes its layout when it is presented and never re-lays-out afterwards. Assigning
/// `informativeText` while the sheet is already on screen does swap the string into the text field, but
/// the field keeps its original height and the window never grows, so the added lines are clipped away
/// unseen. The one-time code therefore MUST NOT arrive via `informativeText`; it goes into a
/// fixed-size accessory field that is already big enough before the sheet is shown.
enum CodexDeviceCodePresentation {
    static let awaitingText = "waiting for code…"
    static let noCodeText = "no code received"
    static let fieldSize = NSSize(width: 320, height: 30)

    static func makeCodeField() -> NSTextField {
        let field = NSTextField(labelWithString: awaitingText)
        field.font = NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold)
        field.alignment = .center
        field.isSelectable = true
        field.lineBreakMode = .byClipping
        field.setFrameSize(fieldSize)
        return field
    }

    /// True when the field's current string renders inside its own frame. The original defect was a
    /// string that did not fit and was silently clipped, so "it fits" is the assertion that bites.
    static func textFits(_ field: NSTextField) -> Bool {
        field.attributedStringValue.size().width <= field.frame.width
    }
}

/// Internal rather than private since P9: the provider-onboarding surface and the Models & Power card both
/// reach the Codex device login through `ProviderSignInPresenter`, which owns one of these. W4 requires ONE
/// code path for getting a provider connected, so this presenter has exactly one owner above it.
final class CodexConnectionPresenter {
    private var connectionAlert: NSAlert?
    private var codeField: NSTextField?
    private var openedVerificationURL: URL?
    /// Called when the attempt is over, whichever way it ended, so a host can RE-MEASURE. Success is never
    /// inferred from this callback firing.
    private var onFinished: (() -> Void)?

    func present(in window: NSWindow?, onFinished: (() -> Void)? = nil) {
        guard let window else { return }
        self.onFinished = onFinished
        let connected = Settings.modelsPower.availabilityState(for: .codex).canRun
        let alert = NSAlert()
        alert.messageText = connected ? "Reconnect Codex" : "Connect Codex"
        alert.informativeText = "ViddyDictate will use ChatGPT subscription device authorization in its dedicated Codex home. It never copies your normal Codex state and never accepts an API key. No route or default changes during connection."
        alert.alertStyle = .informational
        alert.addButton(withTitle: connected ? "Reconnect" : "Connect")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                self.finish()
                return
            }
            self.beginDeviceLogin(in: window)
        }
    }

    private func finish() {
        let callback = onFinished
        onFinished = nil
        callback?()
    }

    private func beginDeviceLogin(in window: NSWindow) {
        let progress = NSAlert()
        progress.messageText = "Connect Codex"
        // Every word that has to be readable later is set BEFORE presenting, because the sheet's layout
        // is frozen once it is shown (see CodexDeviceCodePresentation). Only the accessory field's
        // string changes afterwards.
        progress.informativeText = "A browser page is opening. Enter the one-time code below to authorize ViddyDictate's dedicated Codex home, then come back here. ViddyDictate is waiting…"
        progress.alertStyle = .informational
        let field = CodexDeviceCodePresentation.makeCodeField()
        progress.accessoryView = field
        codeField = field
        progress.addButton(withTitle: "Cancel")
        connectionAlert = progress
        openedVerificationURL = nil
        progress.beginSheetModal(for: window) { [weak self, weak progress] _ in
            guard let self, let progress, self.connectionAlert === progress else { return }
            self.connectionAlert = nil
            self.codeField = nil
            CodexConnectionController.shared.cancelDeviceLogin()
        }

        CodexConnectionController.shared.startDeviceLogin(
            onInstructions: { [weak self, weak progress] info in
                guard let self, let progress, self.connectionAlert === progress else { return }
                if let url = info.verificationURL, self.openedVerificationURL != url {
                    self.openedVerificationURL = url
                    NSWorkspace.shared.open(url)
                }
                self.codeField?.stringValue =
                    info.userCode ?? CodexDeviceCodePresentation.noCodeText
            },
            completion: { [weak self, weak progress] state in
                guard let self else { return }
                if let progress, self.connectionAlert === progress {
                    self.connectionAlert = nil
                    self.codeField = nil
                    if progress.window.sheetParent != nil { window.endSheet(progress.window) }
                }
                self.presentResult(state, in: window)
                self.finish()
            })
    }

    private func presentResult(_ state: CodexConnectionState, in window: NSWindow) {
        let alert = NSAlert()
        switch state {
        case .connected:
            alert.messageText = "Codex connected"
            alert.informativeText = "The dedicated ViddyDictate home is authenticated with ChatGPT. Existing route choices are unchanged, and no route moves to Codex's staff picks until you choose them."
            alert.alertStyle = .informational
        case .disconnected:
            alert.messageText = "Codex not connected"
            alert.informativeText = "Device authorization did not complete. No route or provider default changed."
            alert.alertStyle = .warning
        case .unavailable(let reason):
            alert.messageText = "Codex unavailable"
            alert.informativeText = reason
            alert.alertStyle = .warning
        }
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
}

private final class RetryConfirmationPresenter {
    private weak var view: ModelsPowerSettingsView?

    func bind(_ view: ModelsPowerSettingsView) {
        self.view = view
        syncPendingRetry()
    }

    func syncPendingRetry() {
        guard let view else { return }
        view.clearRetryAvailability()
        if let summary = TextTransformRetryCenter.shared.summary {
            view.setRetryAvailable(true, for: summary.route, provider: summary.failedProvider)
        }
    }

    /// Present only explicitly named, currently available provider bundles. Clicking one named button is
    /// the confirmation; the retry center then consumes the exact pending generation and dispatches once.
    func present(route: LLMRouteID, failedProvider: LLMProvider, in window: NSWindow?) {
        guard let window,
              let summary = TextTransformRetryCenter.shared.summary,
              summary.route == route, summary.failedProvider == failedProvider else {
            syncPendingRetry()
            return
        }
        let eligible = TextTransformRetryCenter.eligibleProviderBundles(
            for: summary, settings: Settings.modelsPower)
        let alert = NSAlert()
        alert.messageText = "Retry \(ModelsPowerSettingsView.displayName(for: route))"
        if eligible.isEmpty {
            alert.informativeText = "\(summary.safeFailureText). No configured provider for this route is currently available. The original text and landing state remain unchanged."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window)
            return
        }
        alert.informativeText = "\(summary.safeFailureText). Choose exactly one provider to run once. This does not change the route's saved provider, and no fallback is automatic."
        alert.alertStyle = .warning
        for (provider, _) in eligible {
            alert.addButton(withTitle: "Retry \(ModelsPowerSettingsView.displayName(for: provider))")
        }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard index >= 0, index < eligible.count else { return }
            let (_, bundle) = eligible[index]
            if !TextTransformRetryCenter.shared.retry(
                summaryID: summary.id, explicitlyUsing: bundle) {
                self.syncPendingRetry()
            }
        }
    }
}

/// A small live preview of the current theme on the Appearance tab: a rounded phosphor panel showing the
/// accent as a glowing heading + border, a muted subtitle, and three derived "cell" chips — so the user sees
/// the derived shades update as he drags the macOS color panel. Reads `Phosphor.current`, so a
/// `needsDisplay` repaints it to the freshly-picked accent.
private final class ThemePreviewView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let p = Phosphor.current
        let r = bounds.insetBy(dx: 1, dy: 1)
        let panel = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        p.noteBodyBG.setFill(); panel.fill()
        p.green.withAlphaComponent(0.5).setStroke(); panel.lineWidth = 1; panel.stroke()

        let shadow = NSShadow(); shadow.shadowColor = p.green.withAlphaComponent(0.6); shadow.shadowBlurRadius = 6
        let heading = NSAttributedString(string: "ViddyDictate", attributes: [
            .font: NSFont(name: Phosphor.font, size: 15) ?? .systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: p.green, .kern: 1.5, .shadow: shadow,
        ])
        heading.draw(at: NSPoint(x: r.minX + 14, y: r.minY + 12))

        let sub = NSAttributedString(string: "sample theme preview", attributes: [
            .font: NSFont(name: Phosphor.font, size: 11) ?? .systemFont(ofSize: 11),
            .foregroundColor: p.noteMutedText,
        ])
        sub.draw(at: NSPoint(x: r.minX + 14, y: r.minY + 36))

        // Three derived "cell" chips: idle, selected, accent — the shades panels/cells actually use.
        let chipY = r.minY + 58, chipW: CGFloat = 34, chipH: CGFloat = 20, gap: CGFloat = 8
        let chips: [(NSColor, NSColor)] = [
            (p.cellOff, p.green.withAlphaComponent(0.35)),
            (p.cellOn,  p.green.withAlphaComponent(0.70)),
            (p.green,   p.green),
        ]
        var x = r.minX + 14
        for (fill, stroke) in chips {
            let chip = NSBezierPath(roundedRect: NSRect(x: x, y: chipY, width: chipW, height: chipH), xRadius: 5, yRadius: 5)
            fill.setFill(); chip.fill()
            stroke.setStroke(); chip.lineWidth = 1; chip.stroke()
            x += chipW + gap
        }
    }
}

/// A drawn preview of the HUD UI size: a mouse-pointer arrow beside the scope-pill capsule, both
/// scaled by the live `Settings.hudUIScale`. Not a second HUD — just the relative size cue for the
/// Appearance > UI size slider.
private final class HUDSizePreviewView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let scale = Settings.hudUIScale
        let capsule = HUDSizePreviewMetrics.capsuleSize(forScale: scale)
        let arrowH = HUDSizePreviewMetrics.arrowHeight(forScale: scale)
        let step = round(arrowH * 0.5)
        let groupH = step + capsule.height
        let inset: CGFloat = 12
        let tip = NSPoint(x: bounds.minX + inset, y: bounds.minY + round((bounds.height - groupH) / 2))

        // Mouse-pointer arrow glyph: a filled polygon in phosphor green, tip at the group's top-left.
        let arrow = NSBezierPath()
        arrow.move(to: tip)
        arrow.line(to: NSPoint(x: tip.x + 0.75 * arrowH, y: tip.y + 0.45 * arrowH))
        arrow.line(to: NSPoint(x: tip.x + 0.45 * arrowH, y: tip.y + 0.45 * arrowH))
        arrow.line(to: NSPoint(x: tip.x + 0.45 * arrowH, y: tip.y + arrowH))
        arrow.line(to: NSPoint(x: tip.x + 0.20 * arrowH, y: tip.y + 0.62 * arrowH))
        arrow.close()
        Phosphor.green.setFill()
        arrow.fill()

        // The capsule, round(arrowH * 0.5) right of and below the tip.
        let capOrigin = NSPoint(x: tip.x + step, y: tip.y + step)
        let capPath = NSBezierPath(roundedRect: NSRect(origin: capOrigin, size: capsule),
                                   xRadius: capsule.height / 2, yRadius: capsule.height / 2)
        Phosphor.panelBG.withAlphaComponent(0.8).setFill()
        capPath.fill()
        Phosphor.green.withAlphaComponent(0.5).setStroke()
        capPath.lineWidth = 1
        capPath.stroke()
    }
}

private final class ScreenshotFolderStatusLabel: NSTextField {
    var statusObserver: NSObjectProtocol?
    var settingsObserver: NSObjectProtocol?
    deinit {
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }
}
