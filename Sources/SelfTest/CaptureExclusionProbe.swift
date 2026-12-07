import Cocoa

/// `--capture-exclusion-probe <outDir> --real-hud --deck off|on`: does a real `screencapture -x` leave the
/// real HUD windows out once the switch goes on, with no re-show? Opt-in, GUI tier, NOT in
/// scripts/verify.sh: it covers the primary screen and needs Screen Recording permission.
///
/// For the full HUD box, the info pill and the mode badge, over a yellow backdrop:
///  1. hold the overlay on screen, its expiry suspended;
///  2. switch off: its frame in the capture must differ from the backdrop in at least 30% of pixels;
///  3. switch on through the real setter, wait for the pinned Deck result to apply, capture again. With
///     `--deck off` the frame must match the backdrop in at least 99% of pixels; with `--deck on` it must
///     still pass step 2's test.
/// A capture taken while the overlay is off screen, or a wait that times out, is VOID and fails the run.
///
/// It runs only in the test app, whose defaults domain is not the installed app's, and puts the stored
/// switch value back. The Deck is a pinned constant until the process exits, so the helper is never asked.
/// Only the main display is captured, within a time limit. Each full-screen capture is deleted at once; only
/// the overlay's own rectangle is kept in `outDir`. See `CaptureProbeCore` for what a killed run leaves.
enum CaptureExclusionProbe {
    private static let tag = "[capture-exclusion-probe]"
    private static let key = "hideHUDFromCapture"
    private static let usage = "usage: --capture-exclusion-probe <outDir> --real-hud --deck off|on"
    /// A channel further than this from the backdrop control colour makes a pixel differ.
    private static let tolerance = 0.06
    private static let captureDeadline: TimeInterval = 20

    private struct Overlay {
        let name: String
        let show: () -> Void
        let remove: () -> Void
    }

    static func run(arguments: [String]) -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let flag = arguments.firstIndex(of: "--capture-exclusion-probe"), flag + 1 < arguments.count,
              !arguments[flag + 1].hasPrefix("--"), arguments.contains("--real-hud"),
              let deckFlag = arguments.firstIndex(of: "--deck"), deckFlag + 1 < arguments.count,
              ["off", "on"].contains(arguments[deckFlag + 1]) else {
            print("\(tag) FAIL: \(usage)")
            return 2
        }
        let outDir = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        let deckOn = arguments[deckFlag + 1] == "on"
        guard let domain = Bundle.main.bundleIdentifier, domain != AppIdentity.bundleID,
              domain.hasSuffix(".tests") else {
            print("\(tag) FAIL: runs only in the test app, never against the installed app's defaults")
            return 2
        }
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch {
            print("\(tag) FAIL: cannot create \(outDir.path): \(error)")
            return 2
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        // The primary screen: window-list coordinates start there, and `screencapture -m` captures it.
        guard let screen = NSScreen.screens.first else {
            print("\(tag) FAIL: no screen")
            return 1
        }

        let backdrop = makeBackdrop(screen.frame)
        let passed = CaptureProbeCore.session(
            deckOn: deckOn, defaults: UserDefaults.standard, domain: domain, key: key,
            switchOff: { Settings.hideHUDFromCapture = false },
            removeBackdrop: { backdrop.orderOut(nil) }
        ) {
            CaptureExclusion.start()
            backdrop.orderFrontRegardless()
            pump(0.5)

            var every = true
            for overlay in overlays(on: screen) {
                Settings.hideHUDFromCapture = false
                pump(0.3)
                if !check(overlay, deckOn: deckOn, screen: screen, outDir: outDir) { every = false }
                overlay.remove()
                pump(0.3)
            }
            return every
        }
        print("\(tag) \(passed ? "PASS" : "FAIL"): real HUD windows with the Deck pinned \(deckOn ? "on" : "off")")
        return passed ? 0 : 1
    }

    private static func overlays(on screen: NSScreen) -> [Overlay] {
        let visible = screen.visibleFrame
        let anchor = NSRect(x: visible.midX - 150, y: visible.midY, width: 300, height: 40)
        var hud: HUDPanel?
        var pill: InfoPillPanel?
        var badge: ModeBadgePanel?
        return [
            Overlay(name: "hud-full-box", show: {
                let panel = HUDPanel()
                panel.pointerProviderForTesting = { NSPoint(x: visible.midX, y: visible.midY) }
                panel.screensProviderForTesting = {
                    [HUDPointerPlacement.Screen(frame: screen.frame, visible: visible)]
                }
                // A forced-full toast neither follows the pointer nor fades; the dwell outlasts the step.
                panel.toast("Capture exclusion probe: fixed text in the full box.", duration: 3600,
                            forceFull: true)
                hud = panel
            }, remove: { hud?.hide() }),
            Overlay(name: "info-pill", show: {
                let panel = InfoPillPanel()
                // Every element on, so the capsule fills the window's whole band. It has no expiry.
                panel.apply(locked: true, cleanupEnabled: true, level: 1, bullseyeArmed: true,
                            scope: anchor, visible: visible, ps: 1, animated: false)
                pill = panel
            }, remove: { pill?.hide() }),
            Overlay(name: "mode-badge", show: {
                let panel = ModeBadgePanel()
                panel.flash(glyph: "?", label: "Cleanup", above: anchor)
                panel.suspendExpiryForTesting()
                badge = panel
            }, remove: { badge?.hide() }),
        ]
    }

