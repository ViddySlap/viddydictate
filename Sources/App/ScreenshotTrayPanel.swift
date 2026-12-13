import AppKit

final class ScreenshotTrayPanel: NSPanel {
    private let canvas = TrayInteractiveView(frame: NSRect(x:0,y:0,width:72,height:72))
    var onAction: ((String, ScreenshotTrayModel.GestureTarget) -> Void)? { didSet { canvas.onAction = onAction } }
    var onHover: ((Bool) -> Void)? { didSet { canvas.onHover = onHover } }
    var onDragEnded: ((UUID, NSPoint, NSDragOperation, Date) -> Void)? { didSet { canvas.onDragEnded = onDragEnded } }
    var onGestureInvalidated: (() -> Void)? { didSet { canvas.onGestureInvalidated = onGestureInvalidated } }
    init() {
        super.init(contentRect:NSRect(x:0,y:0,width:72,height:72),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        isFloatingPanel=true; level = .floating; collectionBehavior=[.canJoinAllSpaces,.ignoresCycle]
        isOpaque=false; backgroundColor = .clear; hasShadow=true; hidesOnDeactivate=false
        isMovableByWindowBackground=false; becomesKeyOnlyIfNeeded=true
        canvas.autoresizingMask=[.width,.height]
        contentView=canvas
        CaptureExclusion.register(self)
    }
    required init?(coder:NSCoder) { fatalError() }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    func show(image:NSImage,target:ScreenshotTrayModel.GestureTarget,frame:NSRect,isRecording:Bool = false) { canvas.show(image:image,target:target,isRecording:isRecording); setFrame(frame,display:true); orderFrontRegardless() }
    func resize(frame:NSRect,animated:Bool) {
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { NSAnimationContext.runAnimationGroup { $0.duration=0.12; animator().setFrame(frame,display:true) } }
        else { setFrame(frame,display:true) }
    }
    func resetInteractions() { canvas.resetInteractions() }
    func clearDisplay() { canvas.clearDisplay() }
    func stageGestureID(for id:UUID) -> UUID? { canvas.stageGestureID(for:id) }
    func startDragging(staged:URL,id:UUID,gestureID:UUID) -> Bool { canvas.startDragging(staged:staged,id:id,gestureID:gestureID) }
}

private final class TrayInteractiveView: NSView {
    var onAction: ((String,ScreenshotTrayModel.GestureTarget)->Void)?
    var onHover: ((Bool)->Void)?
    var onDragEnded: ((UUID, NSPoint, NSDragOperation, Date) -> Void)?
    var onGestureInvalidated: (() -> Void)?
    private var gestureID: UUID?
    private let imageView=NSImageView()
    private let playBadge=NSTextField(labelWithString:"▶")
    private let closeButton=TrayCloseButton(title:"×",target:nil,action:nil)
    private var target: ScreenshotTrayModel.GestureTarget?
    private var downTarget: ScreenshotTrayModel.GestureTarget?
    private var downPoint=NSPoint.zero
    private var dragEvent:NSEvent?
    private var dragStarted=false
    private var clicks=ScreenshotTrayModel.Clicks()
    private var pendingClicks: [Int: ScreenshotTrayModel.GestureTarget] = [:]
    private var previousClickSerial: Int?
    private var downDouble=false
    private var clickSerial=0
    private var closeToken=UUID()
    private var generation=UUID()
    private var downGeneration=UUID()
    override init(frame:NSRect) {
        super.init(frame:frame)
        imageView.frame=bounds; imageView.autoresizingMask=[.width,.height]; imageView.imageScaling = .scaleProportionallyUpOrDown; addSubview(imageView)
        playBadge.textColor = .white; playBadge.backgroundColor = NSColor.black.withAlphaComponent(0.65); playBadge.drawsBackground = true; playBadge.alignment = .center; playBadge.font = .boldSystemFont(ofSize:18); playBadge.isBezeled = false; playBadge.isHidden = true; playBadge.frame = NSRect(x:bounds.midX-16,y:bounds.midY-16,width:32,height:32); playBadge.autoresizingMask=[.minXMargin,.maxXMargin,.minYMargin,.maxYMargin]; addSubview(playBadge)
        closeButton.frame=NSRect(x:bounds.maxX-24,y:bounds.maxY-24,width:22,height:22); closeButton.autoresizingMask=[.minXMargin,.minYMargin]
        closeButton.bezelStyle = .smallSquare; closeButton.isHidden=true; closeButton.captureAction = { [weak self] in
            guard let self, let target=self.target else { return {} }
            let token=UUID(), epoch=self.generation
            self.invalidateGesture()
            self.clickSerial += 1; self.pendingClicks.removeAll(); self.clicks = .init()
            self.closeToken=token
            return { [weak self] in
                guard let self, self.closeToken==token, self.generation==epoch else { return }
                self.onAction?("dismiss",target)
            }
        }; addSubview(closeButton)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    private func invalidateGesture() { gestureID=nil; dragEvent=nil; downTarget=nil; onGestureInvalidated?() }
    func resetInteractions() { invalidateGesture(); pendingClicks.removeAll(); clicks = .init(); generation=UUID(); clickSerial += 1; closeToken=UUID(); previousClickSerial=nil }
    func clearDisplay() { invalidateGesture(); target=nil; imageView.image=nil; playBadge.isHidden=true }
    func show(image:NSImage,target:ScreenshotTrayModel.GestureTarget,isRecording:Bool) {
        if self.target?.id != target.id {
            // Cancel staged drags while preserving the pressed item's click through mouse-up.
            gestureID=nil; dragEvent=nil; onGestureInvalidated?()
        }
        self.target=target; imageView.image=image; playBadge.isHidden = !isRecording; closeButton.isHidden=true
    }
    override func mouseEntered(with event:NSEvent) { closeButton.isHidden=false; onHover?(true) }
    override func mouseExited(with event:NSEvent) { closeButton.isHidden=true; onHover?(false) }
    override func mouseDown(with event:NSEvent) {
        invalidateGesture()
        guard let target else { return }
        gestureID=UUID()
        downDouble=clicks.down(id:target.id,clickCount:event.clickCount)
        // AppKit decides whether the clicks form a double click, including spatial tolerance.
        // Only its preceding single is cancelled; genuine singles keep independent jobs.
        if downDouble, let serial=previousClickSerial { pendingClicks.removeValue(forKey:serial) }
        clickSerial += 1; previousClickSerial=clickSerial
        downGeneration=generation; downPoint=event.locationInWindow; downTarget=target; dragStarted=false
    }
    override func mouseDragged(with event:NSEvent) {
        guard !dragStarted,hypot(event.locationInWindow.x-downPoint.x,event.locationInWindow.y-downPoint.y)>4 else{return}
        dragStarted=true; clicks = .init()
        guard downGeneration==generation,let downTarget,target?.id==downTarget.id else { Log.write("screenshot tray: refused drag after item changed"); return }
        dragEvent=event; onAction?("drag",downTarget)
        // Retain this gesture while the serial worker stages the copy. Mouse-up,
        // another mouse-down or an interaction reset invalidates it before handoff.
    }
    override func mouseUp(with event:NSEvent) {
        defer { invalidateGesture() }
        guard downGeneration==generation,let downTarget,!dragStarted else{return}
        let serial=clickSerial, epoch=downGeneration
        if downDouble { onAction?("reveal",downTarget) }
        else {
            pendingClicks[serial]=downTarget
            DispatchQueue.main.asyncAfter(deadline:.now()+NSEvent.doubleClickInterval) { [weak self] in
                guard let self,self.generation==epoch,let target=self.pendingClicks.removeValue(forKey:serial) else{return}
                self.onAction?("open",target)
            }
        }
    }
    override func rightMouseDown(with event:NSEvent) {
        invalidateGesture()
        clickSerial += 1; pendingClicks.removeAll(); clicks = .init()
        guard let target else { return }
        let menu=NSMenu()
        let rows = ScreenshotWatcherModel.isRecording(target.url.lastPathComponent) ? [("Copy file","copyFile"),("Copy file path","copyPath"),("Show in Finder","reveal"),("Move to Trash","trash"),("Dismiss","dismiss")] : [("Copy image","copyImage"),("Copy file path","copyPath"),("Show in Finder","reveal"),("Move to Trash","trash"),("Dismiss","dismiss")]
        for (title,action) in rows {
            let row=NSMenuItem(title:title,action:#selector(contextAction(_:)),keyEquivalent:""); row.target=self; row.representedObject=TrayMenuAction(action:action,target:target,generation:generation); menu.addItem(row)
        }
        menu.popUp(positioning:nil,at:event.locationInWindow,in:self)
        for row in menu.items { row.representedObject=nil }
    }
    @objc private func contextAction(_ sender:NSMenuItem) { guard let value=sender.representedObject as? TrayMenuAction, value.generation==generation else{return}; onAction?(value.action,value.target) }
    func stageGestureID(for id:UUID) -> UUID? {
        guard downGeneration==generation,dragStarted,id==downTarget?.id,target?.id==id,dragEvent != nil else { return nil }
        return gestureID
    }
    func startDragging(staged:URL,id:UUID,gestureID:UUID) -> Bool {
        guard ScreenshotTrayModel.gestureIsCurrent(itemID:target?.id,expectedID:id,gestureID:stageGestureID(for:id),expectedGestureID:gestureID), let event=dragEvent else{ return false }
        let dragItem=NSDraggingItem(pasteboardWriter:staged as NSURL); dragItem.setDraggingFrame(bounds,contents:imageView.image)
        let started=Date()
        beginDraggingSession(with:[dragItem],event:event,source:TrayDragSource(id:id,started:started,onEnded:{ [weak self] in self?.onDragEnded?($0,$1,$2,$3) })); invalidateGesture()
        return true
    }
}

private final class TrayMenuAction: NSObject {
    let action:String
    let target:ScreenshotTrayModel.GestureTarget
    let generation:UUID
    init(action:String,target:ScreenshotTrayModel.GestureTarget,generation:UUID) { self.action=action; self.target=target; self.generation=generation }
}
private final class TrayDragSource:NSObject,NSDraggingSource {
    private let id: UUID
    private let started: Date
    private let onEnded: (UUID, NSPoint, NSDragOperation, Date) -> Void
    init(id:UUID,started:Date,onEnded:@escaping (UUID,NSPoint,NSDragOperation,Date)->Void) { self.id=id; self.started=started; self.onEnded=onEnded }
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation { .copy }
    func ignoreModifierKeys(for session:NSDraggingSession)->Bool { true }
    func draggingSession(_ session:NSDraggingSession, endedAt screenPoint:NSPoint, operation:NSDragOperation) { onEnded(id,screenPoint,operation,started) }
}

// NSButton tracks through mouse-up in a nested event loop. Capture before entering it.
private final class TrayCloseButton: NSButton {
    var captureAction: (() -> (() -> Void))?
    private var capturedAction: (() -> Void)?
    override func mouseDown(with event:NSEvent) {
        capturedAction=captureAction?()
        target=self; action=#selector(fireCapturedAction)
        super.mouseDown(with:event)
        capturedAction=nil
    }
    @objc private func fireCapturedAction() { capturedAction?() }
}
