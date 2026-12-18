import Foundation

enum TrayStateMachineChecks {
    typealias M = ScreenshotTrayStateMachine
    static let a = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let b = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    struct Run {
        var state = M.State()
        var effects: [M.Effect] = []
        var now: Double = 0
        var starts = 0
        var ends = 0
        init(enabled: Bool = true, duration: Double = 5) {
            state.enabled = enabled; state.duration = duration; state.hoverEnabled = true
            send(.displaysChanged([1,2], main: 1, custom: nil))
        }
        mutating func send(_ action: M.Action, at: Double? = nil) {
            if let at { now = at }
            let (next, output) = M.reduce(state, .init(action: action, now: now))
            state = next; effects = output
            if output.contains(where: { if case .beginMove = $0 { return true }; return false }) { starts += 1 }
            if output.contains(.endMove) { ends += 1 }
            invariant(output)
        }
        func invariant(_ output: [M.Effect]) {
            check(ends <= starts && starts - ends <= 1, "one move starts/ends exactly once")
            check(output.filter { if case .startExpiry = $0 { return true }; return false }.count <= 1, "at most one expiry schedule per event")
            check(output.filter { if case .present = $0 { return true }; return false }.count <= 1, "coalesced presentation per event")
            check((state.rendered == nil) == (state.renderedScreen == nil), "rendered item and display agree")
            check(!state.enlarged || state.lifetime == .paused, "enlargement owns paused lifetime")
            check(state.rendered == nil || state.rendered == state.displayed?.id, "frame and action item authority agree")
            check(!state.screens.isEmpty || state.rendered == nil, "zero screens cannot render")
            check(state.move == nil || !state.enlarged, "Move cannot enlarge")
            if case let .running(token, _) = state.lifetime { check(token == state.expirySerial, "one live expiry token") }
            for effect in output {
                if case let .present(id, screen) = effect {
                    check(id == state.displayed?.id && state.screens.contains(screen) && state.move == nil && state.holds.isEmpty, "presentation is owned, available and unheld")
                }
            }
        }
        mutating func arrive(_ id: UUID = a, screen: UInt32? = 1) { send(.arrival(.init(id: id, screen: screen))) }
        mutating func move(_ origin: M.Origin = .thumbnail) { send(.moveRequested(origin)); send(.moveReady) }
        mutating func finish(_ restore: Bool = true) { send(.moveCancelled(restore: restore)); send(.moveEnded) }
        mutating func enlarge() { send(.hoverEntered); send(.hoverElapsed(state.hoverSerial)) }
    }
    static func run() {
        var count = 0
        func sequence(_ name: String, _ body: (inout Run) -> Void) {
            var run = Run(); body(&run); count += 1
            print("PASS tray sequence \(name)")
        }
        sequence("R1 indefinite listing failure remembers before base retirement once") { r in
            r = Run(duration:0); r.arrive(); r.send(.listingFailed)
            check(r.effects.filter { $0 == .rememberForResume(a) }.count == 1, "remember once")
            check(r.effects.firstIndex(of:.rememberForResume(a))! < r.effects.firstIndex(of:.retire(a))!, "copy before retire")
            check(r.state.displayed == nil && !r.state.visible && r.state.rendered == nil, "base retirement clears authority")
            r.send(.listingFailed)
            check(!r.effects.contains(.rememberForResume(a)) && !r.effects.contains(.retire(a)), "repeated failure cannot remember or retire again")
            check(!r.effects.contains(.log("screenshot tray: retired (listing-failed)")), "empty retirement is silent")
        }
        sequence("R2 timed listing failure keeps base retirement") { r in
            r.arrive(); r.send(.listingFailed)
            check(!r.effects.contains(.rememberForResume(a)) && r.effects.contains(.retire(a)), "timed item is retired without resume")
            check(r.state.displayed == nil && !r.state.visible, "timed base state")
        }
        sequence("R3 Move listing failure keeps base neutral tile") { r in
            r = Run(duration:0); r.arrive(); r.move()
            let lifetime=r.state.lifetime
            r.send(.listingFailed)
            check(r.effects == [.showTile] && r.state.displayed?.id == a && r.state.displayed?.valid == false, "Move retains base identity and neutral pixels")
            check(r.state.lifetime == lifetime, "Move keeps lifetime")
        }
        for word in ["dismissed", "replaced", "invalid", "listing-failed", "folder-changed", "disabled", "move-ended"] {
            sequence("R4 retire logs once: \(word)") { r in
                r.arrive()
                switch word {
                case "dismissed": r.send(.dismiss)
                case "replaced": r.arrive(b)
                case "invalid": r.send(.validity(a,false)); r.send(.layoutRequested)
                case "listing-failed": r.send(.listingFailed)
                case "folder-changed": r.send(.folderChanged)
                case "disabled": r.send(.settingsChanged(enabled:false,duration:5,hover:true))
                default: r.move(); r.finish(false)
                }
                check(r.effects.filter { $0 == .log("screenshot tray: retired (\(word))") }.count == 1, "one log with caller's word")
                check(r.effects.filter { if case .log = $0 { return true }; return false }.count == 1, "no extra logs")
            }
        }
        sequence("R5 expiration logs hidden once without retirement") { r in
            r.arrive(); let token=r.state.expirySerial
            r.send(.expiryFired(token), at:5)
            check(r.effects.filter { $0 == .log("screenshot tray: hidden (expired)") }.count == 1, "one expiry log")
            check(!r.effects.contains(.retire(a)) && r.state.displayed?.id == a, "expiry is not retirement")
            r.send(.expiryFired(token), at:6)
            check(r.effects.isEmpty, "duplicate expiry is silent")
        }
        sequence("R5b hidden indefinite item cannot be remembered") { r in
            r.arrive(); r.send(.expiryFired(r.state.expirySerial), at:5)
            r.send(.settingsChanged(enabled:true,duration:0,hover:true))
            check(r.state.displayed?.presentedDuration == 0 && !r.state.visible && r.state.displayed?.hasImage == false, "hidden duration edit reproduces released pixels")
            r.send(.listingFailed)
            check(!r.effects.contains(.rememberForResume(a)) && r.effects.contains(.retire(a)), "hidden item keeps base retirement")
            for missing in ["visible", "image"] {
                r = Run(duration:0); r.arrive()
                if missing == "visible" { r.state.visible = false }
                if missing == "image" { r.state.displayed?.hasImage = false }
                r.send(.listingFailed)
                check(!r.effects.contains(.rememberForResume(a)), "each pixel prerequisite is required: \(missing)")
            }
        }
        sequence("R5c display loss preserves indefinite visibility intent for resume") { r in
            r = Run(duration:0); r.arrive()
            r.send(.displaysChanged([],main:nil,custom:nil))
            check(r.state.visible && r.state.displayed?.hasImage == true && r.state.rendered == nil, "display loss keeps visibility intent and pixels")
            r.send(.listingFailed)
            check(r.effects.contains(.rememberForResume(a)) && r.effects.contains(.retire(a)), "unrendered visible item remembers before base retirement")
        }
        sequence("R6 controller resume clearing and guarded fresh arrival source contract") { _ in
            let root=[URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent(),URL(fileURLWithPath:FileManager.default.currentDirectoryPath)].first { FileManager.default.fileExists(atPath:$0.appendingPathComponent("Sources/App/ScreenshotTrayController.swift").path) } ?? URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            let source=try! String(contentsOf:root.appendingPathComponent("Sources/App/ScreenshotTrayController.swift"),encoding:.utf8)
            func section(_ start:String, _ end:String) -> String {
                let tail=source.components(separatedBy:start)
                check(tail.count == 2, "unique source anchor: \(start)")
                return tail[1].components(separatedBy:end)[0]
            }
            let send=section("private func send(", "events.append")
            check(send.contains("case .arrival, .dismiss, .showLatest, .moveRequested, .folderChanged, .watchingDisabled:\n            resume=nil; resumeListingSeen=false"), "clear before reducing every forgetting action")
            check(send.contains("if !enabled || machine.duration != max(0,duration) { resume=nil; resumeListingSeen=false }"), "disable and duration edits clear before reduction")
            check(section("func stop()", "send(.folderChanged)").contains("resume=nil; resumeListingSeen=false"), "stop clears before watcher replacement")
            check(section("func showLatest()", "validateItems()").contains("resume=nil; resumeListingSeen=false"), "Show latest clears before validation")
            check(section("private func arrived(", "guard Settings").contains("resume=nil; resumeListingSeen=false"), "new arrival clears before admission")
            check(section("private func perform(", "guard machine.enabled").contains("if action == \"dismiss\" || action == \"trash\" { resume=nil; resumeListingSeen=false }"), "explicit Dismiss and Trash clear before acting")
            check(section("private func settingsChanged()", "if lastCorner").contains("machine.duration != TimeInterval(Settings.screenshotTrayDurationSeconds) { resume=nil; resumeListingSeen=false }"), "settings clear before other effects")
            let listing=section("w.onListing=", "watcher=w")
            let guardEnd=listing.range(of:"reportedFolder == self.activeFolder else { return }")!.upperBound
            let take=listing.range(of:"if self.tryResume() { return }")!
            check(guardEnd < take.lowerBound && listing[..<take.lowerBound].contains("if ok {"), "resume only after base guards and successful listing")
            let recovery=section("    private func tryResume() -> Bool {", "    private func settingsChanged()")
            let checks=recovery.components(separatedBy:"let item=LiveItem")[0]
            check(checks.contains("machine.holds.isEmpty, machine.move == nil, let retained=resume") && checks.contains("resume=nil; resumeListingSeen=false") && checks.contains("Settings.screenshotTrayDurationSeconds == 0,") && checks.contains("retained.image != nil,") && checks.contains("retained.url.deletingLastPathComponent().standardizedFileURL == activeFolder?.standardizedFileURL,") && checks.contains("valid(retained)"), "take and check holds, Move, duration, pixels, folder and identity before arrival")
            check(recovery.contains("id:UUID(),url:retained.url,identity:retained.identity,image:retained.image,isRecording:retained.isRecording") && recovery.contains("items[item.id]=item") && recovery.contains("send(.arrival(.init(id:item.id,screen:screenUnderPointer().map { screenID($0) })))"), "fresh item uses retained payload and normal arrival screen")
            check(!recovery.contains("watermark") && recovery.components(separatedBy:"valid(").count == 2, "no watermark admission and exactly one recovery identity check")
            check(source.contains("case let .rememberForResume(id): resume=items[id]; resumeListingSeen=false") && source.contains("case let .log(message): Log.write(message)"), "copy before removal and route reducer logs")
            // Compile production listing/tick callbacks, recovery, forgetting and validation
            // with counted file-identity/Trash adapters. Do not truncate before validation:
            // that tail caused the duplicate read in the original R6 blind spot.
            let callback=section("w.onListing=", "\n        watcher=w")
            let tick=section("w.onTick=", "        w.onListing=")
            check(listing.contains("if self.resume != nil { self.resumeListingSeen=true }\n                if self.tryResume()"), "successful listing records pending recovery before trying it")
            check(tick.contains("if self.resumeListingSeen, self.tryResume() { return }") && !tick.contains("lastListingReadable"), "tick uses retained successful listing evidence")
            let forgetting=send.components(separatedBy:"        switch action {")[1]
            let captured=section("        if action == \"dismiss\" || action == \"trash\"", "        guard valid(item)")
            let validation=section("    private func validateItems() {", "    private func retireCurrent()")
            check(source.contains("private var recoveredIDs = Set<UUID>()") && source.contains("recoveredIDs.remove(id)") && recovery.contains("recoveredIDs.insert(item.id)"), "R35 recovery membership inserted and pruned on retirement")
            check(!source.contains("recoveredOrigin") && !source.contains("resumeOrigin") && !source.contains("let origin ="), "R35 no origin chain or drag-time capture")
            let cleanup=section("            do { try FileManager.default.trashItem(at:facts.target.url", "\n        }\n    }\n    private func scheduleRemoval")
            let fixture = """
            import Foundation
            typealias Machine = ScreenshotTrayStateMachine
            enum ScreenshotTrayModel {
                struct Watermark {}
                struct CustomLocations { var lastDisplay: UUID?; var displays: [UUID:Int] = [:] }
            }
            enum Settings { static var screenshotTrayEnabled = true; static var screenshotTrayDurationSeconds = 0 }
            enum ScreenshotFolder { static var lastListingReadable: Bool? }
            enum Log { static func write(_ message: String) {} }
            final class FileManager {
                static let `default` = FileManager()
                var trashes = 0
                func trashItem(at: URL, resultingItemURL: UnsafeMutablePointer<NSURL?>?) throws { trashes += 1 }
            }
            struct LiveItem {
                let id: UUID; let url: URL; let identity: Int; let image: Int?; let isRecording: Bool
            }
            final class Harness {
                var machine = Machine.State(), items: [UUID:LiveItem] = [:], resume: LiveItem?
                var recoveredIDs = Set<UUID>()
                var resumeListingSeen = false
                var current: LiveItem? { machine.displayed.flatMap { items[$0.id] } }
                var generation = UUID(), activeFolder: URL? = URL(fileURLWithPath:"/fixture",isDirectory:true)
                var onFolderStatus: ((Bool)->Void)?, reads = 0, identityValid = true
                var listing: ((URL,Bool)->Void)!, tick: (()->Void)!
                init() {
                    machine.duration = 0; machine.screens = [1]; machine.main = 1
                    let token = generation
                    tick=
            """ + tick + """
                    listing=
            """ + callback + """

                }
                func send(_ action: Machine.Action) {
                    switch action {
            """ + forgetting + """
                    let (next,effects) = Machine.reduce(machine,.init(action:action,now:0))
                    machine = next
                    for effect in effects {
                        switch effect {
                        case let .rememberForResume(id): resume = items[id]; resumeListingSeen=false
                        case let .retire(id): items[id] = nil; recoveredIDs.remove(id)
                        default: break
                        }
                    }
                }
                func sync() {}
                func tryResume() -> Bool {
            """ + recovery + """
                func capturedAction(_ action:String, item:LiveItem) {
                    if action == "dismiss" || action == "trash"
            """ + captured + """
                }
                func valid(_ item: LiveItem) -> Bool { reads += 1; return identityValid }
                func screenUnderPointer() -> UInt32? { 1 }
                func screenID(_ screen: UInt32) -> UInt32 { screen }
                func retireCurrent() { send(.dismiss) }
                func validateItems() {
            """ + validation + """
                func cleanupTrash(id:UUID, url:URL, identity:Int = 1) {
                    armCleanup(id:id,url:url,identity:identity)()
                }
                func armCleanup(id:UUID, url:URL, identity:Int = 1) -> () -> Void {
                    return {
                    let facts = (target: (url:url, id:id, identity:identity), copy:0)
                    do { try FileManager.default.trashItem(at:facts.target.url
            """ + cleanup + """

                    }
                }
                func arrive(image: Int? = 1) {
                    let item = LiveItem(id:UUID(),url:activeFolder!.appendingPathComponent("a.png"),identity:1,image:image,isRecording:false)
                    items[item.id] = item; send(.arrival(.init(id:item.id,screen:1)))
                }
                func recover() { listing(activeFolder!,true) }
            }
            let h = Harness()
            h.arrive(); let old = h.current!.id
            h.listing(h.activeFolder!,false)
            precondition(h.current == nil && h.resume?.id == old)
            h.recover()
            precondition(h.reads == 1 && h.current!.id != old && h.machine.rendered == h.current!.id, "R6 counts through callback end")
            h.recover(); precondition(h.reads == 2, "R6 ordinary listing still validates")
            h.listing(h.activeFolder!,false); h.identityValid = false; h.recover()
            precondition(h.resume == nil && h.current == nil && h.reads == 3, "R6 invalid identity consumed once")
            h.identityValid = true; h.arrive(image:nil); h.listing(h.activeFolder!,false); h.recover()
            precondition(h.current == nil && h.resume == nil && h.reads == 3, "R6 nil image cannot re-show")
            h.arrive(); h.send(.holdBegan(.menu)); h.listing(h.activeFolder!,false)
            let held = h.resume!.id
            h.recover(); precondition(h.resume?.id == held && h.current == nil && h.machine.pending == nil, "R6 hold preserves slot without queuing")
            h.listing(h.activeFolder!,false)
            precondition(ScreenshotFolder.lastListingReadable == false && h.resumeListingSeen && h.reads == 3, "R6 second failure preserves successful listing evidence during hold")
            h.send(.holdEnded(.menu)); h.tick()
            precondition(h.current != nil && h.current!.id != held && h.resume == nil && !h.resumeListingSeen && h.reads == 4, "R6 failure-success-failure hold restores fresh ID on first tick with one identity read")
            h.listing(h.activeFolder!,false); h.send(.moveRequested(.settings(1)))
            precondition(h.machine.move != nil && h.resume == nil, "R6 Move starts through production forgetting logic")
            h.recover(); h.tick()
            precondition(h.resume == nil && h.current == nil && h.machine.pending == nil && h.reads == 4, "R6 Move listings and ticks do not read or arrive")
            h.send(.moveCancelled(restore:true)); h.send(.moveEnded); h.recover(); h.tick()
            precondition(h.current == nil && h.machine.pending == nil && h.resume == nil && h.reads == 4, "R6 after Move no reads or arrival")
            h.arrive(); let cleanupID = h.current!.id, cleanupURL = h.current!.url
            h.listing(h.activeFolder!,false)
            precondition(h.current == nil && h.resume != nil)
            h.cleanupTrash(id:cleanupID,url:cleanupURL)
            precondition(FileManager.default.trashes == 1 && h.resume == nil && h.current == nil, "R6 delayed cleanup Trash clears retired slot")
            h.recover(); h.tick(); precondition(h.current == nil && h.reads == 4, "R6 Put Back cannot resume cleanup Trash")
            h.arrive(); let beforeRecovery = h.current!
            h.listing(h.activeFolder!,false); h.recover()
            precondition(h.current!.id != beforeRecovery.id && h.reads == 5)
            h.cleanupTrash(id:beforeRecovery.id,url:beforeRecovery.url)
            precondition(h.current == nil && h.resume == nil, "R6 delayed cleanup retires fresh ID of same file")
            h.recover(); h.tick()
            precondition(h.current == nil && h.reads == 5, "R6 Put Back cannot retain recovered cleanup target")
            // Each staged setup also checks an ordinary same-file replacement.
            for setup in 0..<4 {
                for ordinaryArrival in [false, true] {
                    let staged = Harness()
                    staged.arrive(); let a = staged.current!
                    var target = a
                    if setup == 1 || setup == 2 {
                        staged.listing(staged.activeFolder!,false); staged.recover()
                        target = staged.current! // B, recovered from A
                        precondition(staged.recoveredIDs.contains(target.id))
                    }
                    // Stage external copy drag facts independently of live tile lifetime.
                    let dragTarget = target
                    var fire: (() -> Void)?
                    if setup != 2 {
                        fire = staged.armCleanup(id:dragTarget.id,url:dragTarget.url,identity:dragTarget.identity)
                    }
                    staged.listing(staged.activeFolder!,false)
                    precondition(!staged.recoveredIDs.contains(target.id), "R35 retirement prunes membership")
                    if setup == 2 {
                        // B retired mid-drag; successful drop arms only after retirement.
                        precondition(staged.current == nil && staged.resume?.id == target.id)
                        fire = staged.armCleanup(id:dragTarget.id,url:dragTarget.url,identity:dragTarget.identity)
                    }
                    staged.recover()
                    if setup == 3 {
                        staged.listing(staged.activeFolder!,false); staged.recover()
                    }
                    let last = staged.current!
                    precondition(last.id != target.id && staged.recoveredIDs.contains(last.id), "R35 fresh recovery membership")
                    if ordinaryArrival { staged.arrive() }
                    let replacement = staged.current!.id
                    let trashes = FileManager.default.trashes
                    fire!()
                    precondition(FileManager.default.trashes == trashes + 1, "R35 cleanup trashes in every staged setup")
                    if ordinaryArrival {
                        precondition(staged.current?.id == replacement && staged.machine.visible && !staged.recoveredIDs.contains(replacement), "R35 ordinary same-file arrival survives every setup")
                    } else {
                        precondition(staged.current == nil && staged.resume == nil && !staged.resumeListingSeen && staged.recoveredIDs.isEmpty, "R35 cleanup retires last recovery in every setup")
                    }
                }
            }
            for action in ["dismiss", "trash"] {
                h.arrive(); let captured = h.current!
                h.send(.holdBegan(.menu)); h.listing(h.activeFolder!,false); h.recover()
                h.listing(h.activeFolder!,false)
                precondition(h.resumeListingSeen && h.reads == 5, "R6 captured action follows failure-success-failure without reads")
                h.capturedAction(action,item:captured)
                h.send(.holdEnded(.menu)); h.tick(); h.recover()
                precondition(h.current == nil && h.machine.pending == nil && h.resume == nil && !h.resumeListingSeen && h.reads == 5, "R6 captured Dismiss or Trash cancels held recovery without reads or arrival")
            }
            h.arrive(); h.send(.displaysChanged([],main:nil,custom:nil))
            h.listing(h.activeFolder!,false); h.recover()
            precondition(h.current != nil && h.resume == nil && h.reads == 6 && h.machine.rendered == nil)
            h.send(.displaysChanged([1],main:1,custom:nil))
            precondition(h.machine.rendered == h.current!.id, "R6 display reconnection renders recovered item")
            print("PASS R6 full listing callback identity counts, holds, Move, pixels and delayed cleanup Trash")
            """
            let scratch=FileManager.default.temporaryDirectory.appendingPathComponent("tray-resume-\(UUID())")
            try! FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:scratch) }
            let main=scratch.appendingPathComponent("main.swift"), executable=scratch.appendingPathComponent("resume-check")
            try! fixture.write(to:main,atomically:true,encoding:.utf8)
            let compiler=Process()
            compiler.executableURL=URL(fileURLWithPath:ProcessInfo.processInfo.environment["SWIFTC"] ?? (["/home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc","/usr/bin/swiftc"].first { FileManager.default.isExecutableFile(atPath:$0) } ?? "/usr/bin/swiftc"))
            compiler.arguments=[root.appendingPathComponent("Sources/App/ScreenshotTrayStateMachine.swift").path,main.path,"-o",executable.path]
            try! compiler.run(); compiler.waitUntilExit()
            check(compiler.terminationStatus == 0, "R6 production callback fixture compiles")
            let run=Process(); run.executableURL=executable
            try! run.run(); run.waitUntilExit()
            check(run.terminationStatus == 0, "R6 production callback and cleanup pass")
        }
        sequence("WIGGLE1 click, drag, release, cancel held") { r in
            r.arrive(); r.send(.moveRequested(.thumbnail))
            check(r.effects.filter { $0 == .startWiggle }.count == 1, "entry starts once")
            r.send(.moveReady)
            check(!r.effects.contains(.startWiggle) && !r.effects.contains(.stopWiggle), "ready keeps wiggle")
            for action in [M.Action.hoverExited,.hoverEntered,.holdBegan(.press),.holdEnded(.press),.holdBegan(.press),.moveDragged,.moveDragged] {
                r.send(action); check(!r.effects.contains(.stopWiggle) && !r.effects.contains(.startWiggle), "click and drag keep wiggle")
            }
            r.send(.moveDropped(ok:true))
            check(r.effects.filter { $0 == .stopWiggle }.count == 1 && r.effects.contains(.endMove), "release ends once")
            r.send(.moveEnded); check(!r.effects.contains(.stopWiggle), "completion does not stop twice")
            r = Run(); r.move(); r.send(.holdBegan(.press)); r.send(.moveCancelled(restore:true))
            check(r.effects.filter { $0 == .stopWiggle }.count == 1 && r.effects.contains(.endMove), "held cancel stops once")
            r.send(.moveCancelled(restore:true)); check(!r.effects.contains(.stopWiggle), "cancel idempotent")
        }
        sequence("M67 recovery followed by middle press preserves expiry") { r in
            r = Run(duration:10); r.arrive(); r.enlarge()
            r.send(.displaysChanged([1], main:1, custom:nil), at:4)
            let lifetime = r.state.lifetime, hover = r.state.hoverSerial
            check(lifetime == .running(token:r.state.expirySerial,deadline:14), "recovery deadline is 14")
            r.send(.holdBegan(.otherButton(2)), at:6); r.send(.holdEnded(.otherButton(2)), at:7)
            check(!r.state.enlarged && r.state.hoverSerial > hover && r.state.lifetime == lifetime, "middle press cannot manufacture entry"); r.send(.expiryFired(r.state.expirySerial), at:14)
            check(!r.state.visible, "recovered item expires at 14")
        }
        sequence("M66 press cancels armed callback for every button") { r in
            for hold in [M.Hold.press, .otherButton(1), .otherButton(2), .otherButton(3), .closeButton, .menu] {
                r = Run(duration:10); r.arrive()
                r.send(.hoverEntered, at:9.80); let hover = r.state.hoverSerial; r.send(.holdBegan(hold), at:9.81); r.send(.holdEnded(hold), at:9.90); r.send(.hoverElapsed(hover), at:9.95)
            check(!r.state.enlarged && r.state.hoverSerial > hover, "press invalidates original callback")
            }
        }
        sequence("M67c held entry ignored; fresh reentry waits 150ms") { r in
            r.arrive(); r.send(.holdBegan(.press), at:1)
            let hover = r.state.hoverSerial
            r.send(.hoverEntered, at:2); check(r.state.hoverSerial == hover && r.effects.isEmpty, "held entry ignored"); r.send(.holdEnded(.press), at:3); r.send(.hoverElapsed(hover), at:3.15)
            check(!r.state.enlarged, "stationary release cannot enlarge"); r.send(.hoverExited, at:4); r.send(.hoverEntered, at:5)
            check(!r.state.enlarged && r.effects.contains(.resumeHover(r.state.hoverSerial,0.15)), "fresh entry arms 150ms delay"); r.send(.hoverElapsed(r.state.hoverSerial), at:5.15)
            check(r.state.enlarged, "fresh entry enlarges after delay")
        }
        sequence("S64 held entry callback preserves recovery shrink") { r in
            r = Run(duration:10); r.arrive(); r.enlarge()
            r.send(.hoverEntered, at:3); let hover = r.state.hoverSerial; r.send(.holdBegan(.press), at:3.01); r.send(.displaysChanged([1], main:1, custom:nil), at:3.02); r.send(.hoverElapsed(hover), at:3.15)
            check(r.state.deferredShrink, "entry callback retains forced shrink"); r.send(.holdEnded(.press), at:4)
            check(!r.state.enlarged && !r.state.deferredShrink && r.state.lifetime == .running(token:r.state.expirySerial,deadline:14), "release shrinks and starts one duration")
        }
        sequence("M68 pre-recovery held entry cannot undo shrink") { r in
            r = Run(duration:30); r.arrive(); r.enlarge(); let stale = r.state.hoverSerial
            r.send(.holdBegan(.otherButton(2)), at:2); r.send(.hoverExited, at:3); r.send(.hoverEntered, at:5); r.send(.displaysChanged([1],main:1,custom:nil), at:6); r.send(.holdEnded(.otherButton(2)), at:8)
            check(!r.effects.contains(.resumeHover(r.state.hoverSerial,0.15)), "release schedules no old entry"); r.send(.hoverElapsed(stale), at:8.15)
            check(!r.state.enlarged && r.state.lifetime == .running(token:r.state.expirySerial,deadline:38), "recovery deadline survives stationary release"); r.send(.expiryFired(r.state.expirySerial), at:38)
            check(!r.state.visible, "expires at 38")
        }
        sequence("M69 invalid pending arrival preserves survivor deadline") { r in
            r = Run(duration:30); r.arrive(); r.enlarge(); let stale = r.state.hoverSerial
            r.send(.displaysChanged([1],main:1,custom:nil), at:3); r.send(.holdBegan(.otherButton(2)), at:4); r.now = 5; r.arrive(b); r.send(.validity(b,false), at:6); r.send(.holdEnded(.otherButton(2)), at:8)
            check(r.state.displayed?.id == a && r.state.pending == nil, "invalid B discarded"); r.send(.hoverElapsed(stale), at:8.15)
            check(!r.state.enlarged && r.state.lifetime == .running(token:r.state.expirySerial,deadline:33), "A keeps recovery deadline"); r.send(.expiryFired(r.state.expirySerial), at:33)
            check(!r.state.visible, "expires at 33")
        }
        sequence("S65 invalid explicit latest cancels outstanding reload") { r in
            r.arrive(); r.send(.expiryFired(r.state.expirySerial),at:5); r.send(.showLatest); let token = r.state.reloadSerial; r.send(.validity(a,false)); r.send(.showLatest)
            check(r.state.displayed == nil && r.state.reloading == nil, "invalid explicit request retires token and item"); r.send(.reloadCompleted(a,token,valid:true))
            check(!r.state.visible && r.state.displayed == nil, "restored file cannot revive superseded reload")
        }
        sequence("M1 watcher-off placement") { r in
            r.send(.settingsChanged(enabled:false,duration:5,hover:true)); r.move(.settings(2))
            check(r.state.move?.origin == .settings(2), "disabled placement remains available")
        }
        sequence("M2 Settings origin versus thumbnail") { r in
            r.arrive(); r.move(.settings(2)); check(r.state.move?.origin == .settings(2), "Settings screen input retained")
            r.finish(); r.move(); check(r.state.move?.origin == .thumbnail, "thumbnail lane distinct")
        }
        sequence("M3 preserve moving image") { r in
            r.arrive(); r.move(); check(r.state.displayed?.id == a && r.state.rendered == a, "real image survives move entry")
        }
        sequence("M4 full-display ownership") { _ in
            let displays: [ScreenshotTrayModel.Display] = [.init(identity:a,visible:.init(x:0,y:100,width:1000,height:700),frame:.init(x:0,y:0,width:1000,height:800),isMain:true)]
            check(ScreenshotTrayModel.dropDisplay(rest:.init(x:10,y:8,width:72,height:36),pointer:.init(x:0,y:0,width:0,height:0),displays:displays) == 0, "Dock band belongs to full display")
        }
        sequence("M5 Custom hover display") { r in
            r.arrive(); r.send(.displaysChanged([1,2],main:1,custom:2)); r.enlarge()
            check(r.effects.contains(.present(a,2)), "hover uses resolved pinned screen")
        }
        sequence("M6 failure status and topology") { r in
            r.arrive(); r.move(); r.send(.moveDropped(ok:false)); check(r.effects.contains(.postStatus("Couldn't remember that spot.")), "failure emitted")
            r.send(.moveEnded); r.send(.displaysChanged([1],main:1,custom:1))
            check(r.state.presentationScreen == 1, "fallback still resolves after failure")
        }
        sequence("M7 settings navigation action leaves lifetime") { r in
            r.arrive(); let before=r.state.lifetime
            r.send(.holdBegan(.menu)); r.send(.holdEnded(.menu))
            check(r.state.lifetime == before, "settings navigation does not renew lifetime; AppDelegate scroll is named shell fix")
        }
        sequence("M8 held presentation ownership") { r in
            r.arrive(); r.send(.displaysChanged([1,2],main:1,custom:2)); r.send(.holdBegan(.menu))
            r.send(.displaysChanged([2],main:2,custom:2)); check(!r.effects.contains(.hideTile), "unplug arrival leaves pinned panel")
            r.send(.displaysChanged([1],main:1,custom:1)); check(r.effects.contains(.hideTile), "unplug presentation hides orphan")
        }
        sequence("M9 expired corner fallback remains after reconnect") { r in
            r.arrive(screen:2); r.send(.expiryFired(r.state.expirySerial),at:6)
            r.send(.displaysChanged([1],main:1,custom:nil)); r.send(.displaysChanged([1,2],main:1,custom:nil))
            r.send(.showLatest); check(r.state.displayed?.screen == 1, "hidden fallback authority retained")
        }
        sequence("M10 forced shrink restarts paused lifetime at Move exit") { r in
            r.arrive(); r.enlarge(); r.move(); r.now=6; r.finish()
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:11), "paused lifetime starts at exit t=6")
        }
        sequence("M11 enlarged orphan recovers after menu") { r in
            r.arrive(screen:2); r.enlarge(); r.send(.holdBegan(.menu)); r.send(.displaysChanged([1],main:1,custom:nil)); r.send(.holdEnded(.menu))
            check(!r.state.enlarged && r.effects.contains(.present(a,1)), "forced shrink presents hidden item")
        }
        sequence("M12 outside other-button cancellation") { r in
            r.move(.settings(1)); r.finish(); check(r.state.move == nil && r.ends == 1,"outside callback ends once")
            r.finish(); check(r.ends == 1, "duplicate outside event inert")
        }
        sequence("M13 press release armed click") { r in
            r.arrive(); r.move(); r.send(.holdBegan(.press)); r.send(.holdEnded(.press))
            check(r.state.move?.phase == .armed && r.state.holds.isEmpty,"click remains armed; shell refreshes hand cursor")
        }
        sequence("M14 outside cancellation requires leave before hover entry") { r in
            r.arrive(); r.move(); r.finish(); r.enlarge(); check(!r.state.enlarged,"entry alone stays suppressed")
            r.send(.hoverExited); r.enlarge(); check(r.state.enlarged,"leave and reentry enlarges")
        }
        sequence("M15 deleted moving file becomes neutral") { r in
            r.arrive(); r.move(); r.send(.validity(a,false)); check(r.effects.contains(.showTile),"missing moving image neutralized")
            r.finish(); check(r.state.displayed == nil,"invalid item retired on exit")
        }
        sequence("M16 exit stops wiggle") { r in
            r.move(); r.send(.hoverExited); check(!r.effects.contains(.stopWiggle),"addendum 4: pointer exit keeps animation")
            r.send(.moveCancelled(restore:true)); check(r.effects.contains(.stopWiggle),"session exit cancels animation"); r.send(.moveEnded)
        }
        sequence("M17 close-button tracking freeze") { r in
            r.arrive(screen:2); r.send(.holdBegan(.closeButton)); r.send(.displaysChanged([1],main:1,custom:nil))
            check(r.state.deferredLayout && !r.effects.contains(.present(a,1)),"close tracking holds layout")
            r.send(.holdEnded(.closeButton)); check(r.effects.contains(.present(a,1)),"tracking release flushes")
        }
        sequence("M18 move pending zero-screen reconnect") { r in
            r.state.duration=0; r.arrive(); r.move(); r.arrive(b); r.send(.displaysChanged([],main:nil,custom:nil)); r.send(.moveEnded)
            check(r.state.displayed?.id == b && r.state.visible && r.state.rendered == nil,"pending visibility intent retained")
            r.send(.displaysChanged([1],main:1,custom:nil)); check(r.state.rendered == b,"reconnect presents newest")
        }
        sequence("M19 deadline elapsed at move exit") { r in
            r.arrive(); r.move(); r.now=5; r.finish(); check(!r.state.visible && r.state.lifetime == .none,"exit expires boundary deadline")
        }
        sequence("M20 hover and latest cannot bypass hold") { r in
            r.arrive(); r.send(.hoverEntered); r.send(.holdBegan(.press)); r.send(.displaysChanged([1,2],main:1,custom:2))
            r.send(.hoverElapsed(r.state.hoverSerial)); r.send(.showLatest)
            check(r.state.deferredLatest && !r.state.enlarged,"latest deferred, held hover ignored")
            r.send(.holdEnded(.press)); check(r.state.rendered == a && r.state.presentationScreen == 2,"release resolves latest layout")
        }
        sequence("M21 disable never restores deferred latest") { r in
            r.arrive(); r.move(); r.send(.showLatest); r.send(.settingsChanged(enabled:false,duration:5,hover:true)); r.send(.moveEnded)
            check(r.state.rendered == nil && !r.state.deferredLatest && r.state.displayed == nil,"disable retires without restore")
        }
        sequence("M22 enlarged last-screen removal consumes lifetime") { r in
            r.arrive(); r.enlarge(); r.send(.displaysChanged([],main:nil,custom:nil)); let token=r.state.expirySerial
            r.send(.expiryFired(token),at:6); r.send(.displaysChanged([1],main:1,custom:nil))
            check(!r.state.visible && !r.state.enlarged,"reconnect does not resurrect expired preview")
        }
        sequence("M23 screenless arrival supersedes old item") { r in
            r.state.duration=0; r.arrive(); r.send(.displaysChanged([],main:nil,custom:nil)); r.arrive(b,screen:nil)
            r.send(.displaysChanged([1],main:1,custom:nil)); r.send(.showLatest)
            check(r.state.rendered == b,"latest admitted without a screen retained")
        }
        sequence("M24 menu pending lifetime begins when shown") { r in
            r.arrive(); r.send(.holdBegan(.menu)); r.arrive(b); r.now=8
            check(r.state.displayed?.id == a && r.state.pending?.id == b,"menu action target stays displayed")
            r.send(.holdEnded(.menu)); check(r.state.rendered == b,"release presents pending")
            if case let .running(_, deadline)=r.state.lifetime { check(deadline == 13,"pending receives full lifetime") } else { check(false,"pending deadline") }
        }
        sequence("M25 menu Move uses displayed A with pending B") { r in
            r.arrive(); r.send(.holdBegan(.menu)); r.arrive(b,screen:2); r.move()
            check(r.state.displayed?.id == a && r.state.pending?.id == b,"Move frame authority remains A")
            r.send(.validity(a,false)); check(r.effects.contains(.showTile),"A deletion neutralizes tile")
            r.send(.holdEnded(.menu)); r.finish(); check(r.state.rendered == b,"newest B on exit")
        }
        sequence("M26 every button preserves wiggle") { r in
            for hold in [M.Hold.menu,.otherButton(2),.press] { r = Run(); r.move(); r.send(.holdBegan(hold)); check(!r.effects.contains(.stopWiggle),"all buttons preserve wiggle"); r.send(.holdEnded(hold)) }
        }
        sequence("M27 entry activity and held other-button idle") { r in
            r.move(); let old=r.state.idleSerial; r.send(.hoverEntered,at:14.9)
            check(r.state.idleSerial > old,"entry resets idle"); r.send(.holdBegan(.otherButton(2)))
            r.send(.idleFired(r.state.idleSerial),at:31); check(r.state.move?.phase == .armed,"other button prevents timeout")
            r.send(.holdEnded(.otherButton(2))); r.send(.idleFired(r.state.idleSerial),at:47); check(r.state.move?.phase == .ending,"released idle ends")
        }
        sequence("M28 held callback and release do not enlarge") { r in
            r.arrive(); r.send(.hoverEntered); let hover = r.state.hoverSerial
            r.send(.holdBegan(.press)); r.send(.hoverElapsed(hover))
            check(r.effects.isEmpty, "held callback ignored"); r.send(.holdEnded(.press))
            check(!r.effects.contains(.resumeHover(r.state.hoverSerial,0.15)) && !r.state.enlarged, "release schedules no hover")
            r.send(.hoverExited); r.send(.hoverEntered)
            check(r.effects.contains(.resumeHover(r.state.hoverSerial,0.15)), "fresh entry waits")
            r.send(.hoverElapsed(r.state.hoverSerial)); check(r.state.enlarged, "fresh callback enlarges")
        }
        sequence("M29 fitted inverse small and large destinations") { _ in
            let size=ScreenshotTrayModel.Size(width:72,height:36)
            let small=ScreenshotTrayModel.Rect(x:0,y:0,width:36,height:100)
            let drop=ScreenshotTrayModel.Rect(x:0,y:32,width:72,height:36)
            let point=ScreenshotTrayModel.inverseDrop(rest:drop,visible:small,display:a)!
            let frame=ScreenshotTrayModel.customFrame(size:size,visible:small,point:point)
            check(abs(point.v - 32.0/82) < 1e-10 && abs(frame.y-32) < 1e-10 && frame.width == 36 && frame.height == 18,"72x36 onto 36x100 inverse uses fitted travel")
            let large=ScreenshotTrayModel.Rect(x:0,y:0,width:1000,height:800)
            let fromSmall=ScreenshotTrayModel.Rect(x:300,y:250,width:36,height:18)
            let largePoint=ScreenshotTrayModel.inverseDrop(rest:fromSmall,visible:large,display:a,intrinsicSize:size)!
            let restored=ScreenshotTrayModel.customFrame(size:size,visible:large,point:largePoint)
            check(abs(restored.x-300) < 1e-10 && abs(restored.y-250) < 1e-10 && restored.width == 72,"larger destination uses intrinsic rest size")
        }
        sequence("M30 unrelated settings while already disabled") { r in
            r.send(.settingsChanged(enabled:false,duration:5,hover:true)); r.move(.settings(1))
            r.send(.settingsChanged(enabled:false,duration:10,hover:false)); check(r.state.move?.phase == .armed,"false-to-false does not cancel neutral placement")
        }
        sequence("M31 repeated move lifecycle hint ownership") { r in
            for _ in 0..<3 { r.move(.settings(1)); r.finish() }
            check(r.starts == 3 && r.ends == 3,"one hint attach/detach per session")
            let visible=ScreenshotTrayModel.Rect(x:-1000,y:0,width:1000,height:800)
            for (x,y) in [(-984.0,16.0),(-72.0,780.0),(-1200.0,900.0),(50.0,-100.0)] {
                let hint=ScreenshotTrayModel.moveHintFrame(tray:.init(x:x,y:y,width:72,height:36),visible:visible)
                check(hint.x >= -1000 && hint.x+hint.width <= 0 && hint.y >= 0 && hint.y+hint.height <= 800,"hint clamped at each edge and beyond screen")
            }
            let tinyHint=ScreenshotTrayModel.moveHintFrame(tray:.init(x:0,y:0,width:72,height:36),visible:.init(x:0,y:0,width:36,height:18))
            check(tinyHint.width == 36 && tinyHint.height == 18 && tinyHint.x == 0 && tinyHint.y == 0,"hint fits tiny screen")
        }
        sequence("M32 watcher installed-folder authority") { _ in
            let a=URL(fileURLWithPath:"/A"), b=URL(fileURLWithPath:"/B")
            check(M.watcherTransition(installed:a,requested:b) == .replace,"A to B replaces")
            check(M.watcherTransition(installed:a,requested:a) == .unchanged,"A to A retains")
            check(M.watcherTransition(installed:nil,requested:a) == .install,"first install does not retire")
        }
        sequence("M33 Place cancels unfinished staging") { r in
            r.arrive(); r.send(.holdBegan(.fileGesture)); r.send(.moveRequested(.settings(1)))
            check(r.effects.contains(.invalidateWork) && r.state.move != nil,"staging is cancellable")
            r.finish(); r.send(.holdEnded(.fileGesture)); r.send(.holdBegan(.externalDrag)); r.send(.moveRequested(.thumbnail))
            check(r.state.move == nil,"external drag must finish")
        }
        sequence("M34 unchanged custom preference preserves enlargement") { r in
            r.arrive(); r.enlarge(); let locations=ScreenshotTrayModel.CustomLocations()
            if M.placementChanged(previous:locations,current:locations) { r.send(.placementChanged(custom:nil)) }
            r.send(.settingsChanged(enabled:true,duration:5,hover:true))
            check(r.state.enlarged && r.state.lifetime == .paused,"unrelated settings preserve hover")
            let id=UUID(); let changed=ScreenshotTrayModel.CustomLocations(displays:[id:.init(u:0.2,v:0.4)],lastDisplay:id)
            check(M.placementChanged(previous:locations,current:changed),"actual coordinates change detected")
        }
        sequence("M35 disable retires display") { r in
            r.arrive(); r.send(.settingsChanged(enabled:false,duration:5,hover:true))
            check(!r.state.visible && r.state.displayed == nil,"disable retires; delayed-click reset MAC-PENDING")
        }
        sequence("M36 menu without held button permits idle cancel") { r in
            r.move(); r.send(.holdBegan(.menu)); r.send(.idleFired(r.state.idleSerial,buttonsHeld:true),at:16)
            check(r.state.move?.phase == .armed,"physical button protects menu")
            r.send(.idleFired(r.state.idleSerial),at:32)
            check(r.state.move?.phase == .ending && r.effects.contains(.endMove),"open menu alone cannot prevent idle cancel")
        }
        sequence("M37 Move needs fresh mouse down") { _ in
            check(!M.acceptsMoveDrag(pressed:false),"entry reset ignores inherited drag")
            check(M.acceptsMoveDrag(pressed:true),"fresh down accepts drag")
        }
        sequence("M38 revised ordinary press and menu do not pause expiry") { r in
            r.arrive(); r.send(.holdBegan(.press))
            r.send(.expiryFired(r.state.expirySerial),at:5)
            check(!r.state.visible,"timely expiry hides while pressed")
            var menu=Run(); menu.arrive(); menu.send(.holdBegan(.menu))
            menu.send(.expiryFired(menu.state.expirySerial),at:5)
            check(!menu.state.visible,"base menu has no expiry guard")
            var drag=Run(); drag.arrive(); drag.send(.holdBegan(.press)); drag.send(.holdBegan(.externalDrag))
            drag.send(.expiryFired(drag.state.expirySerial),at:6)
            check(!drag.state.visible,"base expiry also hides during active external drag")
            drag.send(.holdEnded(.press)); drag.send(.holdEnded(.externalDrag))
            check(!drag.state.visible,"external drag release cannot revive expired preview")
            var move=Run(); move.arrive(); move.move(); move.send(.expiryFired(move.state.expirySerial),at:6)
            check(move.state.visible,"Move pauses expiry"); move.finish()
            check(!move.state.visible,"Move exit applies elapsed deadline")
            var enlarged=Run(); enlarged.arrive(); let token=enlarged.state.expirySerial; enlarged.enlarge()
            enlarged.send(.expiryFired(token),at:6)
            check(enlarged.state.visible && enlarged.state.enlarged,"enlargement pauses expiry")
        }
        sequence("M39 first watcher does not retire neutral placement") { r in
            r.send(.settingsChanged(enabled:false,duration:5,hover:false)); r.move(.settings(1))
            r.send(.settingsChanged(enabled:true,duration:5,hover:false))
            check(M.watcherTransition(installed:nil,requested:URL(fileURLWithPath:"/A")) == .install && r.state.move?.phase == .armed,"first watcher keeps placement")
            check(M.watcherTransition(installed:URL(fileURLWithPath:"/A"),requested:nil) == .retire,"disable retires installed folder")
        }
        sequence("M40 repeated unreadable listing retains placement") { r in
            r.move(.settings(1)); let folder=URL(fileURLWithPath:"/A")
            for _ in 0..<3 {
                check(M.watcherTransition(installed:folder,requested:folder) == .unchanged,"listing failure is not replacement")
            }
            check(r.state.move?.phase == .armed,"status-only failure keeps tile")
        }
        sequence("M41 first real path adoption preserves neutral placement") { r in
            r.move(.settings(1))
            let real=URL(fileURLWithPath:"/real"), alias=URL(fileURLWithPath:"/alias")
            check(M.watcherTransition(installed:nil,requested:alias) == .install,"install through alias")
            let adoption=M.watcherAdoption(previous:nil,resolved:real)
            check(adoption.folder == real && adoption.folder != alias && !adoption.retiring,"first adoption reports real path without retirement")
            check(M.watcherAdoption(previous:real,resolved:alias).retiring,"established folder replacement retires")
            check(r.state.move?.phase == .armed,"neutral placement survives adoption")
        }
        sequence("M42 disable resets watermark for next folder") { r in
            var watermark=ScreenshotTrayModel.Watermark(); var facts: [UUID:Int]=[:]
            check(watermark.admit(birth:Date(timeIntervalSince1970:200),name:"A"),"A admitted")
            M.resetWatcherEvidence(watermark:&watermark,dragFacts:&facts)
            check(watermark.birth == nil && watermark.name.isEmpty,"disabled session watermark cleared")
            check(watermark.admit(birth:Date(timeIntervalSince1970:100),name:"B"),"older qualifying B admitted in new session")
            r.send(.holdBegan(.press)); r.send(.holdBegan(.fileGesture)); r.send(.watchingDisabled)
            check(r.state.holds.isEmpty && !r.state.deferredLatest,"disable resets interaction authority")
            r.move(.settings(1)); r.send(.watchingDisabled)
            check(r.state.move?.phase == .armed,"repeated disabled sync preserves neutral placement")
        }
        sequence("M43 failed established listing retires capture but preserves tile") { r in
            r.arrive(); r.send(.listingFailed)
            check(r.state.displayed == nil && !r.state.visible,"ordinary capture retired even with no identity change")
            r.move(.settings(1)); r.send(.listingFailed); r.send(.listingFailed)
            check(r.state.move?.phase == .armed && r.state.displayed == nil,"neutral placement survives repeated failures")
            var moving=Run(); moving.arrive(); moving.move(); moving.send(.listingFailed)
            check(moving.state.displayed?.id == a && moving.state.displayed?.valid == false && moving.state.rendered == nil && moving.state.move?.phase == .armed,"moving real item becomes neutral")
        }
        sequence("M44 disable discards external drag cleanup evidence") { r in
            var watermark=ScreenshotTrayModel.Watermark(); var facts=[a:1]
            r.arrive(); r.send(.holdBegan(.externalDrag))
            M.resetWatcherEvidence(watermark:&watermark,dragFacts:&facts)
            r.send(.watchingDisabled)
            check(facts[a] == nil,"late drag completion has no evidence to arm cleanup")
            check(r.state.holds.isEmpty && r.state.displayed == nil,"disabled session retires drag interaction and item")
        }
        sequence("M45 failed listing retires displayed and held pending") { r in
            r.arrive(); r.send(.holdBegan(.menu)); r.arrive(b)
            r.send(.listingFailed)
            check(r.effects.contains(.retire(a)) && r.effects.contains(.retire(b)), "both ordinary identities retired")
            r.send(.validity(b,true)); r.send(.holdEnded(.menu))
            check(r.state.displayed == nil && r.state.pending == nil && !r.state.visible, "accessible retired B cannot promote on release")
            r.move(.settings(1)); r.send(.listingFailed)
            check(r.state.move?.phase == .armed, "neutral placement preserved")
        }
        sequence("M46 transient Move listing failure retains revalidation identities") { r in
            r.arrive(); let lifetime=r.state.lifetime
            r.move(); r.arrive(b); r.send(.listingFailed)
            check(r.state.displayed?.id == a && r.state.pending?.id == b && r.state.rendered == nil, "unverified identities retained behind neutral tile")
            check(r.state.lifetime == lifetime, "failure preserves A deadline")
            r.send(.validity(a,true)); r.send(.validity(b,true)); r.now=2; r.finish()
            check(r.state.displayed?.id == b && r.state.visible, "recovered listing permits newest B")
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:7), "B gets full lifetime")
            var restore=Run(); restore.arrive(); let saved=restore.state.lifetime
            restore.move(); restore.arrive(b); restore.send(.listingFailed)
            restore.send(.validity(a,true)); restore.send(.validity(b,false)); restore.finish()
            check(restore.state.displayed?.id == a && restore.state.lifetime == saved, "invalid B falls back to revalidated A with original deadline")
            var gone=Run(); gone.arrive(); gone.move(); gone.arrive(b); gone.send(.listingFailed)
            gone.send(.validity(a,false)); gone.send(.validity(b,false))
            check(gone.state.displayed?.id == a && gone.state.pending?.id == b, "failed opens retain unverified identities until exit")
            gone.finish()
            check(gone.state.displayed == nil && gone.state.pending == nil && !gone.state.visible, "missing identities retire on exit")
        }
        sequence("M48 transient failed open recovers before drop") { _ in
            for listingFailure in [false, true] {
                for failedID in [a, b] {
                    var r=Run(); r.arrive(); let lifetime=r.state.lifetime
                    r.move(); r.arrive(b)
                    if listingFailure { r.send(.listingFailed) }
                    for _ in 0..<3 {
                        r.send(.validity(failedID,false))
                        check(!r.effects.contains(.retire(failedID)), "repeated failed opens do not retire during Move")
                        check(r.state.displayed?.id == a && r.state.pending?.id == b && r.state.lifetime == lifetime, "Move retains identities and A deadline")
                    }
                    r.send(.validity(a,true)); r.send(.validity(b,true))
                    check(r.state.displayed?.valid == true && r.state.pending?.valid == true, "successful checks restore validity")
                    r.now=2; r.send(.moveDropped(ok:true)); r.send(.moveEnded)
                    check(r.state.displayed?.id == b && r.state.rendered == b, "recovered newest B promotes on drop")
                    check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:7), "recovered B receives full lifetime")
                }
            }
        }
        sequence("M48 failed open persists until drop") { _ in
            for listingFailure in [false, true] {
                for aValid in [false, true] {
                    var r=Run(); r.arrive(); let lifetime=r.state.lifetime
                    r.move(); r.arrive(b)
                    for _ in 0..<3 {
                        if listingFailure { r.send(.listingFailed) }
                        r.send(.validity(a,aValid)); r.send(.validity(b,false))
                    }
                    r.now=2; r.send(.moveDropped(ok:true)); r.send(.moveEnded)
                    check(r.effects.contains(.retire(b)), "unreadable B retired at exit")
                    check(r.state.pending == nil && r.state.displayed?.id == (aValid ? a : nil), "exit restores only valid A or removes tile")
                    if aValid { check(r.state.lifetime == lifetime, "surviving A keeps original deadline") }
                    else { check(r.state.rendered == nil && !r.state.visible, "neither valid removes tile") }
                }
            }
        }
        sequence("M48 identity really changed at drop") { r in
            // The shell's identity comparison yields false for a readable replacement,
            // just as for a failed open. Only matching the recorded identity is valid.
            r.arrive(); let lifetime=r.state.lifetime; r.move(); r.arrive(b)
            r.send(.validity(b,false)); r.send(.validity(b,false))
            check(r.state.pending?.id == b, "changed identity remains unverified during Move")
            r.send(.moveDropped(ok:true)); r.send(.validity(a,true)); r.send(.validity(b,false))
            r.send(.moveEnded)
            check(r.effects.contains(.retire(b)) && r.state.displayed?.id == a && r.state.lifetime == lifetime, "replacement cannot promote; original A resumes")
        }
        sequence("M49 reload success supersedes watcher failure") { r in
            r.arrive(); r.send(.expiryFired(r.state.expirySerial),at:6)
            r.send(.showLatest); let token=r.state.reloadSerial
            r.send(.validity(a,false)); r.send(.layoutRequested)
            check(r.state.displayed?.id == a, "outstanding reload retains identity")
            r.send(.reloadCompleted(a,token,valid:true))
            check(r.state.displayed?.valid == true && r.state.rendered == a, "fresh reload restores thumbnail and availability")
        }
        sequence("M50 fresh identity cannot replace failed decoded pixels") { r in
            r.arrive(); r.send(.expiryFired(r.state.expirySerial),at:6)
            r.send(.showLatest); let token=r.state.reloadSerial
            r.send(.validity(a,false)); r.send(.validity(a,true))
            r.send(.reloadCompleted(a,token,valid:true,hasImage:false))
            check(r.state.displayed == nil && r.state.rendered == nil, "base failed decode retires even with freshly verified identity")
            r.send(.showLatest)
            check(!r.effects.contains(.reload(a,r.state.reloadSerial)), "retired failed decode cannot reload stale metadata")
        }
        sequence("S8 failed identity withdraws idle and held panel") { _ in
            for hold: M.Hold? in [nil, .press, .menu] {
                var r=Run(duration:0); r.arrive()
                if let hold { r.send(.holdBegan(hold)) }
                r.send(.validity(a,false))
                check(r.state.rendered == nil && r.state.displayed?.valid != true && r.effects.contains(.hideTile), "failed identity hides panel and availability")
                r.send(.validity(a,true))
                if let hold { r.send(.holdEnded(hold)) }
                check(r.state.rendered == a && r.state.displayed?.valid == true, "later identity success restores presentation")
            }
        }
        sequence("S7 early expiry callback rearms remaining monotonic interval") { r in
            r.arrive(); let token=r.state.expirySerial
            r.send(.expiryFired(token),at:3)
            check(r.effects.contains(.startExpiry(token,2)) && r.state.visible,"early callback rearms")
            r.send(.expiryFired(token),at:5); check(!r.state.visible,"deadline expires")
        }
        sequence("S4 folder retirement suppresses pending restore") { r in
            r.arrive(); r.move(); r.arrive(b); r.send(.showLatest); r.send(.folderChanged); r.send(.moveEnded)
            check(r.state.pending == nil && r.state.displayed == nil && !r.state.deferredLatest,"folder exit never restores old folder")
        }
        sequence("reload token invalidated by move entry") { r in
            r.arrive(); r.send(.expiryFired(r.state.expirySerial),at:6); r.send(.showLatest); let token=r.state.reloadSerial
            r.move(.settings(1)); r.send(.reloadCompleted(a,token,valid:true)); check(r.state.displayed?.hasImage == false,"late reload cannot replace tile")
        }
        sequence("overlapping holds replay only after last release") { r in
            r.arrive(); r.send(.holdBegan(.press)); r.send(.holdBegan(.fileGesture)); r.arrive(b); r.send(.holdEnded(.press))
            check(r.state.displayed?.id == a,"staging handoff preserves freeze"); r.send(.holdEnded(.fileGesture)); check(r.state.rendered == b,"last release replays")
        }
        sequence("invalid newest pending never resurrects older pending") { r in
            r.arrive(); let lifetime=r.state.lifetime; r.move(); r.arrive(b)
            let newest=UUID(uuidString:"00000000-0000-0000-0000-000000000003")!
            r.arrive(newest); r.send(.validity(newest,false)); r.finish()
            check(r.state.displayed?.id == a && r.state.lifetime == lifetime,"invalid latest pending resumes displayed unchanged")
        }
        sequence("neither displayed nor pending survives") { r in
            r.arrive(); r.move(); r.arrive(b); r.send(.validity(a,false)); r.send(.validity(b,false)); r.finish()
            check(r.state.displayed == nil && r.state.pending == nil && r.state.rendered == nil,"neither survives: retire tile")
        }
        sequence("repeated topology never renews forced shrink") { r in
            r.arrive(); r.enlarge(); r.send(.displaysChanged([],main:nil,custom:nil)); let lifetime=r.state.lifetime
            r.send(.displaysChanged([],main:nil,custom:nil),at:1); r.send(.displaysChanged([1],main:1,custom:nil),at:2)
            check(r.state.lifetime == lifetime,"forced shrink starts once across reconnect")
        }
        sequence("pending replacement requires fresh hover entry") { r in
            r.arrive(); r.send(.hoverEntered); r.send(.holdBegan(.press)); r.arrive(b)
            r.send(.holdEnded(.press)); check(!r.effects.contains(.resumeHover(r.state.hoverSerial,0.15)) && !r.state.enlarged,"replacement release does not retry hover")
            r.send(.hoverExited); r.send(.hoverEntered); check(r.effects.contains(.resumeHover(r.state.hoverSerial,0.15)),"replacement fresh entry waits 150ms")
        }
        sequence("M51 exit geometry and adoption share one identity observation") { r in
            for first in [false, true] {
                r = Run(duration: 0); r.arrive(); r.move(); r.arrive(b, screen: 2)
                r.send(.moveCancelled(restore: true))
                var reads = 0
                let observations = M.observeValidity(r.state) { id in
                    guard id == b else { return true }
                    defer { reads += 1 }
                    return reads == 0 ? first : !first
                }
                r.send(.validity(a, observations[a]!)); r.send(.validity(b, observations[b]!))
                r.send(.moveEnded)
                let expected = first ? b : a
                check(r.state.rendered == expected,
                      "M51 conflicting later read cannot change frame or adopted item")
                check(r.effects.contains(.present(expected, first ? 2 : 1)), "M51 effect agrees with frame")
                check(reads == 1, "M51 conflicting second identity result is never read")
            }
        }
        sequence("M52 drop with deferred press release keeps stationary hover suppressed") { r in
            r.arrive(); r.enlarge(); r.move()
            r.send(.hoverEntered); check(!r.state.enlarged, "Move ignores hover entry")
            r.send(.holdBegan(.press)); r.send(.moveDropped(ok:true)); r.send(.moveEnded)
            check(r.state.rendered == nil, "deferred press blocks restoration")
            r.send(.holdEnded(.press)); r.enlarge()
            check(r.state.rendered == a && !r.state.enlarged && r.state.hoverSuppressed, "still pointer cannot enlarge restored drop")
            r.send(.hoverExited); r.enlarge(); check(r.state.enlarged, "leave/reenter restores hover")
        }
        sequence("M53/M58 paused entry, Esc t=2, held release t=10") { r in
            r.arrive(); r.enlarge(); r.move(.settings(1))
            check(r.state.lifetime == .paused && !r.state.enlarged, "entry shrinks without starting lifetime")
            r.send(.settingsChanged(enabled:true,duration:10,hover:true), at:1)
            r.send(.holdBegan(.press)); r.now=2; r.finish()
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:7), "Esc starts entry five seconds at t=2")
            r.send(.expiryFired(r.state.expirySerial), at:7)
            check(!r.state.visible, "expires while button remains held")
            r.send(.holdEnded(.press), at:10)
            check(!r.state.visible && r.state.lifetime == .none, "release starts no lifetime")
        }
        for (before, after) in [(0.0, 5.0), (5.0, 0.0), (5.0, 10.0)] {
            sequence("M54/M57 entry duration survives armed, dragging and held ending edits") { r in
                r = Run(duration:before); r.arrive(); r.move(.settings(1))
                let lifetime=r.state.lifetime
                for action in [M.Action.moveReady, .moveDragged] {
                    r.send(action); r.send(.settingsChanged(enabled:true,duration:after,hover:false), at:1)
                    check(r.state.lifetime == lifetime && r.state.displayed?.id == a, "edit leaves shown item unchanged")
                }
                r.send(.holdBegan(.press)); r.now=2; r.send(.moveDropped(ok:true)); r.send(.moveEnded)
                r.send(.settingsChanged(enabled:true,duration:after + 5,hover:false), at:3)
                r.send(.holdEnded(.press), at:4)
                check(r.state.lifetime == lifetime, "drop and held release preserve entry lifetime, including indefinite")
                r.arrive(b)
                check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:9 + after), "next presentation uses remembered duration")
            }
        }
        sequence("M58 original infinite entry, edit t=1, Esc t=2, release t=10") { r in
            r = Run(duration:0); r.arrive(); r.move(.settings(1))
            r.send(.settingsChanged(enabled:true,duration:5,hover:false), at:1)
            r.send(.holdBegan(.press)); r.now=2; r.finish()
            r.send(.holdEnded(.press), at:10)
            check(r.state.visible && r.state.lifetime == .none, "addendum 2 preserves infinite entry; edit cannot expire it")
        }
        sequence("M57 elapsed deadline without callback, invalid/valid pending") { r in
            for valid in [false, true] {
                r = Run(); r.arrive(); r.move(); r.arrive(b); r.send(.validity(b,valid))
                r.send(.settingsChanged(enabled:true,duration:10,hover:false), at:6)
                r.now=7; r.finish()
                if valid {
                    check(r.state.rendered == b && r.state.lifetime == .running(token:r.state.expirySerial,deadline:17), "new pending item gets remembered duration")
                } else { check(!r.state.visible && r.state.lifetime == .none, "invalid pending cannot extend elapsed item") }
            }
        }
        sequence("M59 expiry t=5, Esc t=6, edit t=7, release t=10") { r in
            r.arrive(); r.now=1; r.move(); r.send(.holdBegan(.press))
            r.send(.expiryFired(r.state.expirySerial), at:5)
            r.now=6; r.finish()
            check(!r.state.visible && r.state.lifetime == .none, "elapsed item expires at Esc despite hold")
            r.send(.settingsChanged(enabled:true,duration:10,hover:false), at:7)
            r.send(.holdEnded(.press), at:10)
            check(!r.state.visible && r.state.rendered == nil && r.state.lifetime == .none, "edit and release keep item gone")
        }
        sequence("M60 infinite item survives repeated Moves after preference edit") { r in
            r = Run(duration:0); r.arrive(); r.move()
            r.send(.settingsChanged(enabled:true,duration:5,hover:true), at:1)
            r.now=2; r.finish(); r.now=3; r.move(); r.now=4; r.finish()
            check(r.state.displayed?.id == a && r.state.visible && r.state.lifetime == .none, "second exit retains indefinite presented duration")
            r.send(.hoverExited); r.enlarge(); r.send(.hoverExited)
            r.send(.hoverElapsed(r.state.hoverSerial), at:5)
            check(r.state.lifetime == .none, "hover shrink also uses presented duration")
            r.send(.showLatest, at:6)
            check(r.state.displayed?.presentedDuration == 0 && r.state.lifetime == .none, "M62 visible Show latest retains the presented lifetime")
        }
        sequence("M60 finite item retains ten seconds; new arrival uses infinite") { r in
            r = Run(duration:10); r.arrive(); r.move()
            r.send(.settingsChanged(enabled:true,duration:0,hover:true), at:1)
            r.now=2; r.finish(); r.move(); r.now=3; r.finish()
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:10), "repeated exits preserve original deadline")
            r.send(.hoverExited); r.enlarge(); r.move(); r.now=4; r.finish()
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:14), "paused exit uses item's ten seconds")
            r.arrive(b)
            check(r.state.displayed?.presentedDuration == 0 && r.state.lifetime == .none, "new arrival receives infinite preference")
            r.move(); r.now=20; r.finish()
            check(r.state.visible && r.state.lifetime == .none, "new item's Move retains infinite duration")
        }
        sequence("M61a finite to infinite outside Move") { r in
            r = Run(duration:10); r.arrive()
            let stale = r.state.expirySerial
            r.send(.settingsChanged(enabled:true,duration:0,hover:true), at:2)
            check(r.effects.contains(.cancelExpiry) && r.state.displayed?.presentedDuration == 0, "edit cancels and updates carried duration")
            r.send(.expiryFired(stale), at:10); r.send(.expiryFired(stale), at:100)
            check(r.state.visible && r.state.lifetime == .none, "stale deadline cannot hide indefinite item")
        }
        sequence("M61b infinite to finite restarts full duration") { r in
            r = Run(duration:0); r.arrive()
            r.send(.settingsChanged(enabled:true,duration:5,hover:true), at:2)
            check(r.state.displayed?.presentedDuration == 5 && r.state.lifetime == .running(token:r.state.expirySerial,deadline:7), "base full duration begins at edit")
            r.send(.expiryFired(r.state.expirySerial), at:7)
            check(!r.state.visible, "expires at edit plus five")
        }
        sequence("M61c same duration is silent") { r in
            r = Run(duration:10); r.arrive()
            let before = r.state
            r.send(.settingsChanged(enabled:true,duration:10,hover:true), at:2)
            check(r.state == before && r.effects.isEmpty, "unrelated notification changes nothing")
        }
        sequence("M61d edit during Move and ending leaves item untouched") { r in
            r = Run(duration:10); r.arrive(); r.move()
            let item = r.state.displayed, lifetime = r.state.lifetime
            r.send(.settingsChanged(enabled:true,duration:0,hover:true), at:2)
            r.send(.holdBegan(.press)); r.send(.moveCancelled(restore:true), at:3)
            r.send(.settingsChanged(enabled:true,duration:5,hover:true), at:4)
            check(r.state.displayed == item && r.state.lifetime == lifetime, "armed and ending edits preserve item and deadline")
        }
        sequence("M61e edit after Move applies and carries into later Move") { r in
            r = Run(duration:10); r.arrive(); r.move(); r.now=1; r.finish()
            r.send(.settingsChanged(enabled:true,duration:5,hover:true), at:2)
            check(r.state.displayed?.presentedDuration == 5 && r.state.lifetime == .running(token:r.state.expirySerial,deadline:7), "post-Move edit restarts full five")
            r.send(.hoverExited); r.enlarge(); r.move(); r.now=3; r.finish()
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:8), "later paused Move uses edited carried duration")
        }
        sequence("M61 enlarged edit stays paused until shrink") { r in
            r = Run(duration:10); r.arrive(); r.enlarge()
            r.send(.settingsChanged(enabled:true,duration:5,hover:true), at:2)
            check(r.state.enlarged && r.state.lifetime == .paused && r.state.displayed?.presentedDuration == 5, "edit preserves enlargement pause")
            r.send(.hoverExited); r.send(.hoverElapsed(r.state.hoverSerial), at:3)
            check(r.state.lifetime == .running(token:r.state.expirySerial,deadline:8), "shrink starts edited full duration")
        }
        sequence("M62 ten-second capture t=0, Show latest t=8, expiry t=10") { r in
            r = Run(duration:10); r.arrive()
            let lifetime = r.state.lifetime, token = r.state.expirySerial
            r.send(.showLatest, at:8)
            check(r.state.lifetime == lifetime && !r.effects.contains(.cancelExpiry), "visible Show latest preserves t=10 deadline and token")
            for action in [M.Action.layoutRequested, .positionChanged(custom:nil), .placementChanged(custom:nil), .displaysChanged([1,2],main:1,custom:nil)] {
                r.send(action, at:9)
                check(r.state.lifetime == lifetime, "every visible relayout preserves deadline")
            }
            r.send(.expiryFired(token), at:10)
            check(!r.state.visible && r.state.displayed?.hasImage == false, "expires at t=10, not t=18")
            r.send(.showLatest, at:11); let reload = r.state.reloadSerial
            r.send(.reloadCompleted(a,reload,valid:true), at:12)
            check(r.state.visible && r.state.lifetime == .running(token:r.state.expirySerial,deadline:22), "hidden reload begins one full lifetime on presentation")
        }
        sequence("M63 hover off/on invalidates pre-toggle 150ms callback") { r in
            r = Run(duration:10); r.arrive(); r.send(.hoverEntered, at:1)
            let stale = r.state.hoverSerial, lifetime = r.state.lifetime
            check(r.effects.contains(.resumeHover(stale,0.15)), "entry arms 150ms callback")
            r.send(.settingsChanged(enabled:true,duration:10,hover:false), at:1.05)
            r.send(.settingsChanged(enabled:true,duration:10,hover:true), at:1.10)
            r.send(.hoverElapsed(stale), at:1.15)
            check(!r.state.enlarged && r.state.lifetime == lifetime && r.effects.isEmpty, "pre-toggle callback cannot enlarge or pause deadline")
            r.send(.hoverExited, at:2); let exit = r.state.hoverSerial
            check(r.effects.contains(.resumeHover(exit,0.2)), "exit arms 200ms callback")
            r.send(.hoverEntered, at:3); let fresh = r.state.hoverSerial
            r.send(.hoverElapsed(exit), at:3.01)
            check(!r.state.enlarged, "stale exit cannot affect fresh entry")
            r.send(.hoverElapsed(fresh), at:3.15)
            check(r.state.enlarged && r.state.lifetime == .paused, "fresh entry may enlarge")
        }
        for (name, hold) in [("M70", M.Hold.otherButton(2)), ("M70c", M.Hold.press)] {
            sequence("\(name) held exit shrinks at release and expires at t=13") { r in
                r.arrive(); r.enlarge()
                r.send(.holdBegan(hold), at:2)
                r.send(.hoverExited, at:4)
                check(!r.state.pointerInside && r.state.enlarged, "exit recorded without resizing held item")
                r.send(.holdEnded(hold), at:8)
                check(!r.state.enlarged && r.state.lifetime == .running(token:r.state.expirySerial,deadline:13), "release outside starts one five-second lifetime")
                let token = r.state.expirySerial
                r.send(.holdEnded(hold), at:9)
                check(r.state.expirySerial == token, "duplicate release cannot restart expiry")
                r.send(.expiryFired(token), at:13)
                check(!r.state.visible, "expires at thirteen")
            }
        }
        sequence("M70b held exit and return keeps enlargement paused") { r in
            r.arrive(); r.enlarge()
            r.send(.holdBegan(.otherButton(2)), at:2)
            r.send(.hoverExited, at:4)
            r.send(.hoverEntered, at:6)
            check(r.effects.isEmpty && r.state.pointerInside, "held reentry records location without arming hover")
            r.send(.holdEnded(.otherButton(2)), at:8)
            check(r.state.enlarged && r.state.lifetime == .paused, "release inside preserves enlargement")
            r.send(.hoverExited, at:9)
            r.send(.hoverElapsed(r.state.hoverSerial), at:9.2)
            check(!r.state.enlarged && r.state.lifetime == .running(token:r.state.expirySerial,deadline:14.2), "real exit resumes normal shrink")
        }
        sequence("BP1 arrival replacement invalidates expiry, hover and reload") { r in
            r.arrive(); let expiry = r.state.expirySerial
            r.send(.hoverEntered); let hover = r.state.hoverSerial
            r.arrive(b)
            let lifetime = r.state.lifetime
            r.send(.expiryFired(expiry), at:6); r.send(.hoverElapsed(hover))
            check(r.state.displayed?.id == b && r.state.visible && !r.state.enlarged && r.state.lifetime == lifetime, "old expiry/hover cannot mutate replacement")
            r.send(.expiryFired(r.state.expirySerial), at:6); r.send(.showLatest)
            let reload = r.state.reloadSerial
            r.send(.arrival(.init(id:a,screen:1)), at:7)
            r.send(.reloadCompleted(b,reload,valid:true), at:8)
            check(r.state.rendered == a && r.state.displayed?.presentedDuration == 5, "old reload cannot replace arrival")
        }
        sequence("BP2 dismissal and stop invalidate all item callbacks") { r in
            for action in [M.Action.dismiss, .folderChanged, .watchingDisabled, .listingFailed] {
                r = Run(); r.arrive(); r.send(.hoverEntered)
                let hover = r.state.hoverSerial, expiry = r.state.expirySerial
                r.send(.expiryFired(expiry), at:5); r.send(.showLatest)
                let reload = r.state.reloadSerial
                r.send(action, at:6)
                check(r.state.displayed == nil && r.state.reloading == nil && r.effects.contains(.cancelExpiry), "retirement cancels expiry and reload")
                check(r.state.hoverSerial != hover, "retirement invalidates hover")
                r.send(.expiryFired(expiry)); r.send(.hoverElapsed(hover)); r.send(.reloadCompleted(a,reload,valid:true))
                check(r.state.displayed == nil && !r.state.visible && r.effects.isEmpty, "callbacks after retirement are inert")
            }
        }
        sequence("BP3 enlarged position and Space relayout preserve paused lifetime") { r in
            r.arrive(); r.enlarge()
            for action in [M.Action.positionChanged(custom:2), .placementChanged(custom:1), .layoutRequested, .showLatest] {
                r.send(action, at:1)
                check(r.state.enlarged && r.state.lifetime == .paused, "ordinary relayout keeps base enlargement and pause")
            }
            r.send(.hoverExited, at:2); let hover = r.state.hoverSerial
            check(r.effects.contains(.resumeHover(hover,0.2)), "shrink waits 200ms")
            r.send(.hoverElapsed(hover), at:2.2)
            check(!r.state.enlarged && r.state.lifetime == .running(token:r.state.expirySerial,deadline:7.2), "shrink starts a full duration once")
            let lifetime = r.state.lifetime
            r.send(.hoverElapsed(hover), at:3)
            check(r.state.lifetime == lifetime, "replayed shrink never restarts expiry")
        }
        sequence("BP4 hover disable shrinks once; invalid latest retires") { r in
            r.arrive(); r.enlarge(); let stale = r.state.hoverSerial
            r.send(.settingsChanged(enabled:true,duration:5,hover:false), at:2)
            let lifetime = r.state.lifetime
            check(!r.state.enlarged && lifetime == .running(token:r.state.expirySerial,deadline:7), "hover off starts full duration from shrink")
            r.send(.hoverElapsed(stale), at:3)
            r.send(.settingsChanged(enabled:true,duration:5,hover:false), at:4)
            check(r.state.lifetime == lifetime, "repeated off notification never restarts expiry")
            r.send(.validity(a,false)); r.send(.showLatest)
            check(r.state.displayed == nil && r.state.reloading == nil && !r.state.visible, "invalid Show latest retires")
        }
        sequence("S9 unchanged valid ticks are silent; recovery presents once after holds") { r in
            r = Run(duration: 0); r.arrive()
            var presentations = 0
            for _ in 0..<10 {
                r.send(.validity(a, true))
                presentations += r.effects.filter { if case .present = $0 { return true }; return false }.count
                check(r.effects.isEmpty, "S9 unchanged valid tick has no effects")
            }
            check(presentations == 0, "S9 repeated ticks emit zero presentations")
            r.send(.holdBegan(.menu)); r.send(.holdBegan(.press))
            r.send(.validity(a, false)); r.send(.validity(a, true))
            check(r.state.rendered == nil, "S9 recovery waits for holds")
            r.send(.holdEnded(.menu)); check(r.state.rendered == nil, "S9 all holds must end")
            r.send(.holdEnded(.press))
            presentations += r.effects.filter { if case .present = $0 { return true }; return false }.count
            r.send(.validity(a, true))
            presentations += r.effects.filter { if case .present = $0 { return true }; return false }.count
            check(presentations == 1 && r.state.rendered == a, "S9 recovery emits one presentation")
        }
        // Exhaust every sequence of length 0...4, from empty and visible initial states.
        let alphabet: [M.Action] = [.arrival(.init(id:b,screen:2)),.holdBegan(.press),.holdEnded(.press),.displaysChanged([],main:nil,custom:nil),.displaysChanged([1],main:1,custom:nil),.moveRequested(.thumbnail),.moveReady,.moveCancelled(restore:true),.moveEnded,.hoverEntered,.hoverExited,.settingsChanged(enabled:false,duration:5,hover:true)]
        var exhaustive = 0
        func walk(_ run: Run, _ depth: Int) {
            exhaustive += 1
            guard depth < 4 else { return }
            for event in alphabet {
                var next=run; next.send(event,at:Double(depth)*3)
                walk(next,depth+1)
            }
        }
        walk(Run(),0)
        var visible=Run(); visible.arrive(); walk(visible,0)
        // Longer seeded runs include dynamic tokens and nested menus/holds. Stale
        // completions are deliberately mixed with current-token completions.
        var seed: UInt64 = 0x56444d4f5645
        func random(_ limit: UInt64) -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (seed >> 32) % limit
        }
        for _ in 0..<2000 {
            var r=Run(); r.arrive()
            for _ in 0..<24 {
                r.now += Double(random(40))/10
                let choices: [M.Action] = [
                    .arrival(.init(id:random(2) == 0 ? a : b,screen:random(2) == 0 ? 1 : 2)),
                    .holdBegan(.menu), .holdEnded(.menu), .holdBegan(.press), .holdEnded(.press),
                    .holdBegan(.otherButton(2)), .holdEnded(.otherButton(2)),
                    .holdBegan(.otherButton(3)), .holdEnded(.otherButton(3)),
                    .moveRequested(.settings(2)), .moveReady, .moveDragged,
                    .moveCancelled(restore:true), .moveDropped(ok:random(2) == 0), .moveEnded,
                    .hoverEntered, .hoverExited, .hoverElapsed(r.state.hoverSerial),
                    .expiryFired(r.state.expirySerial), .expiryFired(0), .idleFired(r.state.idleSerial),
                    .showLatest, .reloadCompleted(r.state.displayed?.id ?? a,r.state.reloadSerial,valid:true),
                    .reloadCompleted(a,0,valid:true), .folderChanged, .validity(a,false),
                    .settingsChanged(enabled:random(2) == 0,duration:Double(random(3)*5),hover:random(2) == 0),
                    .displaysChanged([],main:nil,custom:nil), .displaysChanged([1,2],main:1,custom:2),
                    .layoutRequested, .placementChanged(custom:nil), .positionChanged(custom:2)
                ]
                r.send(choices[Int(random(UInt64(choices.count)))])
                // Probe every generated prefix without disturbing its continuation.
                // A fresh success must erase earlier failure evidence before flush,
                // and an invalidated reload failure must never retire that success.
                if let id=r.state.displayed?.id {
                    var probe=r
                    probe.send(.validity(id,false)); probe.send(.validity(id,true))
                    if probe.state.displayed?.id == id {
                        probe.send(.reloadCompleted(id,0,valid:false))
                        probe.send(.layoutRequested)
                        if probe.state.displayed?.id == id {
                            check(probe.state.displayed?.valid == true, "generated: later success survives older failure and flush")
                        } else {
                            check(!probe.effects.contains(.retire(id)), "generated: flush cannot retire a freshly verified item")
                        }
                    }
                }
            }
        }
        print("PASS tray reducer: \(count) named sequences; \(exhaustive) exhaustive sequences (length 0...4, \(alphabet.count) events, two initial states); 2000 seeded sequences of 24 events")
    }
}
