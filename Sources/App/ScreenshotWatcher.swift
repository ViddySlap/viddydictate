import AppKit
import ImageIO
import AVFoundation
import Darwin

// Shared by arrivals and Show latest. Keep the O_NOFOLLOW descriptor open while
// AVFoundation reads the path. Validate its identity immediately before handing
// over the URL and reject the result if the path or descriptor changed afterwards.
enum ScreenshotRecordingThumbnail {
    enum Result { case frame(CGImage, ScreenshotTrayModel.Snapshot), changed, unavailable }
    static func load(url: URL, file: ScreenshotTrayModel.OpenFile) -> Result {
        guard file.verifiedSnapshot(at:url) != nil else { return .changed }
        let asset=AVURLAsset(url:url)
        var image: CGImage?
        if asset.isReadable, CMTimeGetSeconds(asset.duration) > 0 {
            let generator=AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform=true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            image=try? generator.copyCGImage(at:.zero,actualTime:nil)
        }
        guard let after=file.verifiedSnapshot(at:url) else { return .changed }
        guard let image else { return .unavailable }
        return .frame(image,after)
    }
}

// Facade and callbacks are main-only. Engine state and all folder I/O live on worker.
final class ScreenshotWatcher {
    private let worker = DispatchQueue(label: "com.viddydictate.screenshot-watch", qos: .utility)
    private var engine: Engine?
    private var generation = UUID()
    let folder: URL // configured path; the engine resolves symlinks afresh on every tick
    var onImage: ((URL, Date, ScreenshotTrayModel.FileIdentity, CGImage) -> Void)?
    var onRecording: ((URL, Date, ScreenshotTrayModel.FileIdentity, CGImage) -> Void)?
    var onListing: ((URL, Bool) -> Void)?
    var onFolderChange: ((URL, Bool) -> Void)?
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
                case let .image(url, identity, image, recording):
                    if recording { self.onRecording?(url, identity.birth, identity, image) }
                    else { self.onImage?(url, identity.birth, identity, image) }
                case let .listing(folder, ok): self.onListing?(folder, ok)
                case let .folder(folder, retiring): self.onFolderChange?(folder, retiring)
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
        case image(URL, ScreenshotTrayModel.FileIdentity, CGImage, Bool)
        case listing(URL, Bool)
        case folder(URL, Bool)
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
        var candidateSources: [ScreenshotWatcherModel.Identity: DispatchSourceFileSystemObject] = [:]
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
            vnodeToken = UUID(); clearPending(); handled.removeAll()
        }
        func tick(list: Bool) {
            guard running else { return }
            emit(.tick)
            let resolved = ScreenshotFolder.realPath(configured)
            let opened = ScreenshotTrayModel.OpenFile(url: resolved, regularOnly: false)
            let changed = ScreenshotTrayModel.folderChanged(previousPath: folder, path: resolved, previousIdentity: directoryIdentity, identity: opened?.identity)
            if changed {
                source?.cancel(); source = nil; vnodeToken = UUID()
                let adoption = ScreenshotTrayStateMachine.watcherAdoption(previous: folder, resolved: resolved)
                folder = resolved; directoryIdentity = opened?.identity
                hasBaseline = false; handled.removeAll(); clearPending()
                emit(.folder(adoption.folder, adoption.retiring))
            }
            if source == nil, let opened { attach(opened: opened) }
            if changed || list || !hasBaseline || Date().timeIntervalSince(lastListing) >= 2 { reconcileListing() }
            // Polling also recovers from failed vnode attachment (for example denied read access).
            inspectPending()
        }
        func attach(opened: ScreenshotTrayModel.OpenFile) {
            // Duplicate the already identity-checked directory fd, never reopen its pathname.
            let fd = dup(opened.fd)
            guard fd >= 0 else { return }
            let token = vnodeToken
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
            guard directoryIdentity != nil,
                  let rows = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                hasBaseline = false; clearPending(); emit(.listing(folder, false)); return
            }
            // Record even unreadable entries in the baseline. Decoding opens separately.
            let entries = rows.compactMap { url -> (URL, ScreenshotTrayModel.FileIdentity, UInt64)? in
                guard let file = ScreenshotTrayModel.metadata(at: url) else { return nil }
                return (url, file.identity, file.size)
            }
            let ids = Set(entries.map { ScreenshotWatcherModel.Identity(inode: $0.1.inode, name: $0.0.lastPathComponent) })
            emit(.listing(folder, true))
            handled.formIntersection(ids)
            if !hasBaseline { handled = ids; clearPending(); hasBaseline = true; return }
            let live = ids.subtracting(handled)
            for id in Array(pending.keys) where !live.contains(id) { removePending(id) }
            let now = Date()
            for (url, identity, size) in entries where ScreenshotWatcherModel.accepts(url.lastPathComponent) {
                let id = ScreenshotWatcherModel.Identity(inode: identity.inode, name: url.lastPathComponent)
                guard !handled.contains(id), pending[id] == nil else { continue }
                pending[id] = .init(identity: id, birth: identity.birth, firstSeen: now, size: size, stableReads: 0, lastRead: now, unchangedSince: DispatchTime.now().uptimeNanoseconds)
            }
        }
        func removePending(_ id: ScreenshotWatcherModel.Identity) {
            candidateSources.removeValue(forKey: id)?.cancel()
            pending.removeValue(forKey: id)
        }
        func clearPending() {
            for source in candidateSources.values { source.cancel() }
            candidateSources.removeAll(); pending.removeAll()
        }
        func attachCandidate(_ id: ScreenshotWatcherModel.Identity, file: ScreenshotTrayModel.OpenFile) {
            guard candidateSources[id] == nil else { return }
            let fd = dup(file.fd)
            guard fd >= 0 else { return }
            let token = vnodeToken
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .rename, .delete], queue: queue)
            source.setEventHandler { [weak self] in
                guard let self, self.running, self.vnodeToken == token, self.pending[id] != nil else { return }
                self.tick(list: true)
            }
            source.setCancelHandler { close(fd) }
            candidateSources[id] = source; source.resume()
        }
        func inspectPending() {
            guard hasBaseline, let folder else { return }
            for id in Array(pending.keys) {
                guard var candidate = pending[id] else { continue }
                let now = Date()
                let url = folder.appendingPathComponent(id.name)
                if candidateSources[id] == nil,
                   let observed = ScreenshotTrayModel.OpenFile(url: url, eventsOnly: true),
                   observed.identity.inode == id.inode, observed.identity.birth == candidate.birth {
                    attachCandidate(id, file: observed)
                }
                var decoded: CGImage?
                var recording = false
                var modified: Date?
                var identity: ScreenshotTrayModel.FileIdentity?
                if let file = ScreenshotTrayModel.OpenFile(url: url), file.identity.inode == id.inode, file.identity.birth == candidate.birth {
                    identity = file.identity; modified = file.modified
                    let stable = file.size > 0 && file.size == candidate.size && now.timeIntervalSince(candidate.lastRead) >= 0.5
                    if file.size != candidate.size {
                        candidate.size = file.size; candidate.stableReads = 0; candidate.lastRead = now; candidate.unchangedSince = DispatchTime.now().uptimeNanoseconds
                    } else if stable { candidate.stableReads += 1 }
                    // A final decode may only use a write completed inside the original window.
                    // A final successful decode still cannot bypass the two-size-observation rule.
                    let isMovie = ScreenshotWatcherModel.isRecording(id.name)
                    let monotonicElapsed = Double(DispatchTime.now().uptimeNanoseconds - candidate.unchangedSince) / 1_000_000_000
                    let readySize = isMovie ? ScreenshotWatcherModel.recordingStable(size:file.size,previousSize:candidate.size,unchangedFor:monotonicElapsed) : stable
                    if ScreenshotWatcherModel.shouldDecode(stable: readySize, firstSeen: candidate.firstSeen, modified: modified, now: now, elapsed: candidate.elapsed(at:DispatchTime.now().uptimeNanoseconds)), readySize {
                        if isMovie {
                            switch ScreenshotRecordingThumbnail.load(url:url,file:file) {
                            case let .frame(frame,after):
                                decoded=frame; recording=true; identity=after.identity; modified=after.modified
                            case .changed:
                                // A concurrent write or replacement must earn a fresh wait.
                                candidate.size=file.restat()?.size ?? 0
                                candidate.stableReads=0; candidate.lastRead=Date()
                                candidate.unchangedSince=DispatchTime.now().uptimeNanoseconds
                                // Fall through to the common failed-inspection expiry
                                // decision before retaining this changed candidate.
                            case .unavailable: break
                            }
                        } else if let data = file.readData(), let source = CGImageSourceCreateWithData(data as CFData, nil) {
                            decoded = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                        }
                    }
                }
                switch ScreenshotWatcherModel.inspection(ready: decoded != nil, firstSeen: candidate.firstSeen, modified: modified, now: Date(), elapsed: candidate.elapsed(at:DispatchTime.now().uptimeNanoseconds)) {
                case .deliver:
                    handled.insert(id); removePending(id)
                    if let identity, let decoded { emit(.image(url, identity, decoded, recording)) }
                case .expire: handled.insert(id); removePending(id)
                case .retry: pending[id] = candidate
                }
            }
        }
    }
}
