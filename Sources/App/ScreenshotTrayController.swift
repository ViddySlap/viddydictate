import AppKit
import ImageIO

final class ScreenshotTrayController {
    private struct LiveItem { let id: UUID; let url: URL; let birth: Date; var token: UUID; var remaining: TimeInterval; var expiry: Date?; var enlarged=false; var isVisible=false }
    private let panel = ScreenshotTrayPanel()
    private var watcher: ScreenshotWatcher?
    private var current: LiveItem?
    private var retainedItems: [UUID: LiveItem] = [:]
    private var observer: NSObjectProtocol?
    private var activeFolder = ScreenshotFolder.resolve()
    private var hoverTimer: Timer?
    private var statusError = false
    private var lastDuration = Settings.screenshotTrayDurationSeconds
    private var lastCorner = Settings.screenshotTrayCorner
    private var escapeMonitor: Any?
    private var globalEscapeMonitor: Any?
    var onAvailabilityChange: ((Bool) -> Void)?
    var onFolderStatus: ((Bool) -> Void)?
    init() {
        panel.onAction = { [weak self] action,id in self?.perform(action,id:id) }
        panel.onHover = { [weak self] in self?.hover($0) }
        sweepStagedCopies()
        escapeMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53, self?.current?.enlarged == true { self?.retireCurrent(); return nil }; return event
        }
        globalEscapeMonitor=NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53, self?.current?.enlarged == true { DispatchQueue.main.async { self?.retireCurrent() } }
        }
        observer=NotificationCenter.default.addObserver(forName:Settings.didChange,object:nil,queue:.main) { [weak self] n in self?.settingsChanged(n) }
        sync()
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) }; if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }; if let globalEscapeMonitor { NSEvent.removeMonitor(globalEscapeMonitor) }; stop() }
    func start() { sync() }
    func stop() { watcher?.stop(); watcher=nil; cancelExpiry(); current=nil; retainedItems.removeAll(); panel.orderOut(nil); onAvailabilityChange?(false) }
    func sync() {
        guard Settings.screenshotTrayEnabled else { stop(); activeFolder=ScreenshotFolder.resolve(); return }
        let resolved=ScreenshotFolder.resolve()
        if watcher == nil { activeFolder=resolved; installWatcher(at:resolved) }
        else if watcher?.folder != resolved { retireCurrent(); watcher?.changeFolder(resolved); activeFolder=resolved }
    }
    func showLatest() { guard let item=current else{return}; let wasVisible=item.isVisible; present(item); if !wasVisible { scheduleExpiry(id:item.id,seconds:TimeInterval(Settings.screenshotTrayDurationSeconds)) } }
    func openFolder() { NSWorkspace.shared.open(activeFolder) }
    private func installWatcher(at url:URL) { let w=ScreenshotWatcher(folder:url); w.onImage={ [weak self] url,date in DispatchQueue.main.async { self?.arrived(url,date:date) } }; w.onTick={ [weak self] in DispatchQueue.main.async { self?.refreshResolvedFolder() } }; w.onListing={ [weak self] reportedFolder,ok in DispatchQueue.main.async { guard let self,reportedFolder.standardizedFileURL==self.activeFolder.standardizedFileURL else{return}; ScreenshotFolder.lastListingReadable=ok; self.statusError = !ok; self.onFolderStatus?(ok); NotificationCenter.default.post(name:Notification.Name("VDScreenshotFolderStatus"),object:nil,userInfo:["readable":ok]); if !ok { self.retainedItems.removeAll(); self.retireCurrent() } } }; watcher=w; w.start() }
    private func refreshResolvedFolder() { guard Settings.screenshotTrayEnabled else { return }; let resolved=ScreenshotFolder.resolve(); if resolved != activeFolder { retireCurrent(); retainedItems.removeAll(); watcher?.changeFolder(resolved); activeFolder=resolved } }
    private func settingsChanged(_ n:Notification) {
        let durationChanged = lastDuration != Settings.screenshotTrayDurationSeconds
        lastDuration = Settings.screenshotTrayDurationSeconds
        if !Settings.screenshotTrayEnabled { stop(); return }
        let resolved=ScreenshotFolder.resolve()
        if watcher == nil { activeFolder=resolved; installWatcher(at:resolved); return }
        if watcher?.folder != resolved { retireCurrent(); retainedItems.removeAll(); watcher?.changeFolder(resolved); activeFolder=resolved; return }
        if durationChanged, let item=current {
            current?.remaining=TimeInterval(Settings.screenshotTrayDurationSeconds); current?.expiry=nil; current?.token=UUID()
            if current?.isVisible == true { scheduleExpiry(id:item.id,seconds:current!.remaining) }
        }
        if lastCorner != Settings.screenshotTrayCorner, let item=current { lastCorner=Settings.screenshotTrayCorner; if item.isVisible { present(item) } }
        if !Settings.screenshotTrayHoverEnlarge { hoverTimer?.invalidate(); shrink() }
    }
    private func arrived(url:URL,date:Date) {
        guard url.deletingLastPathComponent().standardizedFileURL == activeFolder.standardizedFileURL else { return }
        let item=LiveItem(id:UUID(),url:url,birth:date,token:UUID(),remaining:TimeInterval(Settings.screenshotTrayDurationSeconds),expiry:nil)
        if let old=current, !ScreenshotTrayModel.isNewer(birth:date,name:url.lastPathComponent,than:old.birth,oldName:old.url.lastPathComponent) { return }
        if let old=current { retainedItems[old.id]=old }
        if retainedItems.count > 64, let oldest=retainedItems.keys.first(where:{$0 != current?.id}) { retainedItems.removeValue(forKey:oldest) }
        cancelExpiry(); current=item; retainedItems[item.id]=item; present(item); scheduleExpiry(id:item.id,seconds:item.remaining)
    }
    private func present(_ item:LiveItem) {
        guard current?.id==item.id, let image=NSImage(contentsOf:item.url), let screen=screenUnderPointer() else{return}
        let size:NSSize
        if item.enlarged {
            let s=ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:screen.visibleFrame.width,visibleHeight:screen.visibleFrame.height)
            size=NSSize(width:s.width,height:s.height)
        } else {
            let ratio=min(72/max(image.size.width,image.size.height),1)
            size=NSSize(width:image.size.width*ratio,height:image.size.height*ratio)
        }
        let f=screen.visibleFrame
        let rect=ScreenshotTrayModel.placement(size:.init(width:size.width,height:size.height),visible:.init(x:f.minX,y:f.minY,width:f.width,height:f.height),corner:ScreenshotTrayModel.corner(Settings.screenshotTrayCorner))
        panel.show(url:item.url,id:item.id,frame:NSRect(x:rect.x,y:rect.y,width:rect.width,height:rect.height)); current?.isVisible=true; onAvailabilityChange?(true)
    }
    private func screenUnderPointer()->NSScreen? { let p=NSEvent.mouseLocation; return NSScreen.screens.first(where:{$0.frame.contains(p)}) ?? NSScreen.main }
    private func scheduleExpiry(id:UUID,seconds:TimeInterval) { guard seconds>0 else{return}; let token=UUID(); current?.token=token; current?.expiry=Date().addingTimeInterval(seconds); DispatchQueue.main.asyncAfter(deadline:.now()+seconds) { [weak self] in guard let self, self.current?.id==id, self.current?.token==token, self.current?.enlarged != true else{return}; self.current?.expiry=nil; self.current?.isVisible=false; self.panel.orderOut(nil); self.onAvailabilityChange?(true) } }
    private func cancelExpiry() { current?.token=UUID(); current?.expiry=nil }
    private func retireCurrent() { if let current { retainedItems.removeValue(forKey:current.id) }; cancelExpiry(); current=nil; panel.orderOut(nil); onAvailabilityChange?(false) }
    private func hover(_ inside:Bool) {
        guard Settings.screenshotTrayHoverEnlarge, let item=current else{return}
        if inside { hoverTimer?.invalidate(); hoverTimer=Timer.scheduledTimer(withTimeInterval:0.15,repeats:false) { [weak self] _ in self?.enlarge(id:item.id) } }
        else { hoverTimer?.invalidate(); DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { [weak self] in self?.shrink() } }
    }
    private func enlarge(id:UUID) {
        guard var item=current,item.id==id,let image=NSImage(contentsOf:item.url),let screen=screenUnderPointer() else{return}
        item.remaining=max(0,item.expiry?.timeIntervalSinceNow ?? item.remaining); item.enlarged=true; cancelExpiry(); current=item
        let f=screen.visibleFrame,size=ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:f.width,visibleHeight:f.height),r=ScreenshotTrayModel.placement(size:size,visible:.init(x:f.minX,y:f.minY,width:f.width,height:f.height),corner:ScreenshotTrayModel.corner(Settings.screenshotTrayCorner))
        panel.resize(frame:NSRect(x:r.x,y:r.y,width:r.width,height:r.height),animated:true)
    }
    private func shrink() {
        guard var item=current,item.enlarged,let image=NSImage(contentsOf:item.url),let screen=screenUnderPointer() else{return}
        item.enlarged=false; current=item
        let ratio=min(72/max(image.size.width,image.size.height),1), size=ScreenshotTrayModel.Size(width:image.size.width*ratio,height:image.size.height*ratio), f=screen.visibleFrame
        let r=ScreenshotTrayModel.placement(size:size,visible:.init(x:f.minX,y:f.minY,width:f.width,height:f.height),corner:ScreenshotTrayModel.corner(Settings.screenshotTrayCorner))
        panel.resize(frame:NSRect(x:r.x,y:r.y,width:r.width,height:r.height),animated:true)
        scheduleExpiry(id:item.id,seconds:TimeInterval(Settings.screenshotTrayDurationSeconds))
    }
    private func perform(_ action:String,id:UUID) {
        guard let item=retainedItems[id] else{return}
        switch action {
        case "open": NSWorkspace.shared.open(item.url)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([item.url])
        case "dismiss": if current?.id == id { retireCurrent() }
        case "trash": do { try FileManager.default.trashItem(at:item.url,resultingItemURL:nil); if current?.id == id { retireCurrent() }; retainedItems.removeValue(forKey:id) } catch { Log.write("screenshot tray: could not move item to Trash") }
        case "copyPath": SyntheticPasteboard.write(item.url.path)
        case "copyImage": if let image=NSImage(contentsOf:item.url), let tiff=image.tiffRepresentation, let rep=NSBitmapImageRep(data:tiff), let png=rep.representation(using:.png,properties:[:]) { SyntheticPasteboard.writePNG(png) }
        case "drag": if let staged=stage(item) { panel.startDragging(staged:staged,id:id) }
        default: break
        }
    }
    private func stage(_ item:LiveItem)->URL? {
        let bundle=Bundle.main.bundleIdentifier ?? "com.viddydictate.app", dragID=UUID(), dir=ScreenshotTrayModel.dragDirectory(home:FileManager.default.homeDirectoryForCurrentUser,bundleID:bundle,id:dragID), target=dir.appendingPathComponent(item.url.lastPathComponent), sidecar=dir.appendingPathComponent(".deadline")
        do {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let before=try FileManager.default.attributesOfItem(atPath:item.url.path), expected=before[.size] as? NSNumber, mtime=before[.modificationDate] as? Date
            try FileManager.default.copyItem(at:item.url,to:target)
            let after=try FileManager.default.attributesOfItem(atPath:target)
            guard (after[.size] as? NSNumber)==expected,
                  let copiedMtime=after[.modificationDate] as? Date, let mtime,
                  abs(copiedMtime.timeIntervalSince(mtime)) < 0.001 else {
                try? FileManager.default.removeItem(at:dir); Log.write("screenshot tray: failed to stage drag copy"); return nil
            }
            let deadline=ScreenshotTrayModel.sidecarDeadline(Date())
            let size=(expected?.stringValue ?? "0"), modified=String(mtime.timeIntervalSince1970)
            try "\(deadline.timeIntervalSince1970)\n\(size)\n\(modified)".write(to:sidecar,atomically:true,encoding:.utf8)
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+24*3600) { try? FileManager.default.removeItem(at:dir) }
            return target
        } catch { try? FileManager.default.removeItem(at:dir); Log.write("screenshot tray: failed to stage drag copy"); return nil }
    }
    private func sweepStagedCopies() {
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(Bundle.main.bundleIdentifier ?? "com.viddydictate.app")/tray-drag",isDirectory:true)
        guard let dirs=try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) else{return}
        for dir in dirs {
            let sidecar=dir.appendingPathComponent(".deadline")
            let deadline=(try? String(contentsOf:sidecar,encoding:.utf8)).flatMap { Double($0.split(separator:"\n").first ?? "") }.map { Date(timeIntervalSince1970:$0) }
            if deadline.map({ScreenshotTrayModel.expired(deadline:$0,now:Date())}) ?? true { try? FileManager.default.removeItem(at:dir) }
        }
    }
}
