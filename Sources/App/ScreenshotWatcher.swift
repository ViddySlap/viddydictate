import AppKit
import ImageIO
import Darwin

// Facade and callbacks are main-only. Engine state and all folder I/O live on worker.
final class ScreenshotWatcher {
    private let worker = DispatchQueue(label: "com.viddydictate.screenshot-watch", qos: .utility)
    private var engine: Engine?
    private var generation = UUID()
    let folder: URL // configured path; the engine resolves symlinks afresh on every tick
    var onImage: ((URL, Date, ScreenshotTrayModel.FileIdentity, CGImage) -> Void)?
    var onListing: ((URL, Bool) -> Void)?
    var onFolderChange: ((URL) -> Void)?
    var onTick: (() -> Void)?
    init(folder: URL) { self.folder = folder }
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        stop()
        let token = generation
        let engine = Engine(configured: folder, queue: worker) { [weak self] event in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                switch event {
                case let .image(url, identity, image): self.onImage?(url, identity.birth, identity, image)
                case let .listing(folder, ok): self.onListing?(folder, ok)
                case let .folder(folder): self.onFolderChange?(folder)
                case .tick: self.onTick?()
                }
            }
        }
        self.engine = engine
        worker.async { engine.start() }
    }
    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        generation = UUID()
        if let old = engine { worker.async { old.stop() } }
        engine = nil
    }
    private enum Event {
        case image(URL, ScreenshotTrayModel.FileIdentity, CGImage)
        case listing(URL, Bool)
        case folder(URL)
        case tick
    }
    private final class Engine {
        let configured: URL
        let queue: DispatchQueue
        let emit: (Event) -> Void
        var folder: URL?
        var directoryIdentity: ScreenshotTrayModel.FileIdentity?
        var timer: DispatchSourceTimer?
        var source: DispatchSourceFileSystemObject?
        var vnodeToken = UUID()
        var handled = Set<ScreenshotWatcherModel.Identity>()
        var pending: [ScreenshotWatcherModel.Identity: ScreenshotWatcherModel.Candidate] = [:]
        var hasBaseline = false
        var lastListing = Date.distantPast
        var running = false
        init(configured: URL, queue: DispatchQueue, emit: @escaping (Event) -> Void) {
            self.configured = configured; self.queue = queue; self.emit = emit
        }
        func start() {
            running = true
            tick(list: true)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now()+0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.tick(list: false) }
            self.timer = timer; timer.resume()
        }
        func stop() {
            running = false; timer?.cancel(); timer = nil; source?.cancel(); source = nil
            vnodeToken = UUID(); pending.removeAll(); handled.removeAll()
        }
        func tick(list: Bool) {
            guard running else { return }
            emit(.tick)
            let resolved = ScreenshotFolder.realPath(configured)
            let opened = ScreenshotTrayModel.OpenFile(url: resolved, regularOnly: false)
            let changed = ScreenshotTrayModel.folderChanged(previousPath: folder, path: resolved, previousIdentity: directoryIdentity, identity: opened?.identity)
            if changed {
                source?.cancel(); source = nil; vnodeToken = UUID()
                folder = resolved; directoryIdentity = opened?.identity
                hasBaseline = false; handled.removeAll(); pending.removeAll()
                emit(.folder(resolved))
            }
            if source == nil, let opened { attach(opened: opened) }
            if changed || list || !hasBaseline || Date().timeIntervalSince(lastListing) >= 2 { reconcileListing() }
            // Always inspect, including child writes that emit no directory event.
            inspectPending()
        }
        func attach(opened: ScreenshotTrayModel.OpenFile) {
            // Duplicate the already identity-checked directory fd, never reopen its pathname.
            let fd = dup(opened.fd)
            guard fd >= 0 else { return }
            let token = UUID(); vnodeToken = token
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write,.rename,.delete], queue: queue)
            source.setEventHandler { [weak self] in
                guard let self, self.running, self.vnodeToken == token else { return }
                self.tick(list: true)
            }
            source.setCancelHandler { close(fd) }
            self.source = source; source.resume()
        }
        func reconcileListing() {
            guard let folder else { return }
            lastListing = Date()
            guard let rows = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                hasBaseline = false; pending.removeAll(); emit(.listing(folder, false)); return
            }
            // Open each entry once: inode, birth and initial size come from that fd.
            let entries = rows.compactMap { url -> (URL, ScreenshotTrayModel.FileIdentity, UInt64)? in
                guard let file = ScreenshotTrayModel.OpenFile(url: url) else { return nil }
                return (url, file.identity, file.size)
            }
            let ids = Set(entries.map { ScreenshotWatcherModel.Identity(inode: $0.1.inode, name: $0.0.lastPathComponent) })
            emit(.listing(folder, true))
            handled.formIntersection(ids)
            if !hasBaseline { handled = ids; pending.removeAll(); hasBaseline = true; return }
            let live = ids.subtracting(handled)
            pending = pending.filter { live.contains($0.key) }
            let now = Date()
            for (url, identity, size) in entries where ScreenshotWatcherModel.accepts(url.lastPathComponent) {
                let id = ScreenshotWatcherModel.Identity(inode: identity.inode, name: url.lastPathComponent)
                guard !handled.contains(id), pending[id] == nil else { continue }
                pending[id] = .init(identity: id, birth: identity.birth, firstSeen: now, size: size, stableReads: 0, lastRead: now)
            }
        }
        func inspectPending() {
            guard hasBaseline, let folder else { return }
            let now = Date()
            for id in Array(pending.keys) {
                guard var candidate = pending[id] else { continue }
                let url = folder.appendingPathComponent(id.name)
                var decoded: CGImage?
                var identity: ScreenshotTrayModel.FileIdentity?
                if let file = ScreenshotTrayModel.OpenFile(url: url), file.identity.inode == id.inode, file.identity.birth == candidate.birth {
                    identity = file.identity
                    let stable = file.size > 0 && file.size == candidate.size && now.timeIntervalSince(candidate.lastRead) >= 0.5
                    if file.size != candidate.size {
                        candidate.size = file.size; candidate.stableReads = 0; candidate.lastRead = now
                    } else if stable { candidate.stableReads += 1 }
                    // Always attempt the final decode before expiry, even if size just changed.
                    // A final successful decode still cannot bypass the two-size-observation rule.
                    if ScreenshotWatcherModel.shouldDecode(stable: stable, firstSeen: candidate.firstSeen, now: now),
                       let data = file.readData(),
                       let source = CGImageSourceCreateWithData(data as CFData, nil) {
                        let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                        if stable { decoded = image }
                    }
                }
                switch ScreenshotWatcherModel.inspection(ready: decoded != nil, firstSeen: candidate.firstSeen, now: now) {
                case .deliver:
                    handled.insert(id); pending.removeValue(forKey: id)
                    if let identity, let decoded { emit(.image(url, identity, decoded)) }
                case .expire: handled.insert(id); pending.removeValue(forKey: id)
                case .retry: pending[id] = candidate
                }
            }
        }
    }
}
