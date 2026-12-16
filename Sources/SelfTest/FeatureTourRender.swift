import Cocoa

/// Offscreen render-to-PNG seam for the Feature Tour (`--feature-tour-render <outdir>`), G8.
///
/// In-process render, not a screen capture (screen capture from an agent shell is TCC-blocked), built through the
/// controller's own `makePageView(_:)` with every live fact stubbed: the hotkey map, the permissions, the hotkey
/// tap, and the local apps. The stubs answer from memory, so nothing is measured, started or opened.
///
/// Every page and variant is rendered twice, under the light and the dark system appearance (`NSApp.appearance`
/// = `.aqua`, then `.darkAqua`), because what the user's Mac is set to must not change what the tour shows, and
/// the two renders must come out the same. Each is hosted in a window, as in the app. The page paints its own
/// opaque phosphor panel, so the capture is what the window shows. (The S7 gate captured a page that painted no
/// backdrop onto transparency, so its PNGs showed white-on-nothing: a blank top, blank white pills for Back, Skip
/// tour and the Settings link, and only the green dot of eleven.)
///
/// PNGs written under `<outdir>`, each as `<name>-light.png` and `<name>-dark.png`, plus `<name>.png` (the dark
/// pass, the name earlier runs used):
///   - `tour-page-01-welcome` ... `tour-page-14-staying-current` - every page at the default UI size.
///     Stubbed facts: Microphone not granted, Accessibility and Input Monitoring granted, no hotkey tap in this
///     launch (so page 3's practice box reads "Relaunch ViddyDictate, then try here."), LM Studio running with
///     two models and Ollama installed but not running.
///   - `tour-page-01-welcome-largest-ui`, `tour-page-08-local-models-largest-ui` - pages 1 and 8 with the
///     app's UI size settings (HUD and pill) at their largest. The tour has no size setting of its own, so these
///     must match the default layout point for point.
///   - `tour-page-03-dictation-ready` - the practice box live (tap installed), editable.
///   - `tour-page-03-dictation-grant-first` - Input Monitoring still off: grant first, then relaunch.
///   - `tour-page-03-dictation-rebound` - lock rebound to K: the body and the keys card both say K.
///   - `tour-page-08-local-models-checking` - before the local apps measurement lands: CHECKING.
///
/// What a screenshot cannot assert, and this gate does: every page carries ink; no text is clipped or truncated
/// by its own frame (after the layout pass AppKit runs before a draw); every page has Back, Next (Done on the
/// last), Skip tour and the dots, below its content; all pages share one height that fits the window without
/// scrolling; and pages 2 and 8 show their live rows in the words of the surfaces they come from.
///
/// And that the text is VISIBLE, which page-wide ink never proved (the cards alone supply it):
///   - every label, by colour resolution (`SelfTestRenderCapture.textContrast`): its text colour and every fill
///     behind it, resolved under the appearance it is drawn in, at 4.5:1 or better;
///   - the page title, present, non-empty, and 4.5:1 both by colour resolution and in the rendered pixels;
///   - every button title, non-empty, and 4.5:1 against its own bezel in the rendered pixels (a bezel's colour is
///     not readable from AppKit). The tour shows no disabled buttons (page 1 hides Back), so in practice every
///     visible button meets 4.5:1; the disabled-control exemption below stays only as WCAG's rule for future use;
///   - the capture is opaque, so the PNG is what the window shows, and the light and dark renders are the same
///     pixels, so the system appearance does not reach the tour;
///   - no empty title, body line or button title;
///   - exactly as many page dots as pages, counted in the rendered pixels at 3:1 against the backdrop, with the
///     current one a different colour from the rest.
///
/// The chord keyboard (VDTOUR slice 3): every page above is captured at its first chord's `tap` frame, with Reduce
/// Motion read as off, and Dictation also at each phase (`tour-page-03-dictation-phase-<phase>`). The gate records
/// each page's natural height with and without the keyboard and fails one over 760; reads the caps' colours with Lock
/// rebound to K; and drives playback through the controller with a stubbed window state, so its rows put nothing on
/// screen. The real window's own first show is `--feature-tour-onscreen-proof`'s line.
///
/// Negative controls, each of which must FAIL its check or the gate fails: an empty page (ink); a white title on a
/// white page (colour resolution and pixels); a page drawn on nothing, the S7 failure (title and button pixels,
/// dot count, opacity); and a one-dot strip (dots).
enum FeatureTourRenderCases {
    private static var failures = 0
    /// The pass running now, so every check line says which appearance it was judged under.
    private static var pass = Pass.dark

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("  [\(ok ? "PASS" : "FAIL")] [\(pass.rawValue)] \(name)\(detail.isEmpty ? "" : " - \(detail)")")
        if !ok { failures += 1 }
    }

    /// The two system appearances every surface is rendered under. Dark runs last, so the unsuffixed PNG (the
    /// name earlier runs wrote) is the dark one, as it always was.
    enum Pass: String, CaseIterable {
        case light, dark
        var appearance: NSAppearance? { NSAppearance(named: self == .light ? .aqua : .darkAqua) }
    }

    /// Body text's WCAG floor. Applied to every label and button title on the page, not only the body.
    static let minimumTextContrast: CGFloat = 4.5
    /// WCAG's floor for a UI shape (1.4.11): each page dot against the backdrop.
    static let minimumDotContrast: CGFloat = 3

    private typealias ID = FeatureTourPageView.ID

    // MARK: - Stubbed facts (distinct values for distinct roles)

    static let permissions = PermissionsStatus(microphone: false, accessibility: true, inputMonitoring: true)

    private static func reading(_ backend: LocalBackendID, installed: Bool, responding: Bool, models count: Int)
        -> LLMProviderDetection.LocalBackendReading {
        let models = (0..<count).map {
            LMStudioModelOption(modelID: "\(backend.rawValue)-tour-fixture-\($0)", label: "fixture \($0)",
                                backend: backend)
        }
        return LLMProviderDetection.LocalBackendReading(
            backend: backend, installed: installed, responding: responding, models: responding ? models : nil,
            startable: backend == .ollama && installed)
    }

    private static let presence = LLMProviderDetection.mergedLocalPresence([
        reading(.lmStudio, installed: true, responding: true, models: 2),
        reading(.ollama, installed: true, responding: false, models: 0),
    ])

    private static var measurements = 0

    /// The tour with every live fact stubbed, its keyboard still at the first chord's tap frame unless asked to
    /// play. Also the on-screen proof's (`--feature-tour-onscreen-proof`).
    static func controller(map: HotkeyMap = .defaults(),
                           permissions: PermissionsStatus = FeatureTourRenderCases.permissions,
                           tapLive: Bool = false,
                           answers: Bool = true,
                           playback: FeatureTourPlaybackMode = .fixed(item: 0, phase: .tap),
                           reduceMotion: @escaping () -> Bool = { false },
                           hostState: @escaping FeatureTourWindowController.HostStateReader =
                               FeatureTourWindowController.hostStateLive,
                           present: @escaping FeatureTourWindowController.Presenter =
                               FeatureTourWindowController.presentLive) -> FeatureTourWindowController {
        FeatureTourWindowController(
            hotkeys: { map }, readPermissions: { permissions }, hotkeysLive: { tapLive },
            measureLocal: { done in
                measurements += 1
                if answers { done(presence) }
            },
            playback: playback, reduceMotion: reduceMotion, hostState: hostState, present: present)
    }

    // MARK: - run

    static func run(outDir: String) -> Bool {
        failures = 0
        measurements = 0
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        do { try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true) }
        catch {
            print("[feature-tour-render] cannot create \(outDir): \(error)")
            return false
        }
        for each in Pass.allCases {
            pass = each
            // Each pass pins the system appearance, so a capture does not silently change meaning with whatever
            // this Mac is set to, and the two passes together show the setting does not matter.
            app.appearance = each.appearance
            print("=== system appearance: \(each.rawValue) ===")
            renderPass(outDir: outDir)
        }
        print("--- the keyboard's playback, through the controller ---")
        playbackRows()
        print("--- what the keyboard writes, as it draws ---")
        keyboardWritingRows()
        print("--- negative controls ---")
        negativeControls()

        print("[feature-tour-render] \(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")")
        return failures == 0
    }

    private static func renderPass(outDir: String) {
        print("--- every page, default UI size ---")
        let tour = controller()
        var heights: [CGFloat] = []
        var defaultViews: [Int: FeatureTourPageView] = [:]
        for index in tour.pages.indices {
            let view = hosted(tour.makePageView(index))
            defaultViews[index] = view
            heights.append(view.frame.height)
            assertPage(view, index: index, of: tour.pages, map: .defaults(), label: name(tour.pages, index))
            photograph(view, index: index, pages: tour.pages, name: name(tour.pages, index), outDir: outDir)
        }
        check("every page shares one height, so Back and Next never move", Set(heights).count == 1,
              heights.map { "\(Int($0))" }.joined(separator: ","))
        check("every page fits the window without scrolling",
              heights.allSatisfy { $0 <= FeatureTourWindowController.maximumPageHeight },
              "tallest \(Int(heights.max() ?? 0)) of \(Int(FeatureTourWindowController.maximumPageHeight))")

        print("--- page 2: permissions, live ---")
        if let view = defaultViews[1] { assertPermissions(view) }
        print("--- page 8: local apps, live ---")
        if let view = defaultViews[7] { assertLocalApps(view) }
        print("--- page 3: the practice box (D9) ---")
        if let view = defaultViews[2] {
            assertPractice(view, note: FeatureTourPractice.relaunchNote, editable: false, label: "relaunch needed")
        }
        renderPracticeVariants(outDir: outDir)
        print("--- page heights, with and without the keyboard ---")
        assertHeights()
        assertScaleChoice()
        print("--- the keyboard: Dictation at each phase ---")
        renderPhases(outDir: outDir)
        print("--- the keyboard: Lock rebound to K, in the pixels ---")
        assertKeyboardPixels(outDir: outDir)
        print("--- page 8 before the measurement lands ---")
        renderChecking(outDir: outDir)
        print("--- pages 1 and 8 at the largest UI size ---")
        renderLargest(outDir: outDir, defaults: defaultViews)
        print("--- the stubs launched nothing ---")
        check("the only local measurements were the stub's", measurements >= 1, "\(measurements) stub call(s)")
    }

    private static func name(_ pages: [FeatureTourPage], _ index: Int) -> String {
        String(format: "tour-page-%02d-", index + 1) + pages[index].id
    }

    /// Borderless host windows, held for the gate's lifetime: a host released mid-render takes the hierarchy
    /// being photographed with it.
    private static var hosts: [NSWindow] = []

    /// The page in a window, as in the app, so its controls draw as they do on screen and colour resolution has a
    /// window to start from. No backdrop is added: the page paints its own opaque phosphor panel, and a capture
    /// that came out transparent would be a page that stopped doing so.
    private static func hosted(_ view: FeatureTourPageView) -> FeatureTourPageView {
        let host = NSWindow(contentRect: NSRect(origin: .zero, size: view.frame.size), styleMask: [.borderless],
                            backing: .buffered, defer: false)
        host.contentView?.addSubview(view)
        hosts.append(host)
        return view
    }

    /// The light pass's pixels, by PNG name, compared with the dark pass's.
    private static var lightRenders: [String: SelfTestRenderCapture.Pixels] = [:]

    /// Writes `<name>-<pass>.png` (and `<name>.png` on the dark pass), then judges what was written: opaque,
    /// every piece of text visible, every dot there.
    private static func photograph(_ view: FeatureTourPageView, index: Int, pages: [FeatureTourPage], name: String,
                                   outDir: String) {
        let path = outDir + "/\(name)-\(pass.rawValue).png"
        let rep = SelfTestRenderCapture.capture(view, to: path, name: "\(name)-\(pass.rawValue)",
                                                report: { check($0, $1, $2) })
        if pass == .dark {
            let stable = outDir + "/\(name).png"
            try? FileManager.default.removeItem(atPath: stable)
            do { try FileManager.default.copyItem(atPath: path, toPath: stable) }
            catch { check("[\(name)] the stable-named PNG is written", false, error.localizedDescription) }
        }
        let pixels = rep.flatMap { SelfTestRenderCapture.Pixels($0, of: view) }
        check("[\(name)] draws in the tour's own dark appearance, whatever the system's",
              view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
              view.effectiveAppearance.name.rawValue)
        let opaque = pixels.map(opaqueProblems) ?? ["no pixels"]
        check("[\(name)] the capture is opaque, as the window is", opaque.isEmpty, opaque.joined(separator: "; "))
        switch pass {
        case .light:
            lightRenders[name] = pixels
        case .dark:
            if let light = lightRenders[name], let pixels {
                let differing = pixels.fractionDiffering(from: light)
                check("[\(name)] looks the same under the light and the dark system appearance", differing <= 0.001,
                      String(format: "%.4f of pixels differ", differing))
            } else {
                check("[\(name)] looks the same under the light and the dark system appearance", false,
                      "no light render to compare")
            }
        }
        let bodies = SelfTestRenderCapture.allViews(in: view).compactMap { candidate -> NSTextField? in
            guard let id = candidate.identifier?.rawValue, id.hasPrefix("feature-tour-body-") else { return nil }
            return candidate as? NSTextField
        }
        check("[\(name)] has body text, and no body line is empty",
              !bodies.isEmpty && bodies.allSatisfy { !$0.stringValue.trimmingCharacters(in: .whitespaces).isEmpty },
              "\(bodies.count) line(s)")
        let title = titleProblems(in: view, pixels: pixels)
        check("[\(name)] the page title is there, non-empty, and visible (\(minimumTextContrast):1, colours and "
                + "pixels)", title.isEmpty, title.joined(separator: "; "))
        let text = labelProblems(in: view)
        check("[\(name)] every label is visible (\(minimumTextContrast):1 by colour resolution)",
              text.problems.isEmpty, text.problems.isEmpty ? text.summary : text.problems.joined(separator: "; "))
        let buttons = buttonProblems(in: view, pixels: pixels)
        check("[\(name)] every button title is non-empty and visible against its bezel (\(minimumTextContrast):1, "
                + "pixels)", buttons.problems.isEmpty,
              buttons.problems.isEmpty ? buttons.summary : buttons.problems.joined(separator: "; "))
        let glow = glowProblems(of: SelfTestRenderCapture.find(ID.next, in: view), in: view, pixels: pixels)
        check("[\(name)] Next is the glowing button, in its layer and in the pixels", glow.isEmpty,
              glow.joined(separator: "; "))
        let dots = dotProblems(in: view, pixels: pixels, expected: pages.count, current: index)
        check("[\(name)] shows \(pages.count) page dots, page \(index + 1) the distinct one", dots.isEmpty,
              dots.joined(separator: "; "))
    }

    // MARK: - one page

    private static func assertPage(_ view: FeatureTourPageView, index: Int, of pages: [FeatureTourPage],
                                   map: HotkeyMap, label: String) {
        let page = pages[index]
        view.layoutSubtreeIfNeeded()
        let title = SelfTestRenderCapture.label(ID.title, in: view)?.stringValue
        let body = page.renderedBody(map: map).indices.map {
            SelfTestRenderCapture.label(ID.body($0), in: view)?.stringValue ?? "missing"
        }
        check("[\(label)] the title and every body line reached the page, chords filled in",
              title == page.title && body == page.renderedBody(map: map) && !body.joined().contains("{"))

        let next = SelfTestRenderCapture.find(ID.next, in: view) as? NSButton
        let back = SelfTestRenderCapture.find(ID.back, in: view) as? NSButton
        let skip = SelfTestRenderCapture.find(ID.skip, in: view) as? NSButton
        let dots = SelfTestRenderCapture.find(ID.dots, in: view)
        let last = index == pages.count - 1
        // Page 1 shows no Back (hidden, not dimmed), so every visible label on every page meets 4.5:1 with no
        // disabled-control exemption; every later page shows an enabled Back.
        let backShownRight = index == 0
            ? back?.isHidden == true
            : (back?.isHidden == false && back?.isEnabled == true && back?.title == FeatureTour.backTitle)
        // The last page shows only Back and Done; every other page shows Skip tour.
        let skipShownRight = last
            ? skip?.isHidden == true
            : (skip?.isHidden == false && skip?.title == FeatureTour.skipTitle)
        check("[\(label)] the footer has \(index == 0 ? "no Back" : "Back"), \(last ? "Done" : "Next"), "
              + "\(last ? "no Skip tour" : "Skip tour") and the dots",
              next?.title == (last ? FeatureTour.doneTitle : FeatureTour.nextTitle)
                && backShownRight && skipShownRight && dots != nil)
        if let next {
            let footerParts: Set<String> = [ID.next, ID.back, ID.skip, ID.dots]
            let contentBottom = view.subviews
                .filter { !($0 is NSBox) && !footerParts.contains($0.identifier?.rawValue ?? "") }
                .map(\.frame.maxY).max() ?? 0
            check("[\(label)] the footer sits below everything on the page", contentBottom + 14 <= next.frame.minY,
                  "content ends \(Int(contentBottom)), footer at \(Int(next.frame.minY))")
        }

        let link = SelfTestRenderCapture.find(ID.openSetting, in: view) as? NSButton
        check("[\(label)] the Settings link is there exactly when the page has one",
              link?.title == page.settingsLink.map(FeatureTour.settingsButtonTitle))
        let chords = page.commands.map {
            SelfTestRenderCapture.label(ID.chord($0), in: view)?.stringValue ?? "missing"
        }
        check("[\(label)] the keys card draws each chord from the map",
              chords == page.commands.map { FeatureTour.chordLabel($0, map: map) }, chords.joined(separator: " "))
        assertKeysCard(view, page: page, map: map, label: label)
        assertNotClipped(in: view, label: label)
    }

    /// A default capture's KEYS card: the first chord at its tap frame, and the keyboard, its caption under it and
    /// the click targets beside them, all inside the card. The identifier, columns and phase are written out here.
    private static func assertKeysCard(_ view: FeatureTourPageView, page: FeatureTourPage, map: HotkeyMap,
                                       label: String) {
        let card = SelfTestRenderCapture.find("feature-tour-keys", in: view)
        guard !page.commands.isEmpty else {
            check("[\(label)] has no KEYS card or keyboard, teaching no keys",
                  card == nil && SelfTestRenderCapture.find(ID.keyboard, in: view) == nil)
            return
        }
        let items = FeatureTour.chordItems(page: page, map: map)
        guard let card, let first = items.first,
              let board = SelfTestRenderCapture.find(ID.keyboard, in: card) as? FeatureTourKeyboardView,
              let caption = SelfTestRenderCapture.label(ID.keyboardCaption, in: card) else {
            check("[\(label)] the KEYS card holds the keyboard and its caption", false)
            return
        }
        check("[\(label)] the captured keyboard shows the first chord at its tap frame, with its caption",
              board.item == first && board.phase == .tap && caption.stringValue == first.caption
                && !view.isPlaybackRunning,
              "\(board.item?.id ?? "none"):\(board.phase) \"\(caption.stringValue)\"")
        let texts = SelfTestRenderCapture.allViews(in: card).compactMap { ($0 as? NSTextField)?.stringValue }
        let absent = items.map(\.label).filter { !texts.contains($0) }
        check("[\(label)] the card lists every chord's name", absent.isEmpty, absent.joined(separator: ", "))

        let inside = card.bounds.insetBy(dx: -0.5, dy: -0.5)
        let keys = board.convert(board.bounds, to: card)
        let words = caption.convert(caption.bounds, to: card)
        var wrong: [String] = []
        if !inside.contains(keys) || keys.minX < 13.5 || keys.maxX > 354.5 { wrong.append("keyboard \(keys)") }
        if !inside.contains(words) || abs(words.minX - 14) > 0.5 || abs(words.width - 340) > 0.5
            || words.minY < keys.maxY - 0.5 || words.minY > keys.maxY + 1.5 {
            wrong.append("caption \(words)")
        }
        var bottom = keys.minY
        for item in items {
            guard let target = SelfTestRenderCapture.find(ID.chordRow(item.id), in: card) as? FeatureTourRowTarget
            else {
                wrong.append("no target for \(item.id)")
                continue
            }
            let row = target.convert(target.bounds, to: card)
            if !inside.contains(row) || abs(row.minX - 366) > 0.5 || abs(row.width - 192) > 0.5
                || abs(row.minY - bottom) > 0.5 || row.height < 19 {
                wrong.append("target \(item.id) \(row)")
            }
            bottom = row.maxY
        }
        check("[\(label)] the keyboard, its caption under it and the click targets are in their places in the card",
              wrong.isEmpty, wrong.joined(separator: "; "))
    }

    /// No text may be shorter or narrower than what it was given. Measured after the layout pass AppKit runs before
    /// any draw, so a field is measured at the frame it is drawn at (the S3c lesson), and the owner is named by the
    /// nearest identified ancestor.
    private static func assertNotClipped(in view: NSView, label: String) {
        view.layoutSubtreeIfNeeded()
        var clipped: [String] = []
        for candidate in SelfTestRenderCapture.allViews(in: view) {
            guard let field = candidate as? NSTextField, !field.stringValue.isEmpty,
                  field.frame.width > 1, let cell = field.cell else { continue }
            let needed: CGFloat
            let has: CGFloat
            if cell.wraps {
                needed = field.attributedStringValue.boundingRect(
                    with: NSSize(width: field.frame.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading]).height
                has = field.frame.height
            } else {
                needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude,
                                                         height: field.frame.height)).width
                has = field.frame.width
            }
            if has + 0.5 < needed {
                clipped.append("\(SelfTestRenderCapture.owner(of: field)) \"\(field.stringValue.prefix(24))\" needs "
                    + "\(Int(needed.rounded())) has \(Int(has.rounded()))")
            }
        }
        check("[\(label)] clips no text", clipped.isEmpty, clipped.joined(separator: "; "))
    }

    // MARK: - live rows

    private static func assertPermissions(_ view: FeatureTourPageView) {
        let words = SetupPermission.allCases.map {
            SelfTestRenderCapture.label(ID.permission($0), in: view)?.stringValue ?? "missing"
        }
        check("page 2 shows Microphone NEEDED, Accessibility and Input Monitoring GRANTED, in the permissions "
                + "screen's words",
              words == [PermissionsScreen.pendingText, PermissionsScreen.grantedText, PermissionsScreen.grantedText],
              words.joined(separator: ","))
    }

    private static func assertLocalApps(_ view: FeatureTourPageView) {
        let rows = LocalAppRows.build(presence: presence)
        let words = LocalAppRows.order.map {
            SelfTestRenderCapture.label(ID.localState($0), in: view)?.stringValue ?? "missing"
        }
        let statuses = LocalAppRows.order.map {
            SelfTestRenderCapture.label(ID.localStatus($0), in: view)?.stringValue ?? "missing"
        }
        check("page 8 shows LM Studio and Ollama in the Setup tab's own state words",
              words == rows.map(\.stateWord) && words == ["RUNNING", "NOT RUNNING"], words.joined(separator: ","))
        check("and the Setup tab's own status lines", statuses == rows.map(\.status),
              statuses.joined(separator: " | "))
    }

    private static func assertPractice(_ view: FeatureTourPageView, note: String, editable: Bool, label: String) {
        let shown = SelfTestRenderCapture.label(ID.practiceNote, in: view)?.stringValue
        let field = SelfTestRenderCapture.find(ID.practiceField, in: view) as? NSTextView
        // The box has a visible phosphor edge: the cards' own at rest, brighter while focused.
        let edge = SelfTestRenderCapture.find(ID.practiceBox, in: view)
        let restingEdge = FeatureTourPageView.practiceEdgeColor(focused: false)
        let focusedEdge = FeatureTourPageView.practiceEdgeColor(focused: true)
        check("[\(label)] the practice box has the cards' phosphor edge, brighter when focused",
              (edge?.layer?.borderWidth ?? 0) >= 1
                && edge?.layer?.borderColor != nil
                && (restingEdge.alpha < focusedEdge.alpha)
                && (edge?.layer?.borderColor.map { $0 == restingEdge || $0 == focusedEdge } ?? false))
        check("[\(label)] the practice box says what to do, and is editable only when the tap is live",
              shown == note && field != nil && field?.isEditable == editable, shown ?? "missing")
    }

    private static func renderPracticeVariants(outDir: String) {
        let readyTour = controller(tapLive: true)
        let ready = hosted(readyTour.makePageView(2))
        assertPractice(ready, note: FeatureTourPractice.note(.ready, map: .defaults()), editable: true,
                       label: "tap live")
        assertNotClipped(in: ready, label: "tap live")
        photograph(ready, index: 2, pages: readyTour.pages, name: "tour-page-03-dictation-ready", outDir: outDir)

        let grantTour = controller(permissions: PermissionsStatus(microphone: true, accessibility: true,
                                                                  inputMonitoring: false))
        let grant = hosted(grantTour.makePageView(2))
        assertPractice(grant, note: FeatureTourPractice.note(.grantFirst, map: .defaults()), editable: false,
                       label: "grant first")
        assertNotClipped(in: grant, label: "grant first")
        photograph(grant, index: 2, pages: grantTour.pages, name: "tour-page-03-dictation-grant-first",
                   outDir: outDir)

        var map = HotkeyMap.defaults()
        map.assign(.regular(keyCode: 40, label: "K"), to: .command(.lock))
        let tour = controller(map: map)
        let rebound = hosted(tour.makePageView(2))
        assertPage(rebound, index: 2, of: tour.pages, map: map, label: "lock rebound to K")
        let body = (SelfTestRenderCapture.label(ID.body(0), in: rebound)?.stringValue ?? "")
        check("lock rebound to K: the page says K and never Space",
              SelfTestRenderCapture.label(ID.chord(.command(.lock)), in: rebound)?.stringValue == "K"
                && body.contains(" K ") && !body.contains("Space"), body)
        photograph(rebound, index: 2, pages: tour.pages, name: "tour-page-03-dictation-rebound", outDir: outDir)
    }

    private static func renderChecking(outDir: String) {
        let checkingTour = controller(answers: false)
        let view = hosted(checkingTour.makePageView(7))
        let words = LocalAppRows.order.map {
            SelfTestRenderCapture.label(ID.localState($0), in: view)?.stringValue ?? "missing"
        }
        check("before the measurement lands both apps read CHECKING", words == ["CHECKING", "CHECKING"],
              words.joined(separator: ","))
        assertNotClipped(in: view, label: "local apps checking")
        photograph(view, index: 7, pages: checkingTour.pages, name: "tour-page-08-local-models-checking",
                   outDir: outDir)
    }

    /// The app's only UI size settings are the HUD's (Appearance > UI SIZE). The tour must not change with them.
    private static func renderLargest(outDir: String, defaults: [Int: FeatureTourPageView]) {
        let snapshot = HUDDefaultsSnapshot()
        defer { snapshot.restore() }
        Settings.hudUIScale = Settings.hudUIScaleRange.upperBound
        let tour = controller()
        let largest = [0, 7]
        check("the largest-UI renders are the Welcome and Local models pages",
              largest.map { tour.pages[$0].id } == ["welcome", "local-models"],
              largest.map { tour.pages[$0].id }.joined(separator: ","))
        for index in largest {
            let view = hosted(tour.makePageView(index))
            let label = name(tour.pages, index) + "-largest-ui"
            assertPage(view, index: index, of: tour.pages, map: .defaults(), label: label)
            check("[\(label)] lays out exactly as at the default size",
                  view.frame.size == defaults[index]?.frame.size,
                  "\(view.frame.size) vs \(defaults[index]?.frame.size ?? .zero)")
            photograph(view, index: index, pages: tour.pages, name: label, outDir: outDir)
        }
    }

    // MARK: - the chord keyboard

    /// Each page's natural height as it was without the keyboard and as it is, Dictation with all three practice
    /// notes. Neither may pass 760.
    private static func assertHeights() {
        let states: [(String, PermissionsStatus, Bool)] = [
            ("", permissions, false), (" ready", permissions, true),
            (" grant-first", PermissionsStatus(microphone: true, accessibility: true, inputMonitoring: false), false),
        ]
        for (suffix, status, tapLive) in states {
            let tour = controller(permissions: status, tapLive: tapLive)
            // Measures the local apps first, so the facts below carry the answer.
            _ = tour.makePageView(7)
            let facts = tour.liveFacts()
            for (index, page) in tour.pages.enumerated() where suffix.isEmpty || page.liveStatus == .practice {
                func built(keyboard: Bool) -> FeatureTourPageView {
                    FeatureTourPageView(page: page, index: index, count: tour.pages.count,
                                        width: FeatureTourWindowController.contentWidth, minimumHeight: 0,
                                        facts: facts, playback: .fixed(item: 0, phase: .tap),
                                        reduceMotion: { false }, showsKeyboard: keyboard)
                }
                let without = built(keyboard: false)
                let with = built(keyboard: true)
                let scale = with.keyboardUnit.map { "\(Int($0)) pt keys" } ?? "no keyboard"
                check("[\(page.id)\(suffix)] natural height without the keyboard within 760",
                      without.naturalHeight <= 760, "\(Int(without.naturalHeight.rounded(.up)))")
                check("[\(page.id)\(suffix)] natural height with the keyboard within 760", with.naturalHeight <= 760,
                      "\(Int(with.naturalHeight.rounded(.up))), \(scale)")
                check("[\(page.id)\(suffix)] has a keyboard exactly when it teaches keys",
                      (SelfTestRenderCapture.find(ID.keyboard, in: with) != nil) == !page.commands.isEmpty)
            }
        }
    }

    /// Built pages a body line apart, from well under 760 to well over: each draws 23 pt keys while it fits with
    /// them and 19 pt keys only when it does not.
    private static func assertScaleChoice() {
        let facts = controller().liveFacts()
        var wrong: [String] = []
        var fitting: [CGFloat] = []
        var over: [CGFloat] = []
        for lines in 0...30 {
            let page = FeatureTourPage(id: "scale-\(lines)", title: "Scale", body: Array(repeating: "x", count: lines),
                                       commands: [.wakeup])
            let view = FeatureTourPageView(page: page, index: 0, count: 1,
                                           width: FeatureTourWindowController.contentWidth, minimumHeight: 0,
                                           facts: facts, playback: .fixed(item: 0, phase: .tap),
                                           reduceMotion: { false })
            let full = view.naturalHeightAtFullScale
            if full <= 760 { fitting.append(full) } else { over.append(full) }
            let expected: CGFloat = full <= 760 ? 23 : 19
            let drawn = (SelfTestRenderCapture.find(ID.keyboard, in: view) as? FeatureTourKeyboardView)?.unit
            if drawn != expected || view.keyboardUnit != expected {
                wrong.append("\(Int(full)) pt drew \(drawn.map { "\(Int($0))" } ?? "nothing")")
            }
        }
        check("built pages take the small keyboard only when over 760 with the full one", wrong.isEmpty,
              wrong.joined(separator: "; "))
        let nearest = (fitting.max() ?? 0, over.min() ?? 0)
        check("and those pages straddle 760 closely", nearest.0 > 720 && nearest.1 > 760 && nearest.1 < 800,
              "\(Int(nearest.0)) and \(Int(nearest.1))")
    }

    private static func renderPhases(outDir: String) {
        for phase in FeatureTourKeyboard.Phase.allCases {
            let tour = controller(playback: .fixed(item: 0, phase: phase))
            let view = hosted(tour.makePageView(2))
            let name = "tour-page-03-dictation-phase-\(phase)".lowercased()
            let keyboard = SelfTestRenderCapture.find(ID.keyboard, in: view) as? FeatureTourKeyboardView
            check("[\(name)] the keyboard is at that phase", keyboard?.phase == phase && !view.isPlaybackRunning)
            assertNotClipped(in: view, label: name)
            photograph(view, index: 2, pages: tour.pages, name: name, outDir: outDir)
        }
    }

    private static func keyboardProblems(_ keyboard: FeatureTourKeyboardView, in view: NSView,
                                         letGo: Bool) -> [String] {
        guard let rep = SelfTestRenderCapture.render(view),
              let pixels = SelfTestRenderCapture.Pixels(rep, of: view) else { return ["no capture"] }
        // Nil when the capture has nothing there: a rect off the keyboard or the page is not an unlit one.
        func share(_ rect: CGRect, _ tint: FeatureTourKeyboardPixelCheck.Tint) -> Double? {
            guard !rect.isEmpty, keyboard.bounds.contains(rect),
                  view.bounds.contains(view.convert(rect, from: keyboard)),
                  let b = pixels.bounds(of: rect, in: keyboard) else { return nil }
            let wanted = SelfTestRenderCapture.RGB(r: tint.rgb.r, g: tint.rgb.g, b: tint.rgb.b)
            var matching = 0
            for y in b.y0..<b.y1 {
                for x in b.x0..<b.x1 where pixels.rgb(x: x, y: y).distance(to: wanted) < 0.15 { matching += 1 }
            }
            return Double(matching) / Double((b.x1 - b.x0) * (b.y1 - b.y0))
        }
        return FeatureTourKeyboardPixelCheck.problems(unit: keyboard.unit, letGo: letGo, share: share,
                                                      anywhere: { share(keyboard.bounds, $0) })
    }

    private static func assertKeyboardPixels(outDir: String) {
        var map = HotkeyMap.defaults()
        map.assign(.regular(keyCode: 40, label: "K"), to: .command(.lock))
        for phase in [FeatureTourKeyboard.Phase.tap, .letGo] {
            let tour = controller(map: map, playback: .fixed(item: 1, phase: phase))
            let view = hosted(tour.makePageView(2))
            let name = "tour-page-03-dictation-lock-k-\(phase)".lowercased()
            guard let keyboard = SelfTestRenderCapture.find(ID.keyboard, in: view) as? FeatureTourKeyboardView,
                  let item = keyboard.item, item.id == "lock" else {
                check("[\(name)] the keyboard shows Lock", false)
                continue
            }
            photograph(view, index: 2, pages: tour.pages, name: name, outDir: outDir)
            let problems = keyboardProblems(keyboard, in: view, letGo: phase == .letGo)
            check("[\(name)] " + (phase == .tap ? "K is lit to tap, Space is not, Right Option is held"
                                                : "no cap is in the hold or tap colour"),
                  problems.isEmpty, problems.joined(separator: "; "))
            guard phase == .tap else { continue }
            // Space painted where K belongs.
            keyboard.item = ChordItem(id: item.id, label: item.label, holds: item.holds, tap: .space, talk: item.talk,
                                      caption: item.caption, drawable: item.drawable)
            let swapped = keyboardProblems(keyboard, in: view, letGo: false)
            check("negative control: Space painted where K belongs fails the pixel check as the wrong cap",
                  FeatureTourKeyboardPixelCheck.isSwapVerdict(swapped), swapped.joined(separator: "; "))
        }
    }

    // MARK: - what the keyboard writes

    private typealias Written = (text: String, box: CGRect)

    /// Every string one redraw of the keyboard writes.
    private static func written(_ item: ChordItem, _ phase: FeatureTourKeyboard.Phase, unit: CGFloat) -> [Written] {
        let view = FeatureTourKeyboardView(item: item, phase: phase, unit: unit)
        var all: [Written] = []
        view.onWrite = { all.append(($0, $1)) }
        // `cacheDisplay` alone, so the record is of exactly one redraw.
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        return all
    }

    private static func keyboardWritingRows() {
        func chord(_ holds: [KeyPlace], tap: KeyPlace?, talk: Bool) -> ChordItem {
            ChordItem(id: "row", label: "", holds: holds, tap: tap, talk: talk, caption: "", drawable: true)
        }
        func centred(_ box: CGRect, _ x: CGFloat, _ y: CGFloat) -> Bool {
            abs(box.midX - x) < 0.01 && abs(box.midY - y) < 0.01
        }
        let twoHolds = chord([.rightOption, .leftShift], tap: .h, talk: false)
        for unit in [FeatureTourKeyboard.unit, FeatureTourKeyboard.smallUnit] {
            let rects = FeatureTourKeyboard.keyRects(unit: unit)
            let bounds = CGRect(origin: .zero, size: FeatureTourKeyboard.size(unit: unit))
            let at = "at \(Int(unit)) pt"

            FeatureTourKeyboard.layouts = 0
            let frame = written(twoHolds, .tap, unit: unit)
            let layouts = FeatureTourKeyboard.layouts
            check("a redraw does not lay the keyboard out again for each legend \(at)",
                  !frame.isEmpty && layouts <= 2, "\(layouts) layouts")

            let unfit = KeyPlace.allCases.compactMap { place -> String? in
                let legend = FeatureTourKeyboard.legend(place)
                guard !legend.isEmpty, let cap = rects[place] else { return nil }
                guard let drawn = frame.first(where: { $0.text == legend && centred($0.box, cap.midX, cap.midY) }) else {
                    return "\(place.rawValue) not written"
                }
                let room = cap.width - 2 * FeatureTourKeyboard.legendPadding
                return drawn.box.width <= room ? nil : "\(place.rawValue) \(drawn.box.width) in \(room)"
            }
            check("every legend is written on its cap, fitting with padding, as drawn \(at)", unfit.isEmpty,
                  unfit.joined(separator: ", "))

            let phases: [(FeatureTourKeyboard.Phase, [(String, KeyPlace)])] = [
                (.hold, [("HOLD", .rightOption), ("HOLD", .leftShift)]),
                (.tap, [("HOLD", .rightOption), ("HOLD", .leftShift), ("TAP", .h)]),
                (.letGo, [("UP", .rightOption), ("UP", .leftShift)]),
            ]
            for (phase, expected) in phases {
                let words = written(twoHolds, phase, unit: unit).filter {
                    ["HOLD", "TAP", "UP"].contains($0.text) || $0.text.contains("talk")
                }
                let placed = words.count == expected.count && zip(words, expected).allSatisfy { drawn, wanted in
                    guard let cap = rects[wanted.1] else { return false }
                    return drawn.text == wanted.0 && centred(drawn.box, cap.midX, cap.maxY + unit * 0.25)
                }
                check("a chord that does not talk writes each word under its arrow, \(phase) \(at)", placed,
                      words.map { "\($0.text) \($0.box)" }.joined(separator: " | "))
            }

            let wrong = KeyPlace.allCases.filter { place in
                let talking = written(chord([place], tap: nil, talk: true), .tap, unit: unit)
                    .filter { $0.text.contains("talk") }
                return talking.count != 1 || !talking.allSatisfy { drawn in
                    bounds.contains(drawn.box) && !rects.values.contains { $0.intersects(drawn.box) }
                }
            }
            check("whichever cap is held, talk\u{2026} is drawn once, in the view and on no cap \(at)", wrong.isEmpty,
                  wrong.map(\.rawValue).joined(separator: ","))
        }
    }

    // MARK: - playback rows

    /// What the controller is told about its window, so the rows need no window on screen.
    private final class Stage {
        var host = FeatureTourHostState(windowVisible: false, miniaturized: false, occlusionVisible: false,
                                        appHidden: false)
        var reduceMotion = false
        /// Whether the installed page was already playing each time the window was ordered front.
        var playingAtPresent: [Bool] = []
        weak var tour: FeatureTourWindowController?

        func make() -> FeatureTourWindowController {
            let tour = FeatureTourRenderCases.controller(
                tapLive: true, playback: .live, reduceMotion: { self.reduceMotion }, hostState: { _ in self.host },
                present: { _, _ in self.playingAtPresent.append(self.tour?.installedPage?.isPlaybackRunning == true) })
            self.tour = tour
            return tour
        }

        /// A window's own notice, from that window.
        func postWindow(_ name: NSNotification.Name) {
            NotificationCenter.default.post(name: name, object: tour?.tourWindow)
        }

        /// The application's notice, from the application, as AppKit sends it.
        func postApp(_ name: NSNotification.Name) {
            NotificationCenter.default.post(name: name, object: NSApp)
        }

        /// The window comes on screen: the state changes, then AppKit's occlusion notice.
        func orderFront() {
            host.windowVisible = true
            host.occlusionVisible = true
            postWindow(NSWindow.didChangeOcclusionStateNotification)
        }

        func motion(reduced: Bool) {
            reduceMotion = reduced
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
        }
    }

    private static func frame(_ page: FeatureTourPageView) -> String {
        guard let keyboard = SelfTestRenderCapture.find(ID.keyboard, in: page) as? FeatureTourKeyboardView,
              let state = page.player?.state, keyboard.phase == state.phase else { return "no frame" }
        return "\(keyboard.item?.id ?? "none"):\(keyboard.phase)"
    }

    /// A mouse press and release in the middle of the row, given to whatever the window hits there, which has to be
    /// the row's target.
    private static func click(_ id: String, in page: FeatureTourPageView) -> Bool {
        guard let target = SelfTestRenderCapture.find(ID.chordRow(id), in: page) as? FeatureTourRowTarget,
              let window = page.window, let content = window.contentView else { return false }
        content.layoutSubtreeIfNeeded()
        let middle = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        guard let hit = content.hitTest(content.superview?.convert(middle, from: nil) ?? middle), hit === target
        else { return false }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0) else { return false }
            if type == .leftMouseDown { hit.mouseDown(with: event) } else { hit.mouseUp(with: event) }
        }
        return true
    }

    /// Each group stands on its own, so one that cannot go on leaves the rest to run.
    private static func playbackRows() {
        pass = .dark
        selectorRows()
        firstShowRows()
        clickRows()
        dictationRows()
        lifecycleRows()
        registrationRows()
        closeRows()
        replacedPracticeRows()
        retireRows()
        reducedOpenRows()
    }

    private static func selectorRows() {
        let selectors = FeatureTourPageView.observedSelectors + [FeatureTourWindowController.activationSelector]
        let bare = selectors.map { NSStringFromSelector($0) }.filter { $0.filter { $0 == ":" }.count != 1 }
        check("every notification selector takes the notification", selectors.count == 8 && bare.isEmpty,
              "\(selectors.count) selectors; without an argument: \(bare.joined(separator: ","))")
    }

    /// A tour on `page`, its window ordered front.
    private static func shownTour(page: Int, _ stage: Stage) -> FeatureTourWindowController {
        let tour = stage.make()
        tour.show(page: page)
        stage.orderFront()
        return tour
    }

    private static func firstShowRows() {
        let stage = Stage()
        let tour = stage.make()
        weak var replaced: FeatureTourPageView?
        var replacedStopped = false
        // The pool covers the first show too, where the page is built and installed: AppKit may autorelease it
        // there, the app's event loop drains that after each event, and nothing drains this gate's outer pool.
        autoreleasepool {
            tour.show(page: 0)
            let early = tour.installedPage?.isPlaybackRunning
            check("first show: nothing plays before the window is ordered front",
                  stage.playingAtPresent == [false] && early == false)
            stage.orderFront()
            check("first show: the occlusion change starts the installed page",
                  tour.installedPage?.isPlaybackRunning == true)
            tour.installedPage?.updatePlayback(.occlusionChanged)
            tour.installedPage?.updatePlayback(.installed)
            check("deciding twice makes no second timer", tour.installedPage?.player?.timersMade == 1,
                  "\(tour.installedPage?.player?.timersMade ?? -1) timer(s)")

            let old = tour.installedPage
            replaced = old
            tour.show(page: 2)
            replacedStopped = old?.isPlaybackRunning == false && old?.stepPlayback() == false
        }
        pump(0.1)
        check("page replacement: the old page stops", replacedStopped)
        check("page replacement: and is released", replaced == nil)
        check("page replacement: the new page plays", tour.installedPage?.isPlaybackRunning == true)
        tour.tourWindow?.close()
    }

    /// Every row of every keys page, by mouse; then one by the accessibility press.
    private static func clickRows() {
        let stage = Stage()
        let tour = shownTour(page: 0, stage)
        for (index, teaching) in tour.pages.enumerated() where !teaching.commands.isEmpty {
            tour.show(page: index)
            let items = FeatureTour.chordItems(page: teaching, map: .defaults())
            var wrong: [String] = []
            for (number, item) in items.enumerated() {
                guard let page = tour.installedPage, click(item.id, in: page) else {
                    wrong.append("\(item.id): no target under the mouse")
                    continue
                }
                let caption = SelfTestRenderCapture.label(ID.keyboardCaption, in: page)?.stringValue
                if page.player?.state.item != number || frame(page) != "\(item.id):hold" || caption != item.caption {
                    wrong.append("\(item.id): shows \(frame(page))")
                }
            }
            check("[\(teaching.id)] a mouse click on each row shows that chord at hold, with its caption",
                  !items.isEmpty && wrong.isEmpty, wrong.joined(separator: "; "))
        }

        tour.show(page: 2)
        let items = FeatureTour.chordItems(page: tour.pages[2], map: .defaults())
        var pressed = "no row"
        if let page = tour.installedPage, let item = items.last,
           let target = SelfTestRenderCapture.find(ID.chordRow(item.id), in: page) as? FeatureTourRowTarget {
            pressed = target.accessibilityPerformPress() ? frame(page) : "refused"
        }
        check("the accessibility press on a row shows that chord at hold",
              pressed == "\(items.last?.id ?? "none"):hold", pressed)
        tour.tourWindow?.close()
    }

    private static func dictationRows() {
        let stage = Stage()
        let tour = shownTour(page: 2, stage)
        defer { tour.tourWindow?.close() }
        let items = FeatureTour.chordItems(page: tour.pages[2], map: .defaults())
        let ids = items.map(\.id)
        check("Dictation lists eight chords, ending with Recent clipboard",
              ids.count == 8 && ids.last == "recentClipboard", ids.joined(separator: ","))
        guard let page = tour.installedPage else {
            check("Dictation is installed", false)
            return
        }
        let tops = ids.map { SelfTestRenderCapture.find(ID.chordRow($0), in: page)?.frame.minY ?? -1 }
        let cancel = SelfTestRenderCapture.label(ID.chordCancel, in: page)?.stringValue
        check("the Cancel row is there, after Lock",
              ids.count > 3 && ids[1] == "lock" && ids[2] == ChordItem.cancelID && tops == tops.sorted()
                && Set(tops).count == ids.count && cancel == FeatureTour.cancelChipLabel(map: .defaults()),
              "\(ids.joined(separator: ",")) chip \(cancel ?? "missing")")
        guard ids.count >= 5, let lastID = ids.last else { return }

        page.stepPlayback()
        page.stepPlayback()
        let mid = frame(page)
        check("a click on row 3 lands on its target", click(ids[3], in: page))
        let clicked = frame(page)
        check("a click on row 3 mid-cycle shows item 3 at hold", clicked == "\(ids[3]):hold", "\(mid) -> \(clicked)")
        for _ in 0..<3 { page.stepPlayback() }
        check("and playback carries on to item 4", frame(page) == "\(ids[4]):idle", frame(page))
        // From item 4 at idle, visit every remaining item through the last letGo phase.
        for _ in 0..<((ids.count - 4) * FeatureTourKeyboard.Phase.allCases.count - 1) { page.stepPlayback() }
        let last = frame(page)
        page.stepPlayback()
        check("through the last item and back to item 0",
              last == "\(lastID):letGo" && frame(page) == "\(ids[0]):idle", "\(last) -> \(frame(page))")
        let caption = SelfTestRenderCapture.label(ID.keyboardCaption, in: page)?.stringValue
        check("the caption is the shown chord's", caption == items[0].caption, caption ?? "missing")
    }

    /// Hidden, miniaturized, covered, Reduce Motion, and a page that is only measured.
    private static func lifecycleRows() {
        let stage = Stage()
        let tour = shownTour(page: 2, stage)
        defer { tour.tourWindow?.close() }
        let ids = FeatureTour.chordItems(page: tour.pages[2], map: .defaults()).map(\.id)
        guard let page = tour.installedPage, page.isPlaybackRunning, let first = ids.first, let last = ids.last,
              first != last else {
            check("lifecycle: a playing Dictation page with two chords or more", false, ids.joined(separator: ","))
            return
        }

        stage.host.appHidden = true
        stage.postApp(NSApplication.didHideNotification)
        let hidden = page.isPlaybackRunning
        stage.host.appHidden = false
        stage.postApp(NSApplication.didUnhideNotification)
        check("hide and unhide: the timer stops, then runs", !hidden && page.isPlaybackRunning)

        stage.host.miniaturized = true
        stage.postWindow(NSWindow.didMiniaturizeNotification)
        let miniature = page.isPlaybackRunning
        stage.host.miniaturized = false
        stage.postWindow(NSWindow.didDeminiaturizeNotification)
        check("miniaturize and back: the timer stops, then runs", !miniature && page.isPlaybackRunning)

        stage.host.occlusionVisible = false
        stage.postWindow(NSWindow.didChangeOcclusionStateNotification)
        let covered = page.isPlaybackRunning
        stage.orderFront()
        check("covered and uncovered: the timer stops, then runs", !covered && page.isPlaybackRunning)

        _ = click(first, in: page)
        stage.motion(reduced: true)
        check("Reduce Motion switched on: that item, still, and no timer",
              !page.isPlaybackRunning && frame(page) == "\(first):tap", frame(page))
        _ = click(last, in: page)
        check("Reduce Motion: a click shows that item still",
              !page.isPlaybackRunning && frame(page) == "\(last):tap", frame(page))
        stage.motion(reduced: false)
        check("Reduce Motion switched off: playback resumes from that item",
              page.isPlaybackRunning && frame(page) == "\(last):idle", frame(page))

        let measuring = hosted(tour.makePageView(2))
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: measuring.window)
        measuring.updatePlayback(.occlusionChanged)
        check("a page that is only measured or captured never ticks",
              !measuring.isPlaybackRunning && measuring.player?.timersMade == 0)
    }

    /// The page's own close notice, alone: its window is a bare host, so no controller hears it.
    private static func registrationRows() {
        let stage = Stage()
        let tour = stage.make()
        let page = hosted(tour.makePageView(2))
        stage.host.windowVisible = true
        stage.host.occlusionVisible = true
        page.setInstalled(true)
        let ran = page.isPlaybackRunning
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: page.window)
        check("the page hears its window closing and stops", ran && !page.isPlaybackRunning)
        page.setInstalled(false)
    }

    /// Close releases the page, its player and the practice text while the controller lives on; reopening builds
    /// a fresh page.
    private static func closeRows() {
        let stage = Stage()
        let tour = stage.make()
        weak var closed: FeatureTourPageView?
        weak var player: FeatureTourPlayer?
        weak var practice: NSTextView?
        var held = false
        var stopped = false
        autoreleasepool {
            tour.show(page: 2)
            stage.orderFront()
            let page = tour.installedPage
            closed = page
            player = page?.player
            practice = page?.practiceField
            practice?.string = "words said into the practice box"
            held = closed != nil && player != nil && practice != nil && page?.isPlaybackRunning == true
            tour.tourWindow?.close()
            stopped = page?.isPlaybackRunning == false
        }
        pump(0.1)
        check("close: the timer stops", held && stopped)
        check("close: the page, its player and the practice text are released before any reopen",
              held && closed == nil && player == nil && practice == nil && tour.tourWindow != nil
                && tour.installedPage == nil,
              "page \(closed == nil ? "gone" : "ALIVE"), player \(player == nil ? "gone" : "ALIVE"), "
                + "practice box \(practice == nil ? "gone" : "ALIVE")" + holders(of: practice, in: tour.tourWindow))

        stage.host.windowVisible = false
        stage.host.occlusionVisible = false
        tour.show(page: 2)
        let reopening = tour.installedPage?.isPlaybackRunning
        stage.orderFront()
        check("reopen: a fresh page, its practice box empty, plays once the window is front",
              reopening == false && tour.installedPage?.isPlaybackRunning == true
                && tour.installedPage?.practiceField?.string == "")
        tour.tourWindow?.close()
    }

    /// What a practice box that should be gone is still attached to, for the failing row's line.
    private static func holders(of text: NSTextView?, in window: NSWindow?) -> String {
        guard let text else { return "" }
        let client = NSTextInputContext.current.map { ($0.client as AnyObject) === text } ?? false
        return " (retain count \(CFGetRetainCount(text)), superview \(text.superview != nil), "
            + "window \(text.window != nil), first responder \(window?.firstResponder === text), "
            + "current input client \(client))"
    }

    /// Leaving Dictation for another page releases its practice box too.
    private static func replacedPracticeRows() {
        let stage = Stage()
        weak var page: FeatureTourPageView?
        weak var practice: NSTextView?
        var held = false
        // The controller outlives the pool, so only the page change can release the page.
        let tour = stage.make()
        autoreleasepool {
            tour.show(page: 2)
            stage.orderFront()
            page = tour.installedPage
            practice = page?.practiceField
            practice?.string = "words said into the practice box"
            held = page != nil && practice != nil
            tour.show(page: 3)
        }
        pump(0.1)
        check("page replacement: Dictation and its practice box are released", held && page == nil && practice == nil,
              "page \(page == nil ? "gone" : "ALIVE"), practice box \(practice == nil ? "gone" : "ALIVE")"
                + holders(of: practice, in: tour.tourWindow))
        tour.tourWindow?.close()
    }

    /// What a page lets go of as it leaves, read on a page and box the row itself keeps alive.
    private static func retireRows() {
        let ways: [(String, (FeatureTourWindowController) -> Void)] = [
            ("close", { $0.tourWindow?.close() }), ("page replacement", { $0.show(page: 3) }),
        ]
        for (way, leave) in ways {
            let stage = Stage()
            let tour = shownTour(page: 2, stage)
            if let page = tour.installedPage, let text = page.practiceField as? FeatureTourPracticeTextView {
                text.string = "words said into the practice box"
                let wired = text.onFocusChange != nil && text.superview != nil
                leave(tour)
                check("\(way): the practice box is emptied, detached and unhooked",
                      wired && text.string.isEmpty && text.superview == nil && text.onFocusChange == nil
                        && page.practiceField == nil,
                      "\(text.string.count) characters, superview \(text.superview != nil), "
                        + "focus callback \(text.onFocusChange != nil)")
            } else {
                check("\(way): the practice box is emptied, detached and unhooked", false, "no practice box")
            }
            tour.tourWindow?.close()

            let first = shownTour(page: 0, Stage())
            let next = first.installedPage.flatMap { SelfTestRenderCapture.find(ID.next, in: $0) as? NSButton }
            let had = next?.keyEquivalent == "\r"
            leave(first)
            check("\(way): the page that left gives up Return", had && next?.keyEquivalent == "")
            first.tourWindow?.close()
        }
    }

    private static func reducedOpenRows() {
        let stage = Stage()
        stage.reduceMotion = true
        let tour = shownTour(page: 2, stage)
        let first = FeatureTour.chordItems(page: tour.pages[2], map: .defaults()).first?.id ?? "none"
        if let page = tour.installedPage {
            check("opened with Reduce Motion on: the first item at tap, no timer ever",
                  !page.isPlaybackRunning && page.player?.timersMade == 0 && frame(page) == "\(first):tap",
                  frame(page))
        } else {
            check("opened with Reduce Motion on: the first item at tap, no timer ever", false, "no page")
        }
        tour.tourWindow?.close()
    }

    private static func pump(_ seconds: TimeInterval) {
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    // MARK: - is it visible

    private static func ratio(_ value: CGFloat) -> String { String(format: "%.1f:1", value) }

    /// The capture's corners: a page photographed over its backdrop has no transparent pixel.
    private static func opaqueProblems(_ pixels: SelfTestRenderCapture.Pixels) -> [String] {
        let corners = [(0, 0), (pixels.width - 1, 0), (0, pixels.height - 1), (pixels.width - 1, pixels.height - 1)]
        let clear = corners.filter { pixels.alpha(x: $0.0, y: $0.1) < 1 }
        return clear.isEmpty ? [] : ["\(clear.count) of 4 corners transparent: the capture has no backdrop"]
    }

    /// (c) The title: there, non-empty, and 4.5:1 by colour resolution AND in the pixels. Each problem names the
    /// way it failed ("colours" or "pixels"), which the white-on-white negative control reads.
    private static func titleProblems(in view: NSView, pixels: SelfTestRenderCapture.Pixels?) -> [String] {
        guard let title = SelfTestRenderCapture.label(ID.title, in: view) else { return ["no title label"] }
        guard !title.stringValue.trimmingCharacters(in: .whitespaces).isEmpty else { return ["the title is empty"] }
        var problems: [String] = []
        let byColour = SelfTestRenderCapture.textContrast(title)
        if byColour < minimumTextContrast { problems.append("title colours \(ratio(byColour))") }
        if let pixels {
            if let seen = pixels.textContrast(in: SelfTestRenderCapture.textRect(of: title), of: title) {
                if seen < minimumTextContrast { problems.append("title pixels \(ratio(seen))") }
            } else {
                problems.append("title pixels: the title is outside the capture")
            }
        } else {
            problems.append("title pixels: no capture")
        }
        return problems
    }

    /// (a) Every label with text, by colour resolution.
    private static func labelProblems(in view: NSView) -> (problems: [String], summary: String) {
        var problems: [String] = []
        var lowest: (CGFloat, String)?
        for case let field as NSTextField in SelfTestRenderCapture.allViews(in: view)
        where !field.isHiddenOrHasHiddenAncestor && !field.stringValue.isEmpty && field.frame.width > 1 {
            let value = SelfTestRenderCapture.textContrast(field)
            let who = "\(SelfTestRenderCapture.owner(of: field)) \"\(field.stringValue.prefix(24))\""
            if value < minimumTextContrast { problems.append("\(who) \(ratio(value))") }
            if lowest == nil || value < lowest!.0 { lowest = (value, who) }
        }
        let summary = lowest.map { "lowest \(ratio($0.0)): \($0.1)" } ?? "no labels"
        return (problems, summary)
    }

    /// (a) Every button: a title, and 4.5:1 against its bezel in the pixels. Disabled buttons are exempt from the
    /// ratio (WCAG 1.4.3 exempts inactive controls), not from having a title.
    private static func buttonProblems(in view: NSView, pixels: SelfTestRenderCapture.Pixels?)
        -> (problems: [String], summary: String) {
        var problems: [String] = []
        var seen: [String] = []
        for case let button as NSButton in SelfTestRenderCapture.allViews(in: view) where !button.isHiddenOrHasHiddenAncestor {
            let who = SelfTestRenderCapture.owner(of: button)
            guard !button.title.trimmingCharacters(in: .whitespaces).isEmpty else {
                problems.append("\(who) has no title")
                continue
            }
            guard let pixels else {
                problems.append("\(who) \"\(button.title)\": no capture")
                continue
            }
            guard let value = pixels.textContrast(in: SelfTestRenderCapture.titleRect(of: button), of: button) else {
                problems.append("\(who) \"\(button.title)\" is outside the capture")
                continue
            }
            if button.isEnabled {
                if value < minimumTextContrast { problems.append("\"\(button.title)\" \(ratio(value))") }
                seen.append("\(button.title) \(ratio(value))")
            } else {
                seen.append("\(button.title) \(ratio(value)) (disabled, exempt)")
            }
        }
        return (problems, seen.joined(separator: ", "))
    }

    /// The selected button's glow: set on its layer, and in the pixels 3 pt left of it, which must stand off the
    /// bare panel in the page's margin at the same height. Sample at quarter height, above the centred page
    /// dots: with fourteen dots the left-of-Back midpoint is inside the last dot, not bare panel.
    /// The light and dark comparison alone would pass two
    /// renders that had both lost it.
    private static func glowProblems(of button: NSView?, in view: NSView,
                                     pixels: SelfTestRenderCapture.Pixels?) -> [String] {
        guard let button, let layer = button.layer else { return ["no button layer"] }
        var problems: [String] = []
        if !(layer.shadowOpacity > 0.5 && layer.shadowRadius > 0 && !layer.masksToBounds) {
            problems.append("layer: shadow opacity \(layer.shadowOpacity), radius \(Int(layer.shadowRadius)), "
                + "masks \(layer.masksToBounds)")
        }
        let y = button.frame.minY + button.frame.height / 4
        guard let pixels,
              let beside = pixels.bounds(of: NSRect(x: button.frame.minX - 3, y: y, width: 1, height: 1), in: view),
              let margin = pixels.bounds(of: NSRect(x: 12, y: y, width: 1, height: 1), in: view) else {
            return problems + ["pixels: no sample"]
        }
        let lift = pixels.rgb(x: beside.x0, y: beside.y0).distance(to: pixels.rgb(x: margin.x0, y: margin.y0))
        if lift < 0.05 { problems.append("pixels: no glow beside it (\(String(format: "%.3f", lift)))") }
        return problems
    }

    /// (d) The dots: the view says `expected` with `current` lit, AND the pixels show `expected` separate dots
    /// along the strip's middle row at 3:1 against the backdrop, the current one a different colour from the
    /// rest. The S7 capture fails here: its ten unlit dots were white on transparency, so only the green one showed.
    private static func dotProblems(in view: NSView, pixels: SelfTestRenderCapture.Pixels?, expected: Int,
                                    current: Int) -> [String] {
        guard let dots = SelfTestRenderCapture.find(ID.dots, in: view) as? FeatureTourDotsView else {
            return ["no page dots"]
        }
        var problems: [String] = []
        if dots.count != expected { problems.append("the strip has \(dots.count) dots for \(expected) pages") }
        if dots.current != current { problems.append("dot \(dots.current + 1) is lit on page \(current + 1)") }
        guard let pixels else { return problems + ["no capture"] }
        // Six points of backdrop either side of the strip, then its middle row, left to right.
        guard let strip = pixels.bounds(of: dots.bounds.insetBy(dx: -6, dy: 0), in: dots) else {
            return problems + ["the dots are outside the capture"]
        }
        let row = (strip.y0 + strip.y1) / 2
        let backdrop = pixels.rgb(x: strip.x0, y: row)
        var runs: [SelfTestRenderCapture.RGB] = []
        var inDot = false
        var runStart = 0
        for x in strip.x0..<strip.x1 {
            let lit = SelfTestRenderCapture.contrast(pixels.rgb(x: x, y: row), backdrop) >= minimumDotContrast
            if lit && !inDot { runStart = x }
            if !lit && inDot { runs.append(pixels.rgb(x: (runStart + x - 1) / 2, y: row)) }
            inDot = lit
        }
        if inDot { runs.append(pixels.rgb(x: (runStart + strip.x1 - 1) / 2, y: row)) }
        guard runs.count == expected else {
            return problems + ["\(runs.count) of \(expected) dots visible at \(Int(minimumDotContrast)):1"]
        }
        let lit = runs[current]
        let others = runs.enumerated().filter { $0.offset != current }.map(\.element)
        if let closest = others.map({ $0.distance(to: lit) }).min(), closest < 0.25 {
            problems.append("the current dot is not distinct (colour distance \(String(format: "%.2f", closest)))")
        }
        if let first = others.first, let spread = others.map({ $0.distance(to: first) }).max(), spread > 0.12 {
            problems.append("the other dots are not alike (colour spread \(String(format: "%.2f", spread)))")
        }
        return problems
    }

    // MARK: - negative controls

    /// (e) Each mutant must FAIL the check it targets; a mutant that passes means the check cannot see the bug,
    /// and the gate fails. Mutants are judged, never written to `<outdir>`, so no mutant PNG is mistaken for a page.
    private static func negativeControls() {
        pass = .dark
        NSApplication.shared.appearance = Pass.dark.appearance
        let tour = controller()

        // An empty page: the ink check.
        let size = tour.makePageView(0).frame.size
        let empty = FlippedSectionView(frame: NSRect(origin: .zero, size: size))
        let emptyInk = SelfTestRenderCapture.render(empty).map(SelfTestRenderCapture.inkFraction) ?? 0
        check("negative control: an empty page of the same size fails the ink check", emptyInk <= 0.01,
              "ink=\(String(format: "%.3f", emptyInk))")

        // White title on a white page: the title check, by colour resolution AND by pixels.
        let whiteOnWhite = hosted(tour.makePageView(0))
        whiteOnWhite.layer?.backgroundColor = NSColor.white.cgColor
        if let title = SelfTestRenderCapture.label(ID.title, in: whiteOnWhite) {
            title.textColor = .white
            title.attributedStringValue = NSAttributedString(string: title.stringValue, attributes: [
                .foregroundColor: NSColor.white,
                .font: title.font ?? NSFont.systemFont(ofSize: 18),
            ])
        }
        let mutantPixels = SelfTestRenderCapture.render(whiteOnWhite)
            .flatMap { SelfTestRenderCapture.Pixels($0, of: whiteOnWhite) }
        let mutantTitle = titleProblems(in: whiteOnWhite, pixels: mutantPixels)
        check("negative control: a white title on a white page fails the title check by colour resolution",
              mutantTitle.contains { $0.hasPrefix("title colours") }, mutantTitle.joined(separator: "; "))
        check("negative control: ... and by pixels", mutantTitle.contains { $0.hasPrefix("title pixels") },
              mutantTitle.joined(separator: "; "))
        let mutantLabels = labelProblems(in: whiteOnWhite).problems
        check("negative control: ... and the every-label check names it",
              mutantLabels.contains { $0.hasPrefix(ID.title) }, mutantLabels.joined(separator: "; "))

        // The S7 failure: a page drawn on nothing (page 2, which has the Settings link), no window, its panel fill
        // removed, so text and cells made for the dark panel land on transparency, which a viewer shows as white.
        let bare = tour.makePageView(1)
        bare.layer?.backgroundColor = nil
        let barePixels = SelfTestRenderCapture.render(bare).flatMap { SelfTestRenderCapture.Pixels($0, of: bare) }
        let bareTitle = titleProblems(in: bare, pixels: barePixels)
        check("negative control: a page drawn on nothing (the S7 failure) fails the title check in the pixels",
              bareTitle.contains { $0.hasPrefix("title pixels") }, bareTitle.joined(separator: "; "))
        let bareButtons = buttonProblems(in: bare, pixels: barePixels).problems
        check("negative control: ... fails the button check", !bareButtons.isEmpty,
              bareButtons.joined(separator: "; "))
        let bareDots = dotProblems(in: bare, pixels: barePixels, expected: tour.pages.count, current: 1)
        check("negative control: ... fails the dot check - its dots are drawn on nothing", !bareDots.isEmpty,
              bareDots.joined(separator: "; "))
        let bareOpaque = barePixels.map(opaqueProblems) ?? []
        check("negative control: ... and the opacity check", !bareOpaque.isEmpty, bareOpaque.joined(separator: "; "))

        // Back is not selected, so it has no glow to find.
        let plain = hosted(tour.makePageView(1))
        let plainPixels = SelfTestRenderCapture.render(plain).flatMap { SelfTestRenderCapture.Pixels($0, of: plain) }
        let unlit = glowProblems(of: SelfTestRenderCapture.find(ID.back, in: plain), in: plain, pixels: plainPixels)
        check("negative control: Back, not selected, fails the glow check in its layer and in the pixels",
              unlit.contains { $0.hasPrefix("layer") } && unlit.contains { $0.hasPrefix("pixels: no glow") },
              unlit.joined(separator: "; "))

        // One dot where there should be fourteen.
        let strip = FlippedSectionView(frame: NSRect(x: 0, y: 0, width: 620, height: 58))
        strip.appearance = FeatureTourWindowController.drawingAppearance
        let stripHost = NSWindow(contentRect: strip.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        stripHost.contentView?.addSubview(strip)
        hosts.append(stripHost)
        strip.wantsLayer = true
        strip.layer?.backgroundColor = FeatureTourWindowController.panelColor.cgColor
        let one = FeatureTourDotsView(count: 1, current: 0)
        one.identifier = NSUserInterfaceItemIdentifier(ID.dots)
        one.frame.origin = NSPoint(x: ((620 - one.frame.width) / 2).rounded(), y: 25)
        strip.addSubview(one)
        let stripPixels = SelfTestRenderCapture.render(strip).flatMap { SelfTestRenderCapture.Pixels($0, of: strip) }
        let oneDot = dotProblems(in: strip, pixels: stripPixels, expected: tour.pages.count, current: 0)
        check("negative control: a one-dot strip fails the dot check", !oneDot.isEmpty, oneDot.joined(separator: "; "))
    }
}
