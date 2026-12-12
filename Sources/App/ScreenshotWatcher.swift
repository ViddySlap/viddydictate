import AppKit
import ImageIO
import Darwin

// All mutable state and callbacks are confined to the main queue, like the controller.
final class ScreenshotWatcher {
    private var timer: DispatchSourceTimer?
    private var candidateTimer: DispatchSourceTimer?
    private var source: DispatchSourceFileSystemObject?
    private var vnodeToken = UUID()
    private var watchedIdentity: ScreenshotTrayModel.FileIdentity?
    private(set) var folder: URL
    var onImage: ((URL, Date, ScreenshotTrayModel.FileIdentity) -> Void)?
    var onListing: ((URL, Bool) -> Void)?
    var onTick: (() -> Void)?
    private var handled = Set<ScreenshotWatcherModel.Identity>()
    private var pending: [ScreenshotWatcherModel.Identity: ScreenshotWatcherModel.Candidate] = [:]
    private var hasBaseline = false
    private var generation = UUID()
    init(folder: URL) { self.folder = folder }
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        stop()
        let token = generation
        refreshVnode()
        reconcileListing()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now()+2, repeating: 2)
        t.setEventHandler { [weak self] in
            guard let self, self.generation == token else { return }
            self.onTick?()
            guard self.generation == token else { return }
            self.refreshVnode(); self.reconcileListing(); self.inspectPending()
        }
        timer=t; t.resume()
        // Child writes do not necessarily change directory metadata.
        let c = DispatchSource.makeTimerSource(queue: .main)
        c.schedule(deadline: .now()+0.5, repeating: 0.5)
        c.setEventHandler { [weak self] in
            guard let self, self.generation == token else { return }
            self.inspectPending()
        }
        candidateTimer=c; c.resume()
    }
    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        generation=UUID(); timer?.cancel(); timer=nil; candidateTimer?.cancel(); candidateTimer=nil
        source?.cancel(); source=nil; watchedIdentity=nil
        pending.removeAll(); handled.removeAll(); hasBaseline=false
    }
    private func listing() -> [URL]? { try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey,.fileSizeKey,.creationDateKey,.isSymbolicLinkKey], options: [.skipsHiddenFiles]) }
    private func identity(_ url: URL) -> ScreenshotWatcherModel.Identity? {
        var s=stat()
        guard url.withUnsafeFileSystemRepresentation({ path in path.map { lstat($0,&s) } }) == 0 else { return nil }
        return .init(inode: UInt64(s.st_ino), name: url.lastPathComponent)
    }
    private func reconcileListing() {
        guard let rows=listing() else { hasBaseline=false; pending.removeAll(); onListing?(folder,false); return }
        onListing?(folder,true)
        let ids=Set(rows.compactMap(identity))
        handled.formIntersection(ids)
        if !hasBaseline { handled=ids; pending.removeAll(); hasBaseline=true; return }
        let live=ids.subtracting(handled)
        pending=pending.filter { live.contains($0.key) }
        let now=Date()
        for url in rows where ScreenshotWatcherModel.accepts(url.lastPathComponent) {
            guard let id=identity(url), !handled.contains(id), pending[id] == nil,
                  let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.creationDateKey]),
                  ScreenshotWatcherModel.eligibleFile(isRegular: v.isRegularFile == true, isSymlink: v.isSymbolicLink == true),
                  let size=v.fileSize else { continue }
            pending[id] = .init(identity:id,birth:v.creationDate ?? now,firstSeen:now,size:UInt64(max(0,size)),stableReads:0,lastRead:now)
        }
    }
    private func inspectPending() {
        guard hasBaseline else { return }
        let now=Date()
        for id in Array(pending.keys) {
            guard var c=pending[id] else { continue }
            if ScreenshotWatcherModel.pendingExpired(firstSeen:c.firstSeen,now:now) {
                handled=ScreenshotWatcherModel.markHandled(id, in:handled); pending.removeValue(forKey:id); continue
            }
            let url=folder.appendingPathComponent(id.name)
            guard identity(url) == id,
                  let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                  ScreenshotWatcherModel.eligibleFile(isRegular:v.isRegularFile == true,isSymlink:v.isSymbolicLink == true), let bytes=v.fileSize else { continue }
            let size=UInt64(max(0,bytes))
            if size != c.size { c.size=size; c.stableReads=0; c.lastRead=now; pending[id]=c; continue }
            guard now.timeIntervalSince(c.lastRead) >= 0.5 else { continue }
            c.stableReads += 1; c.lastRead=now
            if size > 0, let fileID=ScreenshotTrayModel.fileIdentity(at:url),
               let src=CGImageSourceCreateWithURL(url as CFURL,nil), CGImageSourceCreateImageAtIndex(src,0,nil) != nil,
               ScreenshotTrayModel.fileIdentity(at:url) == fileID {
                handled.insert(id); pending.removeValue(forKey:id); onImage?(url,c.birth,fileID)
            } else { pending[id]=c }
        }
    }
    private func refreshVnode() {
        let identity=ScreenshotTrayModel.fileIdentity(at:folder, regularOnly:false)
        let replacing = watchedIdentity != nil && identity != watchedIdentity
        guard source == nil || identity != watchedIdentity else { return }
        source?.cancel(); source=nil; watchedIdentity=nil
        if replacing { onListing?(folder,false) }
        // Replacement at the same path is a new folder and must get a fresh baseline.
        hasBaseline=false; pending.removeAll(); handled.removeAll()
        let fd=open(folder.path,O_EVTONLY); guard fd>=0 else{return}
        let token=generation, watchToken=UUID()
        vnodeToken=watchToken
        let s=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete],queue:.main)
        s.setEventHandler { [weak self] in
            guard let self, self.generation == token, self.vnodeToken == watchToken else { return }
            if let flags=self.source?.data, !flags.intersection([.rename,.delete]).isEmpty {
                self.source?.cancel(); self.source=nil; self.watchedIdentity=nil
                self.onListing?(self.folder,false)
                self.hasBaseline=false; self.pending.removeAll(); self.handled.removeAll()
            }
            self.refreshVnode(); self.reconcileListing(); self.inspectPending()
        }
        s.setCancelHandler { close(fd) }; source=s; watchedIdentity=identity; s.resume()
    }
}
