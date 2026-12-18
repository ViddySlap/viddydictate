import AppKit
import CoreGraphics
import Darwin
import ImageIO
import AVFoundation

// AppKit effects and payloads only; ScreenshotTrayStateMachine owns coordination.
final class ScreenshotTrayController {
    private typealias Machine = ScreenshotTrayStateMachine
    private struct DragFacts { let target: ScreenshotTrayModel.GestureTarget; let copy: ScreenshotCleanupModel.StagedCopy }
    private struct LiveItem {
        let id: UUID
        let url: URL
        let identity: ScreenshotTrayModel.FileIdentity
        var target: ScreenshotTrayModel.GestureTarget { .init(id:id,identity:identity,url:url) }
        var image: NSImage?
        let isRecording: Bool
    }
    private var machine = Machine.State()
    private var items: [UUID: LiveItem] = [:]
    private var recoveredOrigin: [UUID: UUID] = [:]
    // Retirement prunes the map before recovery; keep the pending slot's ancestry.
    private var resumeOrigin: UUID?
    private var resume: LiveItem?
    private var resumeListingSeen = false
    private var current: LiveItem? { machine.displayed.flatMap { items[$0.id] } }
    // This queue serializes effects that synchronously call back (Settings/NSMenu).
    private var events: [Machine.Event] = []
    private var processingEvents = false
    private var expiryTimer: Timer?
    private var moveTimer: Timer?
    private var outsideLocal: Any?
    private var outsideGlobal: Any?
    private var dropCandidate: (UUID, ScreenshotTrayModel.CustomPoint)?
    private var presentedRestFrame: NSRect?
    private var presentedEnlarged = false
    private var moveRestSize = ScreenshotTrayModel.Size(width:72,height:72)
    private var spaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private let panel = ScreenshotTrayPanel()
    private var watcher: ScreenshotWatcher?
    private var generation=UUID()
    private let imageLoader=DispatchQueue(label:"com.viddydictate.tray-latest",qos:.utility)
    private let stageWorker=DispatchQueue(label:"com.viddydictate.tray-stage",qos:.utility)
    private var stageToken=UUID()
    private var stageCancellation: ScreenshotTrayModel.StageCancellation?
    private var watermark=ScreenshotTrayModel.Watermark()
    private var observer: NSObjectProtocol?
    private var activeFolder = ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath) {
        didSet {
            guard oldValue != activeFolder else { return }
            NotificationCenter.default.post(name:Notification.Name("VDScreenshotFolderStatus"),object:nil)
        }
    }
    var watchedFolder: URL? { activeFolder }
    private var lastCustomLocations = Settings.screenshotTrayCustomLocations
    private var lastCorner = Settings.screenshotTrayCorner
    private var escapeMonitor: Any?
    private var globalEscapeMonitor: Any?
    private var dragFacts: [UUID: DragFacts] = [:]
    private var cleanupLedger = ScreenshotCleanupModel.Ledger()
    private var placementFailure = false
    private(set) var placementStatus = "" {
        didSet {
            if oldValue != placementStatus {
                NotificationCenter.default.post(name:Notification.Name("VDScreenshotTrayMoveStatus"),object:nil,userInfo:["message":placementStatus])
            }
        }
    }
    var onAvailabilityChange: ((Bool) -> Void)?
    var onFolderStatus: ((Bool) -> Void)?

    init() {
        dispatchPrecondition(condition:.onQueue(.main))
        machine.enabled=Settings.screenshotTrayEnabled
        machine.duration=TimeInterval(Settings.screenshotTrayDurationSeconds)
        machine.hoverEnabled=Settings.screenshotTrayHoverEnlarge
        panel.onAction = { [weak self] action,target in self?.perform(action,target:target) }
        panel.onHover = { [weak self] inside in self?.send(inside ? .hoverEntered : .hoverExited) }
        panel.onDragEnded = { [weak self] id,point,operation,started in self?.dragEnded(id:id,point:point,operation:operation,started:started) }
        panel.onGestureInvalidated = { [weak self] in self?.cancelStage() }
        panel.onHoldChanged = { [weak self] kind,held in
            guard let self else { return }
            if !held { self.validateItems() }
            self.send(held ? .holdBegan(kind) : .holdEnded(kind))
        }
        panel.onPlacement = { [weak self] action in
            guard let self else { return }
            if action == "move" { self.placeTrayNow(fromThumbnail:true) }
            else if action == "cancel" { self.endMove() }
            else if action == "settings" { (NSApp.delegate as? AppDelegate)?.showScreenshotTraySettings() }
            else if action == "custom", Settings.screenshotTrayCustomLocations.lastDisplay == nil { self.placeTrayNow(fromThumbnail:true) }
            else { self.endMove(); Settings.screenshotTrayCorner=action }
        }
        panel.movePreview = { [weak self] proposal,pointer in
            guard let self else { return proposal }
            self.updatePanelLevel()
            guard let preview=ScreenshotTrayModel.movePreview(proposal:self.modelRect(proposal),
                pointer:.init(x:pointer.x,y:pointer.y,width:0,height:0),size:self.moveRestSize,displays:self.displays()) else { return proposal }
            self.moveDestination=preview.displayIndex
            return self.rect(preview.frame)
        }
        panel.onMoveDrop = { [weak self] in self?.dropMove() }
        panel.onMoveActivity = { [weak self] dragging in self?.send(dragging ? .moveDragged : .pointerActivity) }
        screenObserver=NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in self?.displaysChanged() }
        spaceObserver=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.activeSpaceDidChangeNotification,object:nil,queue:.main) { [weak self] _ in self?.send(.layoutRequested) }
        sweepStagedCopies()
        escapeMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            if self.machine.move != nil { self.endMove(); return nil }
            if self.machine.enlarged { self.retireCurrent(); return nil }
            return event
        }
        globalEscapeMonitor=NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard event.keyCode == 53, let self else { return }
            if self.machine.move != nil { self.endMove() }
            else if self.machine.enlarged { self.retireCurrent() }
        }
        observer=NotificationCenter.default.addObserver(forName:Settings.didChange,object:nil,queue:.main) { [weak self] _ in self?.settingsChanged() }
        displaysChanged(); sync(); updatePlacementStatus()
    }
    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        if let globalEscapeMonitor { NSEvent.removeMonitor(globalEscapeMonitor) }
        stop()
    }
    private func send(_ action: Machine.Action) {
        dispatchPrecondition(condition:.onQueue(.main))
        switch action {
        case .arrival, .dismiss, .showLatest, .moveRequested, .folderChanged, .watchingDisabled:
            resume=nil; resumeListingSeen=false
        case let .settingsChanged(enabled,duration,_):
            if !enabled || machine.duration != max(0,duration) { resume=nil; resumeListingSeen=false }
        default: break
        }
        events.append(.init(action:action,now:ProcessInfo.processInfo.systemUptime))
        guard !processingEvents else { return }
        processingEvents=true
        defer { processingEvents=false }
        while !events.isEmpty {
            let event=events.removeFirst()
            let (next,effects)=Machine.reduce(machine,event)
            machine=next
            for effect in effects { apply(effect) }
            // Expired items retain metadata for Show latest, but release decoded images.
            if let item=machine.displayed, !item.hasImage { items[item.id]?.image=nil }
            onAvailabilityChange?(machine.enabled && machine.displayed?.valid == true)
        }
    }
    private func apply(_ effect: Machine.Effect) {
        switch effect {
        case let .present(id, screenID):
            guard let item=items[id], let image=item.image,
                  let screen=availableScreens().first(where:{ self.screenID($0)==screenID }),
                  let frame=frame(item,on:screen,enlarged:machine.enlarged) else { return }
            updatePanelLevel()
            presentedRestFrame=self.frame(item,on:screen,enlarged:false)
            if panel.displayedItemID == id {
                // Relayout/hover preserves the canvas's close-button and click state.
                panel.resize(frame:frame,animated:machine.enlarged || presentedEnlarged); panel.orderFrontRegardless()
            } else { panel.show(image:image,target:item.target,frame:frame,isRecording:item.isRecording) }
            presentedEnlarged=machine.enlarged
        case .hideTile:
            panel.orderOut(nil)
            if !machine.visible { panel.clearDisplay() }
        case .showTile: panel.clearDisplay()
        case let .rememberForResume(id): resume=items[id]; resumeListingSeen=false; resumeOrigin=recoveredOrigin[id] ?? id
        case let .log(message): Log.write(message)
        case let .retire(id):
            items.removeValue(forKey:id)
            recoveredOrigin.removeValue(forKey:id)
            if machine.rendered == nil { panel.clearDisplay() }
        case .cancelExpiry: expiryTimer?.invalidate(); expiryTimer=nil
        case let .startExpiry(token,seconds):
            expiryTimer?.invalidate()
            let timer=Timer(timeInterval:seconds,repeats:false) { [weak self] _ in self?.send(.expiryFired(token)) }
            expiryTimer=timer
            RunLoop.main.add(timer,forMode:.common)
        case let .beginMove(origin): beginMove(origin)
        case .endMove:
            moveTimer?.invalidate(); moveTimer=nil
            if let outsideLocal { NSEvent.removeMonitor(outsideLocal) }; outsideLocal=nil
            if let outsideGlobal { NSEvent.removeMonitor(outsideGlobal) }; outsideGlobal=nil
            applyLevelFromSelection()
            panel.setMoving(false); panel.orderOut(nil)
            validateItems()
            send(.moveEnded)
            updatePlacementStatus()
        case .startWiggle: panel.startWiggle()
        case .stopWiggle: panel.stopWiggle()
        case .commitCustom:
            if let (id,point)=dropCandidate { _=Settings.commitScreenshotTrayPosition(display:id,point:point) }
            dropCandidate=nil
        case let .postStatus(message): placementFailure = !message.isEmpty; updatePlacementStatus()
        case .invalidateWork:
            cancelStage(); cleanupLedger.cancelAll(); panel.resetInteractions()
        case let .resumeHover(token,seconds):
            let timer=Timer(timeInterval:seconds,repeats:false) { [weak self] _ in
                guard let self, self.machine.hoverSerial == token else { return }
                self.validateItems()
                let inside=self.panel.isVisible && self.panel.tileFrame.contains(NSEvent.mouseLocation)
                if inside != self.machine.pointerInside { self.send(inside ? .hoverEntered : .hoverExited) }
                self.send(.hoverElapsed(token))
            }
            RunLoop.main.add(timer,forMode:.common)
        case let .reload(id,token): reload(id:id,token:token)
        case let .armIdle(token,seconds):
            moveTimer?.invalidate()
            let timer=Timer(timeInterval:seconds,repeats:false) { [weak self] _ in self?.send(.idleFired(token,buttonsHeld:NSEvent.pressedMouseButtons != 0)) }
            moveTimer=timer
            RunLoop.main.add(timer,forMode:.common)
        }
    }
    func start() { sync() }
    func cancelPendingCleanupForTermination() { send(.folderChanged); cancelStage(); cleanupLedger.cancelAll(); dragFacts.removeAll() }
    func stop() {
        dispatchPrecondition(condition:.onQueue(.main))
        resume=nil; resumeListingSeen=false
        send(.folderChanged)
        generation=UUID(); cleanupLedger.cancelAll(); panel.resetInteractions(); watcher?.stop(); watcher=nil
        Machine.resetWatcherEvidence(watermark:&watermark,dragFacts:&dragFacts)
    }
    func sync() {
        dispatchPrecondition(condition:.onQueue(.main))
        // Disabled placement is independent of watcher service state. A false-to-false
        // Settings notification must not retire its neutral tile.
        guard Settings.screenshotTrayEnabled else {
            if Machine.watcherTransition(installed:watcher?.folder,requested:nil) == .retire { send(.folderChanged) }
            send(.watchingDisabled)
            panel.resetInteractions(); generation=UUID(); cancelStage(); cleanupLedger.cancelAll()
            Machine.resetWatcherEvidence(watermark:&watermark,dragFacts:&dragFacts)
            watcher?.stop(); watcher=nil
            activeFolder=ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath)
            return
        }
        guard let resolved=ScreenshotFolder.resolve(custom: Settings.screenshotTrayFolderPath) else {
            ScreenshotFolder.lastListingReadable=false
            if watcher != nil { stop() }
            activeFolder=nil; onFolderStatus?(false)
            return
        }
        if Machine.watcherTransition(installed:watcher?.folder,requested:resolved) != .unchanged { installWatcher(at:resolved) }
    }
    func showLatest() { resume=nil; resumeListingSeen=false; validateItems(); send(.showLatest) }
    private func reload(id:UUID,token:UInt64) {
        guard let item=items[id] else { return }
        let target=item.target, isRecording=item.isRecording, epoch=generation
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
                guard let self,self.generation==epoch,self.machine.reloading==token,self.machine.reloadSerial==token,self.machine.displayed?.id==id else { return }
                let valid=self.valid(target)
                if let image, valid { self.items[id]?.image=NSImage(cgImage:image,size:.zero) }
                self.send(.reloadCompleted(id,token,valid:valid,hasImage:image != nil))
            }
        }
    }
    func openFolder() {
        var isDirectory: ObjCBool = false
        guard let folder = activeFolder,
              FileManager.default.fileExists(atPath:folder.path,isDirectory:&isDirectory), isDirectory.boolValue else { return }
        NSWorkspace.shared.open(folder)
    }
    private func installWatcher(at url:URL) {
        if Machine.watcherTransition(installed:watcher?.folder,requested:url) == .replace { stop() }
        generation=UUID()
        ScreenshotFolder.lastListingReadable=nil; activeFolder=url
        let token=generation, w=ScreenshotWatcher(folder:url)
        w.onImage={ [weak self] url,date,identity,image in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.arrived(url:url,date:date,identity:identity,image:image,isRecording:false)
        }
        w.onRecording={ [weak self] url,date,identity,image in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.arrived(url:url,date:date,identity:identity,image:image,isRecording:true)
        }
        w.onFolderChange={ [weak self] folder,retiring in
            guard let self, self.generation == token else { return }
            ScreenshotFolder.lastListingReadable=nil; self.activeFolder=folder
            if retiring {
                self.send(.folderChanged); self.panel.resetInteractions(); self.watermark.resetForFolderChange()
            }
        }
        w.onTick={ [weak self] in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled else { return }
            self.sync()
            if self.resumeListingSeen, self.tryResume() { return }
            self.validateItems()
        }
        w.onListing={ [weak self] reportedFolder,ok in
            guard let self, self.generation == token, Settings.screenshotTrayEnabled, reportedFolder == self.activeFolder else { return }
            ScreenshotFolder.lastListingReadable=ok; self.onFolderStatus?(ok)
            NotificationCenter.default.post(name:Notification.Name("VDScreenshotFolderStatus"),object:nil,userInfo:["readable":ok])
            if ok {
                if self.resume != nil { self.resumeListingSeen=true }
                if self.tryResume() { return }
                self.validateItems()
            } else { self.send(.listingFailed) }
        }
        watcher=w; w.start()
    }
    private func tryResume() -> Bool {
        guard machine.holds.isEmpty, machine.move == nil, let retained=resume else { return false }
        resume=nil; resumeListingSeen=false
        guard Settings.screenshotTrayDurationSeconds == 0,
              retained.image != nil,
              retained.url.deletingLastPathComponent().standardizedFileURL == activeFolder?.standardizedFileURL,
              valid(retained) else { return false }
        let item=LiveItem(id:UUID(),url:retained.url,identity:retained.identity,image:retained.image,isRecording:retained.isRecording)
        recoveredOrigin[item.id] = recoveredOrigin[retained.id] ?? resumeOrigin ?? retained.id
        items[item.id]=item
        send(.arrival(.init(id:item.id,screen:screenUnderPointer().map { screenID($0) })))
        return true
    }
    private func settingsChanged() {
        if !Settings.screenshotTrayEnabled || machine.duration != TimeInterval(Settings.screenshotTrayDurationSeconds) { resume=nil; resumeListingSeen=false }
        if lastCorner != Settings.screenshotTrayCorner {
            placementFailure=false; send(.positionChanged(custom:resolvedCustomScreen())); lastCorner=Settings.screenshotTrayCorner
            applyLevelFromSelection()
        }
        send(.settingsChanged(enabled:Settings.screenshotTrayEnabled,duration:TimeInterval(Settings.screenshotTrayDurationSeconds),hover:Settings.screenshotTrayHoverEnlarge))
        if !Settings.screenshotTrayCleanup || !Settings.screenshotTrayEnabled { cleanupLedger.cancelAll() }
        sync()
        let locations=Settings.screenshotTrayCustomLocations
        if Machine.placementChanged(previous:lastCustomLocations,current:locations) {
            lastCustomLocations=locations
            send(.placementChanged(custom:resolvedCustomScreen()))
        }
        updatePlacementStatus()
    }
    private func arrived(url:URL,date:Date,identity:ScreenshotTrayModel.FileIdentity,image:CGImage,isRecording:Bool) {
        resume=nil; resumeListingSeen=false
        guard Settings.screenshotTrayEnabled, url.deletingLastPathComponent().standardizedFileURL == activeFolder?.standardizedFileURL,
              watermark.admit(birth:date,name:url.lastPathComponent) else { return }
        let item=LiveItem(id:UUID(),url:url,identity:identity,image:NSImage(cgImage:image,size:.zero),isRecording:isRecording)
        items[item.id]=item
        send(.arrival(.init(id:item.id,screen:screenUnderPointer().map { screenID($0) })))
    }
    private func valid(_ item:LiveItem) -> Bool { valid(item.target) }
    private func valid(_ item:ScreenshotTrayModel.GestureTarget) -> Bool { ScreenshotTrayModel.fileIdentity(at:item.url) == item.identity }
    private func validateItems() {
        let observations=Machine.observeValidity(machine) { id in
            items[id].map { valid($0) } ?? false
        }
        for id in [machine.displayed?.id,machine.pending?.id].compactMap({ $0 }) {
            if let result=observations[id] { send(.validity(id,result)) }
        }
    }
    private func retireCurrent() { send(.dismiss) }
    private func frame(_ item:LiveItem,on screen:NSScreen,enlarged:Bool) -> NSRect? {
        guard let image=item.image else { return nil }
        let f=screen.visibleFrame
        let restSize=ScreenshotTrayModel.restSize(width:image.size.width,height:image.size.height)
        if Settings.screenshotTrayCorner == "custom",
           let placement=ScreenshotTrayModel.customPlacement(size:restSize,locations:Settings.screenshotTrayCustomLocations,displays:displays()) {
            let rest=rect(placement.frame)
            if !enlarged { return rest }
            let size=ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:f.width,visibleHeight:f.height)
            return rect(ScreenshotTrayModel.customHover(rest:placement.frame,size:size,intrinsicSize:restSize,display:displays()[placement.displayIndex]))
        }
        let size=enlarged ? ScreenshotTrayModel.hoverSize(width:image.size.width,height:image.size.height,visibleWidth:f.width,visibleHeight:f.height) : restSize
        return rect(ScreenshotTrayModel.placement(size:size,visible:modelRect(f),corner:ScreenshotTrayModel.corner(Settings.screenshotTrayCorner)))
    }
    private func screenUnderPointer()->NSScreen? { let p=NSEvent.mouseLocation; return availableScreens().first(where:{$0.frame.contains(p)}) ?? mainScreen() }
    private func perform(_ action:String,target item:ScreenshotTrayModel.GestureTarget) {
        dispatchPrecondition(condition:.onQueue(.main))
        if action == "dismiss" || action == "trash" { resume=nil; resumeListingSeen=false }
        guard machine.enabled, machine.move == nil else { return }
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
        guard !panel.externalDrag else { return }
        validateItems()
        send(.moveRequested(fromThumbnail ? .thumbnail : .settings(screen.map { screenID($0) })))
    }
    private var moveDestination: Int?
    private func applyLevelFromSelection() {
        updatePanelLevel(moving:false)
    }
    private func updatePanelLevel(moving: Bool? = nil) {
        let active=moving ?? (machine.move != nil)
        let position=ScreenshotTrayModel.position(Settings.screenshotTrayCorner)
        panel.customRest=active || position == .custom
        panel.level=ScreenshotTrayModel.presentationLevel(moving:active,position:position) == .dockPlusOne
            ? NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.dockWindow)) + 1) : .floating
    }
    private func beginMove(_ origin:Machine.Origin) {
        moveRestSize=current.flatMap { machine.visible && machine.displayed?.valid == true ? $0.image : nil }
            .map { ScreenshotTrayModel.restSize(width:$0.size.width,height:$0.size.height) } ?? .init(width:72,height:72)
        var start: NSRect?
        if origin == .thumbnail, panel.isVisible, machine.visible, let rest=presentedRestFrame {
            let pointer=NSEvent.mouseLocation
            start=ScreenshotTrayModel.movePreview(proposal:modelRect(rest),
                pointer:.init(x:pointer.x,y:pointer.y,width:0,height:0),size:moveRestSize,displays:displays()).map { rect($0.frame) }
        }
        if start == nil {
            if let placement=ScreenshotTrayModel.customPlacement(size:moveRestSize,locations:Settings.screenshotTrayCustomLocations,displays:displays()) { start=rect(placement.frame) }
            else {
                let requested: NSScreen?
                if case let .settings(id)=origin { requested=availableScreens().first(where:{ screenID($0)==id }) } else { requested=nil }
                if let screen=requested ?? mainScreen() { start=rect(ScreenshotTrayModel.customFrame(size:moveRestSize,visible:modelRect(screen.visibleFrame),frame:modelRect(screen.frame),point:.init(u:1,v:0))) }
            }
        }
        guard let start else { send(.moveCancelled(restore:true)); return }
        if !machine.visible || machine.displayed?.valid != true { panel.clearDisplay() }
        moveDestination=nil
        updatePanelLevel(moving:true)
        panel.setFrame(start,display:true); panel.setMoving(true); panel.orderFrontRegardless()
        outsideLocal=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] event in
            if let self, event.window !== self.panel { self.endMove() }; return event
        }
        outsideGlobal=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] _ in self?.endMove() }
        send(.moveReady)
    }
    private func dropMove() {
        guard machine.move != nil, machine.move?.phase != .ending else { return }
        let rest=modelRect(panel.tileFrame), pointer=NSEvent.mouseLocation, screens=availableScreens()
        let index=moveDestination ?? ScreenshotTrayModel.dropDisplay(rest:rest,pointer:.init(x:pointer.x,y:pointer.y,width:0,height:0),displays:displays())
        dropCandidate=nil
        if let index, screens.indices.contains(index), let id=identity(screens[index]),
           let point=ScreenshotTrayModel.inverseDrop(rest:rest,visible:modelRect(screens[index].visibleFrame),frame:modelRect(screens[index].frame),display:id,intrinsicSize:moveRestSize),
           point.u.isFinite, point.v.isFinite {
            dropCandidate=(id,point)
        }
        validateItems()
        send(.moveDropped(ok:dropCandidate != nil && Settings.screenshotTrayCustomLocations.writable))
    }
    private func endMove(restore:Bool = true) { validateItems(); send(.moveCancelled(restore:restore)) }
    private func resolvedCustomScreen() -> UInt32? {
        guard Settings.screenshotTrayCorner == "custom",
              let placement=ScreenshotTrayModel.customPlacement(size:.init(width:72,height:72),locations:Settings.screenshotTrayCustomLocations,displays:displays()) else { return nil }
        return screenID(availableScreens()[placement.displayIndex])
    }
    private func displaysChanged() {
        validateItems()
        send(.displaysChanged(availableScreens().map { screenID($0) },main:mainScreen().map { screenID($0) },custom:resolvedCustomScreen()))
        updatePlacementStatus()
    }
    private func updatePlacementStatus() {
        let failure = placementFailure ? "Couldn't remember that spot. " : ""
        guard Settings.screenshotTrayCorner == "custom", let saved=Settings.screenshotTrayCustomLocations.lastDisplay else { placementStatus=failure; return }
        if let screen=availableScreens().first(where:{ identity($0)==saved }) {
            placementStatus=failure + "Custom · " + screen.localizedName
        } else { placementStatus=failure + (mainScreen() == nil ? "Saved display unavailable; no displays available" : "Saved display unavailable; using saved position on Main display") }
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
                      self.current?.id==item.id, self.machine.visible,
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
        let origin = recoveredOrigin[id] ?? id
        DispatchQueue.main.asyncAfter(deadline:pending.deadline) { [weak self] in
            guard let self,self.cleanupLedger.takeDue(id,token:pending.token,now:.now(),cleanupEnabled:Settings.screenshotTrayCleanup,trayEnabled:Settings.screenshotTrayEnabled),
                  self.valid(facts.target),
                  let final=ScreenshotTrayModel.OpenFile(url:facts.target.url),
                  final.identity.inode==facts.copy.before.identity.inode,final.identity.birth==facts.copy.before.identity.birth,
                  final.size==facts.copy.before.size,final.modified==facts.copy.before.modified,
                  self.cleanupLedger.markRequested(id) else { return }
            do { try FileManager.default.trashItem(at:facts.target.url,resultingItemURL:nil); self.resume=nil; self.resumeListingSeen=false; if let current=self.current, current.id == id || (self.recoveredOrigin[current.id] == origin && current.url == facts.target.url && current.identity == facts.target.identity) { self.retireCurrent() } }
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
