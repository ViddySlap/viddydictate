import Foundation

/// VDHIDE slice 2, part of the settings-defaults selftest: the capture probe's file, process and teardown
/// rules, with shell scripts standing in for `screencapture`. No window, no screen, no real Deck.
enum CaptureProbeCoreSelfTest {
    private typealias Core = CaptureProbeCore

    static func run(_ reporter: SelfTestReporter) {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("vdhide-probe-rows-\(UUID().uuidString)",
                                                                   isDirectory: true)
        guard (try? files.createDirectory(at: root, withIntermediateDirectories: true)) != nil else {
            reporter.record("capture probe: scratch root opens", false)
            return
        }
        defer { try? files.removeItem(at: root) }

        let here = Core.Geometry(window: 7, bounds: CGRect(x: 10, y: 20, width: 300, height: 40))
        func list(_ url: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
        func tool(_ name: String, _ body: String) -> URL {
            let url = root.appendingPathComponent(name)
            try? Data("#!/bin/sh\nfor out; do :; done\n\(body)\n".utf8).write(to: url)
            try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        func directory(_ name: String) -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try? files.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func shoot(_ executable: URL, into parent: URL, expected: Core.Geometry? = nil,
                   geometry: () -> Core.Geometry? = { Core.Geometry(window: 7,
                       bounds: CGRect(x: 10, y: 20, width: 300, height: 40)) },
                   deadline: TimeInterval = 5) -> (data: Data?, why: String) {
            switch Core.capture(expected: expected, geometry: geometry, executable: executable,
                                scratchParent: parent, deadline: deadline, wait: wait) {
            case .success(let shot): return (shot.data, "")
            case .failure(let void): return (nil, void.why)
            }
        }

        let argv = root.appendingPathComponent("argv")
        // Like a two-display Mac: without a display selector a second file appears beside the first.
        let good = tool("good", """
            echo "$@" > '\(argv.path)'
            printf image > "$out"
            case " $* " in *" -m "*) : ;; *) printf second > "${out%.png}-2.png" ;; esac
            """)
        let goodParent = directory("good-parent")
        let ok = shoot(good, into: goodParent)
        let called = ((try? String(contentsOf: argv, encoding: .utf8)) ?? "").split(separator: " ")
        reporter.record("capture probe: one capture of the main display only, then no file left",
                        ok.data == Data("image".utf8) && called.prefix(2) == ["-x", "-m"] && called.count == 3
                            && list(goodParent).isEmpty, "\(ok.why) argv=\(called.prefix(2))")

        // The caller's own entry, under the name the full capture once had.
        let owned = directory("owned")
        let named = directory("owned/hud-full-box-control-full.png")
        let sentinel = named.appendingPathComponent("sentinel")
        try? Data("keep".utf8).write(to: sentinel)
        let failing = tool("failing", "printf partial > \"$out\"; exit 1")
        let failed = shoot(failing, into: owned)
        reporter.record("capture probe: a failed capture removes its own image and keeps the caller's entries",
                        failed.data == nil && (try? Data(contentsOf: sentinel)) == Data("keep".utf8)
                            && list(owned) == ["hud-full-box-control-full.png"], "left=\(list(owned))")

        let locked = directory("locked")
        let locking = tool("locking", "printf image > \"$out\"; chmod 500 \"${out%/*}\"")
        let kept = shoot(locking, into: locked)
        reporter.record("capture probe: a full image that cannot be removed voids the capture and is named",
                        kept.data == nil && kept.why.contains(Core.scratchPrefix), kept.why)
        for name in list(locked) {
            try? files.setAttributes([.posixPermissions: 0o700],
                                     ofItemAtPath: locked.appendingPathComponent(name).path)
        }

        let denied = shoot(tool("denied", "exit 1"), into: directory("denied-parent"))
        reporter.record("capture probe: a refused capture is void", denied.data == nil, denied.why)

        let grey = [(0.4, 0.4, 0.4)]
        let yellow = [(1.0, 1.0, 0.0)]
        var wallpaper = false
        if case .failure = Core.difference(pixels: grey, control: grey, tolerance: 0.06) { wallpaper = true }
        var half = -1.0
        if case .success(let value) = Core.difference(pixels: grey + yellow, control: yellow, tolerance: 0.06) {
            half = value
        }
        reporter.record("capture probe: a capture without the backdrop is void, with it pixels are counted",
                        wallpaper && half == 0.5, "wallpaper void=\(wallpaper) half=\(half)")

        var moves = [here, here]
        let first = shoot(good, into: goodParent, geometry: { moves.removeFirst() })
        let moved = Core.Geometry(window: 7, bounds: here.bounds.offsetBy(dx: 0, dy: 5))
        let other = Core.Geometry(window: 8, bounds: here.bounds)
        let after = shoot(good, into: goodParent, expected: here, geometry: { moved })
        let swapped = shoot(good, into: goodParent, expected: here, geometry: { other })
        let same = shoot(good, into: goodParent, expected: here)
        reporter.record("capture probe: a window moved or replaced between the two captures is void",
                        first.data != nil && same.data != nil && after.data == nil && swapped.data == nil, after.why)
        var during = [here, moved]
        let drifted = shoot(good, into: goodParent, geometry: { during.removeFirst() })
        reporter.record("capture probe: a window that moves during a capture is void", drifted.data == nil,
                        drifted.why)

        // `exec` keeps the shell's process id, so the id written here is the one that has to be gone.
        let pid = root.appendingPathComponent("pid")
        checkSession(reporter, hang: tool("hang", "echo $$ > '\(pid.path)'; printf partial > \"$out\"; exec sleep 30"),
                     stubborn: tool("stubborn", "echo $$ > '\(pid.path)'; trap '' TERM; exec sleep 30"), pid: pid,
                     parent: directory("hung"),
                     shoot: { shoot($0, into: $1, deadline: 0.5) })

        let names = [false, true].flatMap { deck in
            [true, false].map { Core.evidenceName(overlay: "hud-full-box", deckOn: deck, control: $0) }
        }
        reporter.record("capture probe: the two runs keep four different evidence names",
                        Set(names).count == 4, "\(names)")

        let out = directory("out")
        let blocked = directory("out/\(names[0])")
        let keep = blocked.appendingPathComponent("sentinel")
        try? Data("keep".utf8).write(to: keep)
        let refused = Core.writeEvidence(Data("png".utf8), to: out.appendingPathComponent(names[0]))
        let stale = out.appendingPathComponent(names[1])
        try? Data("stale".utf8).write(to: stale)
        let written = Core.writeEvidence(Data("png".utf8), to: stale)
        reporter.record("capture probe: an unwritable or empty crop is an error, a written one replaces the old",
                        refused != nil && Core.writeEvidence(nil, to: stale) != nil && written == nil
                            && (try? Data(contentsOf: stale)) == Data("png".utf8)
                            && (try? Data(contentsOf: keep)) == Data("keep".utf8))
    }

    private static func checkSession(_ reporter: SelfTestReporter, hang: URL, stubborn: URL, pid: URL,
                                     parent: URL,
                                     shoot: (URL, URL) -> (data: Data?, why: String)) {
        let suiteName = "test.viddydictate.selftest.capture-probe"
        let key = "hideHUDFromCapture"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            reporter.record("capture probe: scratch suite opens", false)
            return
        }
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }
        func stored() -> Any? {
            suite.synchronize()
            return (suite.persistentDomain(forName: suiteName) ?? [:])[key]
        }

        var realCalls = 0
        let lock = NSLock()
        let real: () -> DeckMicModel.Signal? = {
            lock.lock(); realCalls += 1; lock.unlock()
            return DeckMicModel.Signal(on: true, since: nil)
        }
        let previous = CaptureExclusion.deckReader
        defer { CaptureExclusion.deckReader = previous }

        for (tool, prior) in [(hang, Optional(true)), (stubborn, nil)] {
            if let prior = prior { suite.set(prior, forKey: key) } else { suite.removeObject(forKey: key) }
            CaptureExclusion.deckReader = real
            var removed = 0
            var why = ""
            let started = Date()
            let passed = Core.session(deckOn: false, defaults: suite, domain: suiteName, key: key,
                                      switchOff: { suite.set(false, forKey: key) },
                                      removeBackdrop: {
                // A tick admitted before teardown reads the reader now, off main.
                DispatchQueue(label: "vdhide.latetick").sync { _ = CaptureExclusion.deckReader() }
                removed += 1
            }, body: {
                suite.set(true, forKey: key)
                let shot = shoot(tool, parent)
                why = shot.why
                return shot.data != nil
            })
            let took = Date().timeIntervalSince(started)
            let left = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? ["unread"]
            let child = pid_t(((try? String(contentsOf: pid, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let gone = child > 0 && kill(child, 0) != 0
            try? FileManager.default.removeItem(at: pid)
            let label = prior == nil ? "that ignores TERM, key absent before" : "that hangs, key set before"
            reporter.record("capture probe: a capture \(label), is void, then all is put back",
                            !passed && why.contains("did not finish") && took < 10 && removed == 1
                                && stored() as? Bool == prior && left.isEmpty && gone,
                            "took=\((took * 10).rounded() / 10)s child gone=\(gone) \(why)")
            let late = CaptureExclusion.deckReader()
            reporter.record("capture probe: a late tick after a capture \(label) asks no real Deck",
                            realCalls == 0 && late?.on == false, "real calls=\(realCalls)")
        }
    }

    private static func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            if Date() >= end { return false }
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            Thread.sleep(forTimeInterval: 0.005)
        }
        return true
    }
}
