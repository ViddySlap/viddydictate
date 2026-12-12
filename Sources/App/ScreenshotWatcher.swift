import AppKit
import ImageIO
import Darwin

final class ScreenshotWatcher {
    private var timer: DispatchSourceTimer?
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "vd.screenshot.watch", qos: .utility)
    private(set) var folder: URL
    var onImage: ((URL, Date) -> Void)?
    var onListing: ((URL, Bool) -> Void)?
    var onTick: (() -> Void)?
    private var handled = Set<ScreenshotWatcherModel.Identity>()
    private var pending: [ScreenshotWatcherModel.Identity: ScreenshotWatcherModel.Candidate] = [:]
    private var hasBaseline = false
    private var generation = 0
    init(folder: URL) { self.folder = folder }
    func start() {
        generation += 1; hasBaseline = false
        reconcileListing(baselineIfNeeded: true)
        installVnode()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now()+2, repeating: 2)
        t.setEventHandler { [weak self] in self?.tick() }
        timer=t; t.resume()
    }
    func stop() { generation += 1; timer?.cancel(); timer=nil; source?.cancel(); source=nil; pending.removeAll() }
    func changeFolder(_ url: URL) { stop(); folder=url; handled.removeAll(); pending.removeAll(); hasBaseline=false; start() }
    private func listing() -> [URL]? { try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey,.fileSizeKey,.creationDateKey,.isSymbolicLinkKey], options: [.skipsHiddenFiles]) }
    private func identity(_ url: URL) -> ScreenshotWatcherModel.Identity? {
        var s=stat(); guard url.withUnsafeFileSystemRepresentation({ path in path.map { lstat($0,&s) } }) == 0 else { return nil }
        return .init(inode: UInt64(s.st_ino), name: url.lastPathComponent)
    }
    private func tick() { onTick?(); reconcileListing(baselineIfNeeded: true); inspectPending() }
    private func reconcileListing(baselineIfNeeded: Bool) {
        guard let rows=listing() else { hasBaseline=false; pending.removeAll(); onListing?(folder,false); return }
        onListing?(folder,true)
        let ids=Set(rows.compactMap(identity))
        if !hasBaseline && baselineIfNeeded { handled.formUnion(ids); pending.removeAll(); hasBaseline=true; return }
        if !hasBaseline { return }
        let live=ids.subtracting(handled)
        pending=pending.filter { live.contains($0.key) }
        let now=Date()
        for url in rows where ScreenshotWatcherModel.accepts(url.lastPathComponent) {
            guard let id=identity(url), !handled.contains(id), pending[id] == nil,
                  let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.creationDateKey]),
                  ScreenshotWatcherModel.eligibleFile(isRegular: v.isRegularFile == true, isSymlink: v.isSymbolicLink == true),
                  let size=v.fileSize, size > 0 else { continue }
            pending[id] = .init(identity:id,birth:v.creationDate ?? now,firstSeen:now,size:UInt64(size),stableReads:0,lastRead:now)
        }
    }
    private func inspectPending() {
        guard hasBaseline else { return }
        let now=Date()
        for id in Array(pending.keys) {
            guard var c=pending[id] else { continue }
            if ScreenshotWatcherModel.pendingExpired(firstSeen:c.firstSeen,now:now) { pending.removeValue(forKey:id); continue }
            let url=folder.appendingPathComponent(id.name)
            guard let current=identity(url), current == id,
                  let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.creationDateKey]),
                  ScreenshotWatcherModel.eligibleFile(isRegular:v.isRegularFile == true,isSymlink:v.isSymbolicLink == true), let bytes=v.fileSize, bytes > 0 else { pending.removeValue(forKey:id); continue }
            let size=UInt64(bytes)
            if size != c.size { c.size=size; c.stableReads=0; c.lastRead=now; pending[id]=c; continue }
            guard now.timeIntervalSince(c.lastRead) >= 0.5 else { continue }
            c.stableReads += 1; c.lastRead=now
            if c.stableReads >= 1, let src=CGImageSourceCreateWithURL(url as CFURL,nil), CGImageSourceCreateImageAtIndex(src,0,nil) != nil {
                handled.insert(id); pending.removeValue(forKey:id); onImage?(url,c.birth)
            } else { pending[id]=c }
        }
    }
    private func installVnode() {
        let fd=open(folder.path,O_EVTONLY); guard fd>=0 else{return}
        let s=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete],queue:queue)
        s.setEventHandler { [weak self] in self?.reconcileListing(baselineIfNeeded: true); self?.inspectPending() }
        s.setCancelHandler { close(fd) }; source=s; s.resume()
    }
}
