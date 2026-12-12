import AppKit
import ImageIO

final class ScreenshotWatcher {
    private var timer: DispatchSourceTimer?
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "vd.screenshot.watch", qos: .utility)
    private(set) var folder: URL
    var onImage: ((URL, Date) -> Void)?
    private var handled = Set<ScreenshotWatcherModel.Identity>()
    private var firstSizes: [ScreenshotWatcherModel.Identity: (UInt64, Date)] = [:]
    init(folder: URL) { self.folder = folder }
    func start() { baseline(); installVnode(); let t = DispatchSource.makeTimerSource(queue: queue); t.schedule(deadline: .now()+2, repeating: 2); t.setEventHandler { [weak self] in self?.scan() }; timer=t; t.resume() }
    func stop() { timer?.cancel(); timer=nil; source?.cancel(); source=nil }
    func changeFolder(_ url: URL) { stop(); folder=url; handled.removeAll(); firstSizes.removeAll(); start() }
    private func listing() -> [URL]? { try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey,.fileSizeKey,.creationDateKey,.isSymbolicLinkKey], options: [.skipsHiddenFiles]) }
    private func identity(_ url: URL) -> ScreenshotWatcherModel.Identity? { var s=stat(); guard url.withUnsafeFileSystemRepresentation({ path in path.map { lstat($0,&s) } }) == 0 else { return nil }; return .init(inode: UInt64(s.st_ino), name: url.lastPathComponent) }
    private func baseline() { guard let rows=listing() else { return }; handled=Set(rows.compactMap(identity)) }
    private func scan() { guard let rows=listing() else { return }; let now=Date(); for url in rows where ScreenshotWatcherModel.accepts(url.lastPathComponent) {
        guard let id=identity(url), !handled.contains(id), let values=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.creationDateKey]), values.isRegularFile == true, values.isSymbolicLink != true, let bytes=values.fileSize, bytes > 0 else { continue }
        if let old=firstSizes[id], old.0 == bytes, now.timeIntervalSince(old.1) >= 0.5, let src=CGImageSourceCreateWithURL(url as CFURL,nil), CGImageSourceCreateImageAtIndex(src,0,nil) != nil { handled.insert(id); onImage?(url,values.creationDate ?? now) }
        else { firstSizes[id]=(bytes,now) }
    } }
    private func installVnode() { let fd=open(folder.path,O_EVTONLY); guard fd>=0 else{return}; let s=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete],queue:queue); s.setEventHandler { [weak self] in self?.scan() }; s.setCancelHandler { close(fd) }; source=s; s.resume() }
}