    private static func check(_ overlay: Overlay, deckOn: Bool, screen: NSScreen, outDir: URL) -> Bool {
        let app = NSApplication.shared
        let before = Set(app.windows.map { ObjectIdentifier($0) })
        overlay.show()
        pump(0.8)
        let made = app.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
        guard made.count == 1, let window = made.first else {
            print("\(tag) \(overlay.name) VOID: expected one new visible window, found \(made.map { $0.frame })")
            return false
        }

        let controlName = CaptureProbeCore.evidenceName(overlay: overlay.name, deckOn: deckOn, control: true)
        guard let first = capture(window, name: controlName, expected: nil, screen: screen, outDir: outDir)
        else { return false }
        let control = first.differs
        let controlOK = control >= 0.30
        print("\(tag) \(overlay.name) switch off: \(percent(control)) differs from the backdrop "
            + "(need >= 30%) \(controlOK ? "PASS" : "FAIL")")
        // Without the overlay's own pixels in the control, "hidden" afterwards would prove nothing.
        guard controlOK else { return false }

        Settings.hideHUDFromCapture = true
        guard wait(3, until: { CaptureExclusion.appliedGeneration == CaptureExclusion.generation }) else {
            print("\(tag) \(overlay.name) VOID: the pinned Deck result did not apply within 3 s")
            return false
        }
        pump(0.5)
        let name = CaptureProbeCore.evidenceName(overlay: overlay.name, deckOn: deckOn, control: false)
        // The same window in the same place as the control, or the two say nothing about each other.
        guard let second = capture(window, name: name, expected: first.geometry, screen: screen, outDir: outDir)
        else { return false }
        let differs = second.differs
        let ok = deckOn ? differs >= 0.30 : 1 - differs >= 0.99
        let result = deckOn ? "\(percent(differs)) differs from the backdrop (need >= 30%)"
                            : "\(percent(1 - differs)) matches the backdrop (need >= 99%)"
        print("\(tag) \(overlay.name) switch on: sharingType=\(window.sharingType.rawValue) \(result) "
            + (ok ? "PASS" : "FAIL"))
        return ok
    }

    /// The window's bounds in the window list (top-left origin), only while it is really on screen.
    private static func onScreenBounds(_ window: NSWindow) -> CGRect? {
        guard window.isVisible,
              let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
              let entry = list.first(where: { $0[kCGWindowNumber as String] as? Int == window.windowNumber }),
              entry[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    /// One capture, then the share of the window's rectangle that differs from the backdrop in the same
    /// image, with that rectangle kept as `name` in `outDir`. Nil means void.
    private static func capture(_ window: NSWindow, name: String, expected: CaptureProbeCore.Geometry?,
                                screen: NSScreen, outDir: URL)
        -> (differs: Double, geometry: CaptureProbeCore.Geometry)? {
        func void(_ why: String) -> (differs: Double, geometry: CaptureProbeCore.Geometry)? {
            print("\(tag) \(name) VOID: \(why)")
            return nil
        }
        let shot = CaptureProbeCore.capture(
            expected: expected,
            geometry: {
                onScreenBounds(window).map { CaptureProbeCore.Geometry(window: window.windowNumber, bounds: $0) }
            },
            executable: URL(fileURLWithPath: "/usr/sbin/screencapture"),
            scratchParent: FileManager.default.temporaryDirectory,
            deadline: captureDeadline,
            wait: wait)
        let data: Data
        let geometry: CaptureProbeCore.Geometry
        switch shot {
        case .failure(let failure): return void(failure.why)
        case .success(let taken): (data, geometry) = (taken.data, taken.geometry)
        }
        guard let image = NSBitmapImageRep(data: data)?.cgImage else { return void("the capture is not an image") }

        let bounds = geometry.bounds
        let scale = CGFloat(image.width) / screen.frame.width
        let region = CGRect(x: bounds.minX * scale, y: bounds.minY * scale,
                            width: bounds.width * scale, height: bounds.height * scale).integral
        // Bare backdrop near the bottom of the screen, well below every overlay.
        let point = CGRect(x: CGFloat(image.width) / 2, y: CGFloat(image.height) - 140 * scale,
                           width: 10, height: 10).integral
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard whole.contains(region), whole.contains(point), !region.intersects(point),
              let cut = image.cropping(to: region), let sample = image.cropping(to: point),
              let pixels = rgb(cut), let backdrop = rgb(sample) else {
            return void("the window rectangle or the control point is outside the capture")
        }
        let differs: Double
        switch CaptureProbeCore.difference(pixels: pixels, control: backdrop, tolerance: tolerance) {
        case .failure(let failure): return void(failure.why)
        case .success(let value): differs = value
        }
        let png = NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
        if let why = CaptureProbeCore.writeEvidence(png, to: outDir.appendingPathComponent(name)) {
            return void(why)
        }
        return (differs, geometry)
    }

    private static func rgb(_ image: CGImage) -> [(Double, Double, Double)]? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        return (0..<(width * height)).map {
            (Double(bytes[$0 * 4]) / 255, Double(bytes[$0 * 4 + 1]) / 255, Double(bytes[$0 * 4 + 2]) / 255)
        }
    }

    /// Covers the whole screen just under the HUD's level, so nothing else of the desktop is captured.
    private static func makeBackdrop(_ frame: NSRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.backgroundColor = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
        panel.setFrame(frame, display: true)
        return panel
    }

    private static func percent(_ value: Double) -> String { String(format: "%.2f%%", value * 100) }

    private static func pump(_ seconds: TimeInterval) {
        let app = NSApplication.shared
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default,
                                         dequeue: true) {
                app.sendEvent(event)
            }
            app.updateWindows()
        } while Date() < deadline
    }

    private static func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            if Date() >= end { return false }
            pump(0.02)
        }
        return true
    }
}
