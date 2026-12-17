import AppKit
import CoreGraphics
import Darwin
import ImageIO
import AVFoundation

// AppKit events, settings notifications and watcher callbacks all run on main.
final class ScreenshotTrayController {
    private struct DragFacts { let target: ScreenshotTrayModel.GestureTarget; let copy: ScreenshotCleanupModel.StagedCopy }
    private struct LiveItem {
        let id: UUID
        let url: URL
        let identity: ScreenshotTrayModel.FileIdentity
        var target: ScreenshotTrayModel.GestureTarget { .init(id:id,identity:identity,url:url) }
        var image: NSImage?
        let isRecording: Bool
        var screen: NSScreen
        var token=UUID()
        var enlarged=false
        var isVisible=false
    }
    private var presentedDisplayID: CGDirectDisplayID?
    private var placementFailure = false
    private(set) var placementStatus = "" {
        didSet {
            if oldValue != placementStatus {
                NotificationCenter.default.post(name:Notification.Name("VDScreenshotTrayMoveStatus"),object:nil,userInfo:["message":placementStatus])
            }
        }
    }
    private func updatePlacementStatus() {
        let failure = placementFailure ? "Couldn't remember that spot. " : ""
        guard Settings.screenshotTrayCorner == "custom",
              let saved=Settings.screenshotTrayCustomLocations.lastDisplay else { placementStatus=failure; return }
        if let screen=availableScreens().first(where:{ identity($0)==saved }) {
            placementStatus=failure + "Custom · " + screen.localizedName
        } else { placementStatus=failure + (mainScreen() == nil ? "Saved display unavailable; no displays available" : "Saved display unavailable; using saved position on Main display") }
    }
    private var moving=false
    private var pending: LiveItem?
    private var deferredLatest=false
    private var deadline: Date?
    private var moveTimer: Timer?
    private var outsideLocal: Any?
    private var outsideGlobal: Any?
    private var spaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var pendingLayout=false
    private var suppressHover=false
    private let panel = ScreenshotTrayPanel()
    private var watcher: ScreenshotWatcher?
    private var generation=UUID()
    private var reloadToken=UUID()
    private let imageLoader=DispatchQueue(label:"com.viddydictate.tray-latest",qos:.utility)
    private let stageWorker=DispatchQueue(label:"com.viddydictate.tray-stage",qos:.utility)
    private var stageToken=UUID()
    private var stageCancellation: ScreenshotTrayModel.StageCancellation?
    private var current: LiveItem?
    private var watermark=ScreenshotTrayModel.Watermark()
    private var observer: NSObjectProtocol?
    private var activeFolder = ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath) {
        didSet {
            guard oldValue != activeFolder else { return }
            NotificationCenter.default.post(name:Notification.Name("VDScreenshotFolderStatus"),object:nil)
        }
    }
    var watchedFolder: URL? { activeFolder }
    private var configuredFolder = ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath)
    private var hoverToken=UUID()
    private var lastDuration = Settings.screenshotTrayDurationSeconds
    private var lastCorner = Settings.screenshotTrayCorner
    private var escapeMonitor: Any?
    private var globalEscapeMonitor: Any?
    private var dragFacts: [UUID: DragFacts] = [:]
    private var cleanupLedger = ScreenshotCleanupModel.Ledger()
    var onAvailabilityChange: ((Bool) -> Void)?
    var onFolderStatus: ((Bool) -> Void)?
    init() {
        dispatchPrecondition(condition:.onQueue(.main))
        panel.onAction = { [weak self] action,target in self?.perform(action,target:target) }
        panel.onHover = { [weak self] in self?.hover($0) }
        panel.onDragEnded = { [weak self] id,point,operation,started in self?.dragEnded(id:id,point:point,operation:operation,started:started) }
        panel.onGestureInvalidated = { [weak self] in self?.cancelStage() }
        panel.onPlacement = { [weak self] action in
            guard let self else { return }
            if action == "move" { self.placeTrayNow(fromThumbnail:true) }
            else if action == "cancel" { self.endMove() }
            else if action == "settings" { (NSApp.delegate as? AppDelegate)?.showScreenshotTraySettings() }
            else if action == "custom", Settings.screenshotTrayCustomLocations.lastDisplay == nil { self.placeTrayNow(fromThumbnail:true) }
            else { self.endMove(); Settings.screenshotTrayCorner=action }
        }
        panel.onMoveDrop = { [weak self] in self?.dropMove() }
        panel.onMoveActivity = { [weak self] in self?.armMoveTimeout() }
        panel.onHoldEnded = { [weak self] in
            guard let self, !self.panel.interactionHeld else { return }
            if self.pendingLayout { self.relayout() }
            if self.deferredLatest, !self.moving { self.deferredLatest=false; self.showLatest() }
        }
        screenObserver=NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in self?.endMove(); self?.relayout() }
        spaceObserver=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.activeSpaceDidChangeNotification,object:nil,queue:.main) { [weak self] _ in self?.relayout() }
        sweepStagedCopies()
        escapeMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53, let self, self.moving { self.endMove(); return nil }
            if event.keyCode == 53, let self, let item=self.current, item.enlarged {
                self.dismiss(id:item.id,token:item.token); return nil
            }
            return event
        }
        // AppKit delivers global monitors on main; capture the gesture target here.
        globalEscapeMonitor=NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if event.keyCode == 53, let self, self.moving { self.endMove(); return }
            guard event.keyCode == 53, let self, let item=self.current, item.enlarged else { return }
            self.dismiss(id:item.id,token:item.token)
        }
        observer=NotificationCenter.default.addObserver(forName:Settings.didChange,object:nil,queue:.main) { [weak self] _ in self?.settingsChanged() }
        sync(); updatePlacementStatus()
    }
    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        if let globalEscapeMonitor { NSEvent.removeMonitor(globalEscapeMonitor) }
        stop()
    }
    func start() { sync() }
    func cancelPendingCleanupForTermination() { endMove(restore:false); cancelStage(); cleanupLedger.cancelAll(); dragFacts.removeAll() }
    func stop() {
        dispatchPrecondition(condition:.onQueue(.main))
        endMove(restore:false); pending=nil
        generation=UUID(); cleanupLedger.cancelAll(); dragFacts.removeAll(); panel.resetInteractions(); watcher?.stop(); watcher=nil
        retireCurrent(); watermark = .init()
    }
    func sync() {
        dispatchPrecondition(condition:.onQueue(.main))
        guard Settings.screenshotTrayEnabled else { stop(); activeFolder=ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath); return }
        guard let resolved=ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath) else {
            ScreenshotFolder.lastListingReadable=false
            stop(); activeFolder=nil; configuredFolder=nil
            onFolderStatus?(false)
            return
        }
        if watcher == nil || configuredFolder != resolved { installWatcher(at:resolved) }
    }
    func showLatest() {
        guard Settings.screenshotTrayEnabled else { deferredLatest=false; return }
        if moving || panel.interactionHeld { deferredLatest=true; return }
        guard let item=current, valid(item) else { retireCurrent(); return }
        if item.image != nil {
            let wasVisible=item.isVisible
            present(item)
            if !wasVisible { scheduleExpiry(id:item.id) }
            return
        }
        // A timed-out item keeps only its target. Reload bytes off main on demand.
        let target=item.target, isRecording=item.isRecording, epoch=generation, token=UUID()
        reloadToken=token
        imageLoader.async { [weak self] in
            var decoded: CGImage?
            if let file=ScreenshotTrayModel.OpenFile(url:target.url), file.identity==target.identity {
                if isRecording {
                    if case let .frame(frame,_) = ScreenshotRecordingThumbnail.load(url:target.url,file:file) { decoded=frame }
                } else if let data=file.readData(), let source=CGImageSourceCreateWithData(data as CFData,nil) {
                    decoded=CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
                }
            }
            let image=decoded
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation==epoch,self.reloadToken==token,self.current?.id==target.id else { return }
                guard let image,self.valid(target) else { self.retireCurrent(); return }
                guard Settings.screenshotTrayEnabled else { return }
                self.current?.image=NSImage(cgImage:image,size:.zero)
                if self.panel.interactionHeld { self.deferredLatest=true; return }
                if let item=self.current { self.present(item); self.scheduleExpiry(id:item.id) }
            }
        }
    }
    // Follow the adopted watch folder until sync installs the next one.
    func openFolder() {
        var isDirectory: ObjCBool = false
        guard let folder = activeFolder,
              FileManager.default.fileExists(atPath:folder.path,isDirectory:&isDirectory), isDirectory.boolValue else { return }
        NSWorkspace.shared.open(folder)
    }
    private func installWatcher(at url:URL) {
        stop(); configuredFolder=url
        ScreenshotFolder.lastListingReadable=nil
        activeFolder=url
        let token=generation, w=ScreenshotWatcher(folder:url)
        w.onImage={ [weak self] url,date,identity,image in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.arrived(url:url,date:date,identity:identity,image:image,isRecording:false)
        }
        w.onRecording={ [weak self] url,date,identity,image in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.arrived(url:url,date:date,identity:identity,image:image,isRecording:true)
        }
        w.onFolderChange={ [weak self] folder in
            guard let self, self.generation == token else { return }
            ScreenshotFolder.lastListingReadable=nil
            self.activeFolder=folder
            self.endMove(restore:false); self.pending=nil; self.panel.resetInteractions(); self.retireCurrent()
            self.watermark.resetForFolderChange()
        }
        w.onTick={ [weak self] in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.sync(); self.validateMovingImage()
        }
        w.onListing={ [weak self] reportedFolder,ok in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled,
                  reportedFolder == self.activeFolder else { return }
            ScreenshotFolder.lastListingReadable=ok; self.onFolderStatus?(ok)
            NotificationCenter.default.post(name:Notification.Name("VDScreenshotFolderStatus"),object:nil,userInfo:["readable":ok])
            if !ok { self.endMove(restore:false); self.pending=nil; self.retireCurrent() } else { self.validateMovingImage() }
        }
        watcher=w; w.start()
    }
    private func settingsChanged() {
        if lastCorner != Settings.screenshotTrayCorner { placementFailure=false }; updatePlacementStatus()
        if moving && (lastCorner != Settings.screenshotTrayCorner || !Settings.screenshotTrayEnabled || configuredFolder != ScreenshotFolder.resolve(custom:Settings.screenshotTrayFolderPath)) { endMove() }
        if !Settings.screenshotTrayCleanup || !Settings.screenshotTrayEnabled { cleanupLedger.cancelAll() }
        let durationChanged = lastDuration != Settings.screenshotTrayDurationSeconds
        lastDuration = Settings.screenshotTrayDurationSeconds
        sync()
        if durationChanged, !moving, let item=current { cancelExpiry(); if item.isVisible && !item.enlarged { scheduleExpiry(id:item.id) } }
        if lastCorner != Settings.screenshotTrayCorner {
            lastCorner=Settings.screenshotTrayCorner
            if let item=current, item.isVisible { present(item) }
        }
        if !Settings.screenshotTrayHoverEnlarge { hoverToken=UUID(); if let item=current { shrink(id:item.id) } }
    }
    private func arrived(url:URL,date:Date,identity:ScreenshotTrayModel.FileIdentity,image:CGImage,isRecording:Bool) {
        guard Settings.screenshotTrayEnabled, url.deletingLastPathComponent().standardizedFileURL == activeFolder?.standardizedFileURL,
              let screen=screenUnderPointer(),
              watermark.admit(birth:date,name:url.lastPathComponent) else { return }
        let item=LiveItem(id:UUID(),url:url,identity:identity,image:NSImage(cgImage:image,size:.zero),isRecording:isRecording,screen:screen)
        if moving { pending=item; return }
        reloadToken=UUID(); cancelExpiry(); hoverToken=UUID(); current=item
        present(item); scheduleExpiry(id:item.id)
    }
    private func valid(_ item:LiveItem) -> Bool { valid(item.target) }
    private func valid(_ item:ScreenshotTrayModel.GestureTarget) -> Bool { ScreenshotTrayModel.fileIdentity(at:item.url) == item.identity }
    private func frame(_ item:LiveItem) -> NSRect? {
        resolveArrivalScreen()
        guard let image=item.image else { return nil }
        let screens=availableScreens()
        guard !screens.isEmpty else { return nil }
        let screen=screens.first(where:{ screenID($0)==screenID(item.screen) }) ?? mainScreen()!
        if current?.id == item.id { current?.screen=screen }
        let f=screen.visibleFrame
        var size = item.enlarged ? ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:f.width,visibleHeight:f.height) : ScreenshotTrayModel.restSize(width:image.size.width,height:image.size.height)
        if ScreenshotTrayModel.position(Settings.screenshotTrayCorner) == .custom,
           let placement=ScreenshotTrayModel.customPlacement(size:ScreenshotTrayModel.restSize(width:image.size.width,height:image.size.height),locations:Settings.screenshotTrayCustomLocations,displays:displays()) {
            let rest=rect(placement.frame)
            if !item.enlarged { return rest }
            let visible=screens[placement.displayIndex].visibleFrame
            size=ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:visible.width,visibleHeight:visible.height)
            return NSRect(x:min(max(rest.midX-size.width/2,visible.minX),visible.maxX-size.width),y:min(max(rest.midY-size.height/2,visible.minY),visible.maxY-size.height),width:size.width,height:size.height)
        }
        let r=ScreenshotTrayModel.placement(size:size,visible:.init(x:f.minX,y:f.minY,width:f.width,height:f.height),corner:ScreenshotTrayModel.corner(Settings.screenshotTrayCorner))
        return NSRect(x:r.x,y:r.y,width:r.width,height:r.height)
    }
    private func present(_ item:LiveItem) {
        guard Settings.screenshotTrayEnabled, !moving, current?.id==item.id, let image=item.image else { return }
        // Visibility is presentation intent, retained across holds and missing screens.
        current?.isVisible=true
        if panel.interactionHeld { pendingLayout=true; return }
        guard let rect=frame(item) else { panel.orderOut(nil); return }
        presentedDisplayID=presentationDisplay(item).map { screenID($0) }
        panel.show(image:image,target:item.target,frame:rect,isRecording:item.isRecording); current?.isVisible=true; onAvailabilityChange?(true)
    }
    private func screenUnderPointer()->NSScreen? { let p=NSEvent.mouseLocation; return availableScreens().first(where:{$0.frame.contains(p)}) ?? NSScreen.main }
    private func scheduleExpiry(id:UUID, restoring savedDeadline:Date? = nil) {
        guard current?.id == id else { return }
        cancelExpiry()
        let seconds=savedDeadline.map { max(0,$0.timeIntervalSinceNow) } ?? TimeInterval(Settings.screenshotTrayDurationSeconds)
        if let savedDeadline, savedDeadline <= Date() { expire(id:id); return }
        guard seconds>0, let token=current?.token else { return }
        deadline=savedDeadline ?? Date().addingTimeInterval(seconds)
        let epoch=generation
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds) { [weak self] in
            guard let self, self.generation==epoch, self.current?.id==id, self.current?.token==token, self.current?.enlarged == false else { return }
            guard !self.moving else { return }
            self.expire(id:id)
        }
    }
    private func expire(id:UUID) {
        guard current?.id==id else { return }
        cancelExpiry(); current?.isVisible=false; current?.image=nil; hoverToken=UUID()
        panel.clearDisplay(); panel.orderOut(nil); onAvailabilityChange?(true)
    }
    private func validateMovingImage() {
        if moving, let item=current, !valid(item) { panel.clearDisplay() }
    }
    private func cancelExpiry() { current?.token=UUID(); deadline=nil }
    private func dismiss(id:UUID,token:UUID) { guard current?.id==id,current?.token==token else { return }; retireCurrent() }
    private func retireCurrent() {
        reloadToken=UUID(); cancelExpiry(); hoverToken=UUID(); current=nil; panel.clearDisplay(); panel.orderOut(nil); onAvailabilityChange?(false)
        // Keep the ordering watermark until this watch session ends.
    }
    private func hover(_ inside:Bool) {
        hoverToken=UUID()
        if !inside { suppressHover=false }
        guard !moving, !suppressHover, Settings.screenshotTrayHoverEnlarge, let item=current, item.isVisible else { return }
        let token=hoverToken, epoch=generation, id=item.id
        DispatchQueue.main.asyncAfter(deadline:.now()+(inside ? 0.15 : 0.2)) { [weak self] in
            guard let self, self.generation==epoch, self.hoverToken==token, self.current?.id==id else { return }
            if inside { self.enlarge(id:id) } else { self.shrink(id:id) }
        }
    }
    private func enlarge(id:UUID) {
        guard !panel.interactionHeld, !moving, var item=current,item.id==id,item.isVisible,!item.enlarged,valid(item) else { return }
        cancelExpiry(); item.token=current!.token; item.enlarged=true; current=item
        if let rect=frame(item) { panel.resize(frame:rect,animated:true) }
    }
    private func shrink(id:UUID) {
        guard var item=current,item.id==id,item.enlarged else { return }
        if panel.interactionHeld { pendingLayout=true; return }
        item.enlarged=false; current=item
        if let rect=frame(item) { panel.resize(frame:rect,animated:true) }
        scheduleExpiry(id:id)
    }
    private func perform(_ action:String,target item:ScreenshotTrayModel.GestureTarget) {
        dispatchPrecondition(condition:.onQueue(.main))
        guard !moving else { return }
        let id=item.id
        if action == "dismiss" { if current?.id == id { retireCurrent() }; return }
        guard valid(item) else { if action == "drag" { Log.write("screenshot tray: refused drag for missing or replaced item") }; if current?.id == id { retireCurrent() }; return }
        switch action {
        case "open": NSWorkspace.shared.open(item.url)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([item.url])
        case "trash": do {
            // Last operation before Trash: recheck the recorded identity. macOS offers no
            // fd-based Trash API; replacement inside this single trashItem call remains possible.
            guard valid(item) else { Log.write("screenshot tray: refused Trash for replaced item"); return }
            try FileManager.default.trashItem(at:item.url,resultingItemURL:nil); if current?.id == id { retireCurrent() } } catch { Log.write("screenshot tray: could not move item to Trash") }
        case "copyPath": SyntheticPasteboard.write(item.url.path)
        case "copyFile": SyntheticPasteboard.writeURLs([item.url])
        case "copyImage": if let file=ScreenshotTrayModel.OpenFile(url:item.url), file.identity == item.identity, let data=file.readData(), let image=NSImage(data:data), let tiff=image.tiffRepresentation, let rep=NSBitmapImageRep(data:tiff), let png=rep.representation(using:.png,properties:[:]), valid(item) { SyntheticPasteboard.writePNG(png) }
        case "drag": stage(item)
        default: break
        }
    }
    private func availableScreens() -> [NSScreen] {
        // Mirrored safe areas have one active representative, preferring CG main.
        let sorted=NSScreen.screens.sorted { screenID($0)==CGMainDisplayID() && screenID($1) != CGMainDisplayID() }
        var result: [NSScreen]=[]
        for screen in sorted where !result.contains(where:{ $0.visibleFrame == screen.visibleFrame }) { result.append(screen) }
        return result
    }
    private func screenID(_ screen:NSScreen) -> CGDirectDisplayID { (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    private func identity(_ screen:NSScreen) -> UUID? {
        guard let uuid=CGDisplayCreateUUIDFromDisplayID(screenID(screen))?.takeRetainedValue() else { return nil }
        return UUID(uuidString:CFUUIDCreateString(nil,uuid) as String)
    }
    private func mainScreen() -> NSScreen? { availableScreens().first { screenID($0)==CGMainDisplayID() } ?? availableScreens().first }
    private func modelRect(_ r:NSRect) -> ScreenshotTrayModel.Rect { .init(x:r.minX,y:r.minY,width:r.width,height:r.height) }
    private func rect(_ r:ScreenshotTrayModel.Rect) -> NSRect { NSRect(x:r.x,y:r.y,width:r.width,height:r.height) }
    private func displays() -> [ScreenshotTrayModel.Display] { availableScreens().map { .init(identity:identity($0),visible:modelRect($0.visibleFrame),frame:modelRect($0.frame),isMain:screenID($0)==CGMainDisplayID()) } }
    func placeTrayNow(on screen:NSScreen? = nil) { placeTrayNow(on:screen,fromThumbnail:false) }
    private func placeTrayNow(on screen:NSScreen? = nil, fromThumbnail:Bool) {
        guard !moving, !panel.externalDrag else { return }
        reloadToken=UUID(); cancelStage(); cleanupLedger.cancelAll(); hoverToken=UUID(); panel.resetInteractions()
        if current?.enlarged == true { current?.enlarged=false }
        let size=current.flatMap { $0.isVisible ? $0.image : nil }.map { ScreenshotTrayModel.restSize(width:$0.size.width,height:$0.size.height) } ?? .init(width:72,height:72)
        var start=fromThumbnail ? current.flatMap { $0.isVisible ? frame($0) : nil } : nil
        if start == nil {
            let locations=Settings.screenshotTrayCustomLocations
            let placement=ScreenshotTrayModel.customPlacement(size:size,locations:locations,displays:displays())
            if let placement { start=rect(placement.frame) }
            else if let screen=screen ?? mainScreen() { start=rect(ScreenshotTrayModel.customFrame(size:size,visible:modelRect(screen.visibleFrame),point:.init(u:1,v:0))) }
        }
        guard let start else { return }
        if let item=current, (!item.isVisible || !valid(item)) { panel.clearDisplay() }
        moving=true; panel.setFrame(start,display:true); panel.setMoving(true); panel.orderFrontRegardless(); suppressHover=true
        outsideLocal=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] event in
            if let self, event.window !== self.panel { self.endMove() }; return event
        }
        outsideGlobal=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] _ in self?.endMove() }
        armMoveTimeout()
    }
    private func armMoveTimeout() {
        moveTimer?.invalidate()
        moveTimer=Timer.scheduledTimer(withTimeInterval:15,repeats:false) { [weak self] _ in
            guard let self else { return }; if self.panel.moveHeld { self.armMoveTimeout() } else { self.endMove() }
        }
    }
    private func dropMove() {
        guard moving else { return }
        let rest=modelRect(panel.frame), pointer=NSEvent.mouseLocation, screens=availableScreens()
        let index=ScreenshotTrayModel.dropDisplay(rest:rest,pointer:.init(x:pointer.x,y:pointer.y,width:0,height:0),displays:displays())
        var success=false
        // End the session before the synchronous Settings notification can reenter it.
        if let index, screens.indices.contains(index), let id=identity(screens[index]), let point=ScreenshotTrayModel.inverseDrop(rest:rest,visible:modelRect(screens[index].visibleFrame),display:id) {
            moving=false
            success=Settings.commitScreenshotTrayPosition(display:id,point:point)
            moving=true
        }
        endMove()
        placementFailure = !success; updatePlacementStatus()
    }
    private func endMove(restore:Bool = true) {
        guard moving else { return }
        moving=false; moveTimer?.invalidate(); moveTimer=nil
        if let outsideLocal { NSEvent.removeMonitor(outsideLocal) }; outsideLocal=nil
        if let outsideGlobal { NSEvent.removeMonitor(outsideGlobal) }; outsideGlobal=nil
        panel.setMoving(false)
        panel.orderOut(nil)
        guard restore, Settings.screenshotTrayEnabled else {
            pending=nil; deferredLatest=false; panel.clearDisplay(); updatePlacementStatus(); return
        }
        let newest=pending; pending=nil
        if let newest, Settings.screenshotTrayEnabled, valid(newest) { current=newest; present(newest); scheduleExpiry(id:newest.id) }
        else if let item=current, valid(item), item.isVisible, Settings.screenshotTrayEnabled {
            if let deadline, deadline <= Date() { expire(id:item.id) }
            else {
                let savedDeadline=deadline
                present(item)
                scheduleExpiry(id:item.id,restoring:savedDeadline)
            }
        } else { panel.clearDisplay(); panel.orderOut(nil); if let item=current, !valid(item) { retireCurrent() } }
        suppressHover=panel.isVisible && panel.frame.contains(NSEvent.mouseLocation)
        updatePlacementStatus()
        if deferredLatest { deferredLatest=false; showLatest() }
    }
    // Resolve retained corner authority even while hidden; reconnect must not undo fallback.
    private func resolveArrivalScreen() {
        guard let item=current, !availableScreens().contains(where:{ screenID($0)==screenID(item.screen) }),
              let fallback=mainScreen() else { return }
        current?.screen=fallback
    }
    private func presentationDisplay(_ item:LiveItem) -> NSScreen? {
        let screens=availableScreens()
        if Settings.screenshotTrayCorner == "custom",
           let placement=ScreenshotTrayModel.customPlacement(size:.init(width:72,height:72),locations:Settings.screenshotTrayCustomLocations,displays:displays()) {
            return screens[placement.displayIndex]
        }
        return screens.first { screenID($0)==screenID(item.screen) } ?? mainScreen()
    }
    private func relayout() {
        updatePlacementStatus(); resolveArrivalScreen()
        if panel.interactionHeld {
            pendingLayout=true
            if let presentedDisplayID, !availableScreens().contains(where:{ screenID($0)==presentedDisplayID }) { panel.orderOut(nil) }
            return
        }
        pendingLayout=false
        if availableScreens().isEmpty { panel.orderOut(nil); return }
        guard var item=current, item.isVisible else { return }
        if item.enlarged {
            item.enlarged=false; current=item
            present(item); scheduleExpiry(id:item.id)
        } else { present(item) }
    }
    private func stage(_ item:ScreenshotTrayModel.GestureTarget) {
        cancelStage()
        guard let gestureID=panel.stageGestureID(for:item.id) else { return }
        let token=UUID(), epoch=generation, cancellation=ScreenshotTrayModel.StageCancellation()
        stageToken=token
        stageCancellation=cancellation
        stageWorker.async { [weak self] in
            let staged=Self.makeStage(item,cancellation:cancellation)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation==epoch, self.stageToken==token, !cancellation.isCancelled,
                      self.current?.id==item.id, self.current?.isVisible==true,
                      let staged else {
                    if let staged { Self.discardStage(staged.copy.url) }
                    Log.write("screenshot tray: drag staging failed or superseded")
                    return
                }
                self.dragFacts[item.id]=DragFacts(target:item,copy:staged.copy)
                guard self.panel.startDragging(staged:staged.copy.url,id:item.id,gestureID:gestureID) else {
                    self.dragFacts.removeValue(forKey:item.id)
                    Self.discardStage(staged.copy.url)
                    Log.write("screenshot tray: drag staging superseded by gesture")
                    return
                }
                self.scheduleRemoval(dir:staged.copy.url.deletingLastPathComponent(),deadline:staged.deadline)
            }
        }
    }
    private func cancelStage() { stageCancellation?.cancel(); stageCancellation=nil; stageToken=UUID() }
    private static func discardStage(_ url:URL) { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }
    private static func makeStage(_ item:ScreenshotTrayModel.GestureTarget,cancellation:ScreenshotTrayModel.StageCancellation)->(copy:ScreenshotCleanupModel.StagedCopy,deadline:Date)? {
        guard !cancellation.isCancelled, let file=ScreenshotTrayModel.OpenFile(url:item.url), file.identity == item.identity else { return nil }
        let before=ScreenshotCleanupModel.Snapshot(file)
        let bundle=Bundle.main.bundleIdentifier ?? "com.viddydictate.app", dragID=UUID(), dir=ScreenshotTrayModel.dragDirectory(home:FileManager.default.homeDirectoryForCurrentUser,bundleID:bundle,id:dragID), target=dir.appendingPathComponent(item.url.lastPathComponent), sidecar=dir.appendingPathComponent(".deadline")
        do {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            guard file.copyChunks(to:target,sourceURL:item.url,cancelled:{ cancellation.isCancelled }) else {
                try? FileManager.default.removeItem(at:dir); return nil
            }
            try FileManager.default.setAttributes([.modificationDate:file.modified],ofItemAtPath:target.path)
            let after=ScreenshotTrayModel.OpenFile(url:item.url).map { ScreenshotCleanupModel.Snapshot($0) }
            // copyChunks already verified the bytes against the source. Later source
            // observations only decide whether cleanup may remove the original.
            guard !cancellation.isCancelled, let byteCount=Int(exactly:file.size),
                  let copy=ScreenshotCleanupModel.verifiedCopy(at:target,byteCount:byteCount,before:before,after:after) else {
                try? FileManager.default.removeItem(at:dir); return nil
            }
            let deadline=ScreenshotTrayModel.sidecarDeadline(Date())
            let size=String(file.size), modified=String(file.modified.timeIntervalSince1970)
            try "\(deadline.timeIntervalSince1970)\n\(size)\n\(modified)".write(to:sidecar,atomically:true,encoding:.utf8)
            guard !cancellation.isCancelled else { try? FileManager.default.removeItem(at:dir); return nil }
            return (copy,deadline)
        } catch { try? FileManager.default.removeItem(at:dir); return nil }
    }
    private func dragEnded(id:UUID,point:NSPoint,operation:NSDragOperation,started:Date) {
        guard let facts=dragFacts.removeValue(forKey:id), Settings.screenshotTrayCleanup, Settings.screenshotTrayEnabled,
              let now=ScreenshotTrayModel.OpenFile(url:facts.target.url) else { return }
        let appRects=NSApp.windows.filter { $0.isVisible }.map { $0.frame }.map { ScreenshotCleanupModel.Rect(x:$0.minX,y:$0.minY,width:$0.width,height:$0.height) }
        let evidence=ScreenshotCleanupModel.Evidence(itemID:id,operation:operation == .copy ? .copy : .none,trigger:.drag,
            endpoint:.init(x:point.x,y:point.y),visibleViddyWindows:appRects,
            identityAtDisplay:.init(inode:facts.target.identity.inode,birth:facts.target.identity.birth),identityBeforeStage:facts.copy.before.identity,
            identityAfterStage:facts.copy.after?.identity,identityAtDrop:.init(inode:now.identity.inode,birth:now.identity.birth),
            sizeBeforeStage:facts.copy.before.size,sizeAfterStage:facts.copy.after?.size,sizeAtDrop:now.size,
            modifiedBeforeStage:facts.copy.before.modified,modifiedAfterStage:facts.copy.after?.modified,modifiedAtDrop:now.modified,
            dragStarted:started,cleanupEnabled:Settings.screenshotTrayCleanup,trayEnabled:Settings.screenshotTrayEnabled)
        guard ScreenshotCleanupModel.shouldArm(evidence), let pending=cleanupLedger.arm(id,at:.now()) else { return }
        DispatchQueue.main.asyncAfter(deadline:pending.deadline) { [weak self] in
            guard let self,self.cleanupLedger.takeDue(id,token:pending.token,now:.now(),cleanupEnabled:Settings.screenshotTrayCleanup,trayEnabled:Settings.screenshotTrayEnabled),
                  self.valid(facts.target),
                  let final=ScreenshotTrayModel.OpenFile(url:facts.target.url),
                  final.identity.inode==facts.copy.before.identity.inode,final.identity.birth==facts.copy.before.identity.birth,
                  final.size==facts.copy.before.size,final.modified==facts.copy.before.modified,
                  self.cleanupLedger.markRequested(id) else { return }
            do { try FileManager.default.trashItem(at:facts.target.url,resultingItemURL:nil); if self.current?.id==id { self.retireCurrent() } }
            catch { Log.write("screenshot tray: automatic cleanup could not move item to Trash") }
        }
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
