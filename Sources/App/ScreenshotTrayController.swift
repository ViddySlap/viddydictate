import AppKit
import ImageIO

// AppKit events, settings notifications and watcher callbacks all run on main.
final class ScreenshotTrayController {
    private struct LiveItem {
        let id: UUID
        let url: URL
        let identity: ScreenshotTrayModel.FileIdentity
        let image: NSImage
        let screen: NSScreen
        var token=UUID()
        var enlarged=false
        var isVisible=false
    }
    private let panel = ScreenshotTrayPanel()
    private var watcher: ScreenshotWatcher?
    private var generation=UUID()
    private var current: LiveItem?
    private var retainedItems: [UUID: LiveItem] = [:]
    private var watermark=ScreenshotTrayModel.Watermark()
    private var observer: NSObjectProtocol?
    private var activeFolder = ScreenshotFolder.resolve()
    private var configuredFolder = ScreenshotFolder.resolve()
    private var hoverToken=UUID()
    private var lastDuration = Settings.screenshotTrayDurationSeconds
    private var lastCorner = Settings.screenshotTrayCorner
    private var escapeMonitor: Any?
    private var globalEscapeMonitor: Any?
    var onAvailabilityChange: ((Bool) -> Void)?
    var onFolderStatus: ((Bool) -> Void)?
    init() {
        dispatchPrecondition(condition:.onQueue(.main))
        panel.onAction = { [weak self] action,id in self?.perform(action,id:id) }
        panel.onHover = { [weak self] in self?.hover($0) }
        sweepStagedCopies()
        escapeMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53, let self, let item=self.current, item.enlarged {
                self.dismiss(id:item.id,token:item.token); return nil
            }
            return event
        }
        // AppKit delivers global monitors on main; capture the gesture target here.
        globalEscapeMonitor=NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, let item=self.current, item.enlarged else { return }
            self.dismiss(id:item.id,token:item.token)
        }
        observer=NotificationCenter.default.addObserver(forName:Settings.didChange,object:nil,queue:.main) { [weak self] _ in self?.settingsChanged() }
        sync()
    }
    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        if let globalEscapeMonitor { NSEvent.removeMonitor(globalEscapeMonitor) }
        stop()
    }
    func start() { sync() }
    func stop() {
        dispatchPrecondition(condition:.onQueue(.main))
        generation=UUID(); panel.resetInteractions(); watcher?.stop(); watcher=nil
        retireCurrent(); retainedItems.removeAll(); watermark = .init()
    }
    func sync() {
        dispatchPrecondition(condition:.onQueue(.main))
        guard Settings.screenshotTrayEnabled else { stop(); activeFolder=ScreenshotFolder.resolve(); return }
        let resolved=ScreenshotFolder.resolve()
        if watcher == nil || configuredFolder != resolved { installWatcher(at:resolved) }
    }
    func showLatest() {
        guard let item=current, valid(item) else { retireCurrent(); return }
        let wasVisible=item.isVisible
        present(item)
        if !wasVisible { scheduleExpiry(id:item.id) }
    }
    func openFolder() { NSWorkspace.shared.open(activeFolder) }
    private func installWatcher(at url:URL) {
        stop(); configuredFolder=url; activeFolder=url
        let token=generation, w=ScreenshotWatcher(folder:url)
        w.onImage={ [weak self] url,date,identity,image in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.arrived(url:url,date:date,identity:identity,image:image)
        }
        w.onFolderChange={ [weak self] folder in
            guard let self, self.generation == token else { return }
            self.activeFolder=folder
            self.panel.resetInteractions(); self.retainedItems.removeAll(); self.retireCurrent()
            self.watermark.resetForFolderChange()
        }
        w.onTick={ [weak self] in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.sync()
        }
        w.onListing={ [weak self] reportedFolder,ok in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled,
                  reportedFolder == self.activeFolder else { return }
            ScreenshotFolder.lastListingReadable=ok; self.onFolderStatus?(ok)
            NotificationCenter.default.post(name:Notification.Name("VDScreenshotFolderStatus"),object:nil,userInfo:["readable":ok])
            if !ok { self.retainedItems.removeAll(); self.retireCurrent() }
        }
        watcher=w; w.start()
    }
    private func settingsChanged() {
        let durationChanged = lastDuration != Settings.screenshotTrayDurationSeconds
        lastDuration = Settings.screenshotTrayDurationSeconds
        sync()
        if durationChanged, let item=current { cancelExpiry(); if item.isVisible && !item.enlarged { scheduleExpiry(id:item.id) } }
        if lastCorner != Settings.screenshotTrayCorner {
            lastCorner=Settings.screenshotTrayCorner
            if let item=current, item.isVisible { present(item) }
        }
        if !Settings.screenshotTrayHoverEnlarge { hoverToken=UUID(); if let item=current { shrink(id:item.id) } }
    }
    private func arrived(url:URL,date:Date,identity:ScreenshotTrayModel.FileIdentity,image:CGImage) {
        guard Settings.screenshotTrayEnabled, url.deletingLastPathComponent().standardizedFileURL == activeFolder.standardizedFileURL,
              let screen=screenUnderPointer(),
              watermark.admit(birth:date,name:url.lastPathComponent) else { return }
        let item=LiveItem(id:UUID(),url:url,identity:identity,image:NSImage(cgImage:image,size:.zero),screen:screen)
        if let old=current { retainedItems[old.id]=old }
        if retainedItems.count > 64, let oldest=retainedItems.keys.first(where:{$0 != current?.id}) { retainedItems.removeValue(forKey:oldest) }
        cancelExpiry(); hoverToken=UUID(); current=item; retainedItems[item.id]=item
        present(item); scheduleExpiry(id:item.id)
    }
    private func valid(_ item:LiveItem) -> Bool { ScreenshotTrayModel.fileIdentity(at:item.url) == item.identity }
    private func frame(_ item:LiveItem) -> NSRect? {
        let image=item.image
        let f=item.screen.visibleFrame
        let size = item.enlarged ? ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:f.width,visibleHeight:f.height) : ScreenshotTrayModel.restSize(width:image.size.width,height:image.size.height)
        let r=ScreenshotTrayModel.placement(size:size,visible:.init(x:f.minX,y:f.minY,width:f.width,height:f.height),corner:ScreenshotTrayModel.corner(Settings.screenshotTrayCorner))
        return NSRect(x:r.x,y:r.y,width:r.width,height:r.height)
    }
    private func present(_ item:LiveItem) {
        guard current?.id==item.id, let rect=frame(item) else { return }
        panel.show(image:item.image,id:item.id,frame:rect); current?.isVisible=true; onAvailabilityChange?(true)
    }
    private func screenUnderPointer()->NSScreen? { let p=NSEvent.mouseLocation; return NSScreen.screens.first(where:{$0.frame.contains(p)}) ?? NSScreen.main }
    private func scheduleExpiry(id:UUID) {
        guard current?.id == id else { return }
        cancelExpiry()
        let seconds=TimeInterval(Settings.screenshotTrayDurationSeconds)
        guard seconds>0, let token=current?.token else { return }
        let epoch=generation
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds) { [weak self] in
            guard let self, self.generation==epoch, self.current?.id==id, self.current?.token==token, self.current?.enlarged == false else { return }
            self.current?.isVisible=false; self.hoverToken=UUID(); self.panel.orderOut(nil); self.onAvailabilityChange?(true)
        }
    }
    private func cancelExpiry() { current?.token=UUID() }
    private func dismiss(id:UUID,token:UUID) { guard current?.id==id,current?.token==token else { return }; retireCurrent() }
    private func retireCurrent() {
        if let current { retainedItems.removeValue(forKey:current.id) }
        cancelExpiry(); hoverToken=UUID(); current=nil; panel.orderOut(nil); onAvailabilityChange?(false)
        // Keep the ordering watermark until this watch session ends.
    }
    private func hover(_ inside:Bool) {
        hoverToken=UUID()
        guard Settings.screenshotTrayHoverEnlarge, let item=current, item.isVisible else { return }
        let token=hoverToken, epoch=generation, id=item.id
        DispatchQueue.main.asyncAfter(deadline:.now()+(inside ? 0.15 : 0.2)) { [weak self] in
            guard let self, self.generation==epoch, self.hoverToken==token, self.current?.id==id else { return }
            if inside { self.enlarge(id:id) } else { self.shrink(id:id) }
        }
    }
    private func enlarge(id:UUID) {
        guard var item=current,item.id==id,item.isVisible,!item.enlarged,valid(item) else { return }
        cancelExpiry(); item.token=current!.token; item.enlarged=true; current=item
        if let rect=frame(item) { panel.resize(frame:rect,animated:true) }
    }
    private func shrink(id:UUID) {
        guard var item=current,item.id==id,item.enlarged else { return }
        item.enlarged=false; current=item
        if let rect=frame(item) { panel.resize(frame:rect,animated:true) }
        scheduleExpiry(id:id)
    }
    private func perform(_ action:String,id:UUID) {
        dispatchPrecondition(condition:.onQueue(.main))
        guard let item=retainedItems[id] else { if action == "drag" { Log.write("screenshot tray: refused drag for retired item") }; return }
        if action == "dismiss" { if current?.id == id { retireCurrent() }; return }
        guard valid(item) else { if action == "drag" { Log.write("screenshot tray: refused drag for missing or replaced item") }; if current?.id == id { retireCurrent() }; retainedItems.removeValue(forKey:id); return }
        switch action {
        case "open": NSWorkspace.shared.open(item.url)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([item.url])
        case "trash": do {
            // Last operation before Trash: recheck the recorded identity. macOS offers no
            // fd-based Trash API; replacement inside this single trashItem call remains possible.
            guard valid(item) else { Log.write("screenshot tray: refused Trash for replaced item"); return }
            try FileManager.default.trashItem(at:item.url,resultingItemURL:nil); if current?.id == id { retireCurrent() }; retainedItems.removeValue(forKey:id) } catch { Log.write("screenshot tray: could not move item to Trash") }
        case "copyPath": SyntheticPasteboard.write(item.url.path)
        case "copyImage": if let file=ScreenshotTrayModel.OpenFile(url:item.url), file.identity == item.identity, let data=file.readData(), let image=NSImage(data:data), let tiff=image.tiffRepresentation, let rep=NSBitmapImageRep(data:tiff), let png=rep.representation(using:.png,properties:[:]), valid(item) { SyntheticPasteboard.writePNG(png) }
        case "drag": if let staged=stage(item) { panel.startDragging(staged:staged,id:id) }
        default: break
        }
    }
    private func stage(_ item:LiveItem)->URL? {
        guard let file=ScreenshotTrayModel.OpenFile(url:item.url), file.identity == item.identity else { Log.write("screenshot tray: refused drag for missing or replaced item"); return nil }
        let bundle=Bundle.main.bundleIdentifier ?? "com.viddydictate.app", dragID=UUID(), dir=ScreenshotTrayModel.dragDirectory(home:FileManager.default.homeDirectoryForCurrentUser,bundleID:bundle,id:dragID), target=dir.appendingPathComponent(item.url.lastPathComponent), sidecar=dir.appendingPathComponent(".deadline")
        do {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            guard let data=file.readData() else {
                try? FileManager.default.removeItem(at:dir); Log.write("screenshot tray: failed to read drag source"); return nil
            }
            try data.write(to:target,options:.atomic)
            try FileManager.default.setAttributes([.modificationDate:file.modified],ofItemAtPath:target.path)
            guard (try target.resourceValues(forKeys:[.fileSizeKey])).fileSize == data.count else {
                try? FileManager.default.removeItem(at:dir); Log.write("screenshot tray: failed to stage drag copy"); return nil
            }
            let deadline=ScreenshotTrayModel.sidecarDeadline(Date())
            let size=String(file.size), modified=String(file.modified.timeIntervalSince1970)
            try "\(deadline.timeIntervalSince1970)\n\(size)\n\(modified)".write(to:sidecar,atomically:true,encoding:.utf8)
            scheduleRemoval(dir:dir,deadline:deadline)
            return target
        } catch { try? FileManager.default.removeItem(at:dir); Log.write("screenshot tray: failed to stage drag copy"); return nil }
    }
    private func scheduleRemoval(dir:URL,deadline:Date) {
        // Captures this staging directory and its persisted deadline, never a tray item.
        DispatchQueue.main.asyncAfter(deadline:.now()+ScreenshotTrayModel.remainingLifetime(deadline:deadline,now:Date())) {
            try? FileManager.default.removeItem(at:dir)
        }
    }
    private func sweepStagedCopies() {
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(Bundle.main.bundleIdentifier ?? "com.viddydictate.app")/tray-drag",isDirectory:true)
        guard let dirs=try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) else{return}
        for dir in dirs {
            let sidecar=dir.appendingPathComponent(".deadline")
            let deadline=(try? String(contentsOf:sidecar,encoding:.utf8)).flatMap { Double($0.split(separator:"\n").first ?? "") }.map { Date(timeIntervalSince1970:$0) }
            if let deadline, deadline.timeIntervalSince1970.isFinite, !ScreenshotTrayModel.expired(deadline:deadline,now:Date()) { scheduleRemoval(dir:dir,deadline:deadline) }
            else { try? FileManager.default.removeItem(at:dir) }
        }
    }
}
