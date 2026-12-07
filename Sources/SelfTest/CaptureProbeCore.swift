import Foundation

/// The parts of `--capture-exclusion-probe` that need no window: running the capture tool, owning the files,
/// judging pixels and putting state back. Foundation only, so its rows run without a screen.
///
/// The full-screen capture is written into a new directory the probe makes for itself in the temporary
/// directory, and that directory is removed after every capture, failed ones included. A probe process that
/// is killed during a capture cannot clean up: `viddydictate-capture-probe-*` in the temporary directory
/// then holds a full-screen image, to be deleted by hand.
enum CaptureProbeCore {
    static let scratchPrefix = "viddydictate-capture-probe-"
    /// No sound, main display only: the screen the probe covers and measures.
    static let captureArguments = ["-x", "-m"]

    /// A step that proves nothing. It fails the run.
    struct Void_: Error { let why: String }

    /// Which window was photographed and where. Both captures of one overlay must agree.
    struct Geometry: Equatable {
        let window: Int
        let bounds: CGRect
    }

    typealias Wait = (TimeInterval, () -> Bool) -> Bool
    typealias RGB = (Double, Double, Double)

    /// Pins the Deck, switches off, runs `body`, then switches off again, puts the stored switch value back
    /// and removes the backdrop. The pinned reader is never swapped back: a poll tick already admitted could
    /// otherwise reach the real Deck. The probe process exits right after.
    static func session(deckOn: Bool, defaults: UserDefaults, domain: String, key: String,
                        switchOff: () -> Void, removeBackdrop: () -> Void, body: () -> Bool) -> Bool {
        defaults.synchronize()
        let prior = (defaults.persistentDomain(forName: domain) ?? [:])[key]
        CaptureExclusion.deckReader = { DeckMicModel.Signal(on: deckOn, since: nil) }
        switchOff()
        defer {
            switchOff()
            if let prior = prior { defaults.set(prior, forKey: key) } else { defaults.removeObject(forKey: key) }
            defaults.synchronize()
            removeBackdrop()
        }
        return body()
    }

    /// One bounded run of `executable`, returning the image bytes and the geometry seen both before and
    /// after. `expected` is the geometry of the overlay's earlier capture, nil for its first.
    static func capture(expected: Geometry?, geometry: () -> Geometry?, executable: URL, scratchParent: URL,
                        deadline: TimeInterval, wait: Wait) -> Result<(data: Data, geometry: Geometry), Void_> {
        guard let before = geometry() else { return .failure(Void_(why: "not on screen before the capture")) }
        if let expected = expected, expected != before {
            return .failure(Void_(why: "moved between the two captures: \(expected) then \(before)"))
        }
        let scratch = scratchParent.appendingPathComponent(scratchPrefix + UUID().uuidString, isDirectory: true)
        do {
            // Fails if the name exists, so what is removed below is only what this call made.
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(Void_(why: "no scratch directory: \(error)"))
        }
        let taken = take(into: scratch, executable: executable, deadline: deadline, wait: wait)
        do { try FileManager.default.removeItem(at: scratch) } catch {
            return .failure(Void_(why: "the full capture could not be removed, delete \(scratch.path): \(error)"))
        }
        switch taken {
        case .failure(let void):
            return .failure(void)
        case .success(let data):
            guard geometry() == before else {
                return .failure(Void_(why: "moved or left the screen during the capture"))
            }
            return .success((data, before))
        }
    }

    private static func take(into scratch: URL, executable: URL, deadline: TimeInterval,
                             wait: Wait) -> Result<Data, Void_> {
        let full = scratch.appendingPathComponent("full.png")
        let process = Process()
        process.executableURL = executable
        process.arguments = captureArguments + [full.path]
        do { try process.run() } catch { return .failure(Void_(why: "screencapture did not start: \(error)")) }
        if !wait(deadline, { !process.isRunning }) {
            process.terminate()
            if !wait(1, { !process.isRunning }) {
                kill(process.processIdentifier, SIGKILL)
                _ = wait(2, { !process.isRunning })
            }
            return .failure(Void_(why: "screencapture did not finish within \(deadline) s"))
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? []
        guard process.terminationStatus == 0, files == [full.lastPathComponent],
              let data = try? Data(contentsOf: full), !data.isEmpty else {
            return .failure(Void_(why: "no single capture, status \(process.terminationStatus), files \(files) "
                                      + "(Screen Recording permission?)"))
        }
        return .success(data)
    }

    /// The share of `pixels` that differs from the backdrop colour sampled in `control`. A control that is
    /// not the yellow backdrop is void; a capture made without Screen Recording permission shows no windows.
    static func difference(pixels: [RGB], control: [RGB], tolerance: Double) -> Result<Double, Void_> {
        guard !pixels.isEmpty, !control.isEmpty else { return .failure(Void_(why: "no pixels to compare")) }
        let sum = control.reduce((0.0, 0.0, 0.0)) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
        let n = Double(control.count)
        let colour = (sum.0 / n, sum.1 / n, sum.2 / n)
        guard colour.0 > 0.6, colour.1 > 0.6, colour.2 < 0.5 else {
            return .failure(Void_(why: "the control point is not the yellow backdrop: \(colour)"))
        }
        let differing = pixels.filter {
            abs($0.0 - colour.0) > tolerance || abs($0.1 - colour.1) > tolerance
                || abs($0.2 - colour.2) > tolerance
        }.count
        return .success(Double(differing) / Double(pixels.count))
    }

    /// Names carry the Deck setting, so the two runs can share one output directory.
    static func evidenceName(overlay: String, deckOn: Bool, control: Bool) -> String {
        "\(overlay)-deck-\(deckOn ? "on" : "off")-\(control ? "control" : "switch-on").png"
    }

    /// Nil once the bytes are at `url`; otherwise why not.
    static func writeEvidence(_ png: Data?, to url: URL) -> String? {
        guard let png = png, !png.isEmpty else { return "the crop could not be made into a PNG" }
        do { try png.write(to: url, options: .atomic) } catch {
            return "the crop was not written to \(url.path): \(error)"
        }
        return nil
    }
}
