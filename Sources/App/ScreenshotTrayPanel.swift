import AppKit
import QuartzCore

final class ScreenshotTrayPanel: NSPanel {
    private let canvas = TrayInteractiveView(frame: NSRect(x:0,y:0,width:72,height:72))
    var onAction: ((String, ScreenshotTrayModel.GestureTarget) -> Void)? { didSet { canvas.onAction = onAction } }
    var onHover: ((Bool) -> Void)? { didSet { canvas.onHover = onHover } }
    var onDragEnded: ((UUID, NSPoint, NSDragOperation, Date) -> Void)? { didSet { canvas.onDragEnded = onDragEnded } }
    var onGestureInvalidated: (() -> Void)? { didSet { canvas.onGestureInvalidated = onGestureInvalidated } }
    var onPlacement: ((String) -> Void)? { didSet { canvas.onPlacement=onPlacement } }
    var movePreview: ((NSRect, NSPoint) -> NSRect)? { didSet { canvas.movePreview=movePreview } }
    var onMoveDrop: (() -> Void)? { didSet { canvas.onMoveDrop=onMoveDrop } }
    var onMoveActivity: ((Bool) -> Void)? { didSet { canvas.onMoveActivity=onMoveActivity } }
    var onHoldChanged: ((ScreenshotTrayStateMachine.Hold, Bool) -> Void)? { didSet { canvas.onHoldChanged=onHoldChanged } }
    var externalDrag: Bool { canvas.externalDrag }
    var displayedItemID: UUID? { canvas.displayedItemID }
    private var hint: NSPanel?
    private var moving = false
    private var wiggleEpoch = 0
    private let moveMargin: CGFloat = 4
    private let backing = TrayMoveBackingView(frame:.zero)
    // All placement and persistence use this unpadded tile rectangle.
    var tileFrame: NSRect { moving ? frame.insetBy(dx:moveMargin,dy:moveMargin) : frame }
    var customRest = false
    override var level: NSWindow.Level { didSet { hint?.level=level } }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        moving || customRest ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    private func layoutCanvas() {
        let next = NSRect(origin:.zero,size:frame.size).insetBy(dx:moving ? moveMargin : 0,dy:moving ? moveMargin : 0)
        if canvas.frame != next { canvas.frame = next; canvas.updateWiggleGeometry() }
    }
    func setMoving(_ moving: Bool) {
        let tile = tileFrame
        stopWiggle()
        self.moving = moving
        canvas.setMoving(moving)
        super.setFrame(moving ? tile.insetBy(dx:-moveMargin,dy:-moveMargin) : tile,display:true)
        layoutCanvas()
        backing.moveTarget = moving ? canvas : nil
        // A child must be detached, not just ordered out, before releasing it (S6).
        if let hint { removeChildWindow(hint); hint.orderOut(nil) }
        hint=nil
        if moving {
            let label=NSTextField(labelWithString:"Drag to place · Esc cancels")
            let tile=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            tile.contentView=label; tile.ignoresMouseEvents=true; tile.level=level; tile.collectionBehavior=collectionBehavior
            CaptureExclusion.register(tile); addChildWindow(tile,ordered:.above); hint=tile
            positionHint()
        }
    }
    func startWiggle() {
        wiggleEpoch += 1
        let epoch=wiggleEpoch
        // The default run-loop mode waits for menu tracking to unwind.
        RunLoop.main.perform(inModes:[.default]) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wiggleEpoch == epoch, self.moving, self.isVisible else { return }
                self.layoutCanvas(); self.canvas.startWiggle()
            }
        }
    }
    func stopWiggle() { wiggleEpoch += 1; canvas.stopWiggle() }
    override func setFrame(_ frameRect:NSRect,display flag:Bool) {
        super.setFrame(frameRect,display:flag); layoutCanvas(); positionHint()
    }
    override func setFrameOrigin(_ point:NSPoint) {
        super.setFrameOrigin(point); positionHint()
    }
    private func positionHint() {
        guard let hint else { return }
        let frame=tileFrame
        let screens=NSScreen.screens
        let center=NSPoint(x:frame.midX,y:frame.midY)
        let screen=screens.first(where:{ $0.frame.contains(center) }) ?? screens.max(by:{
            let a=$0.frame.intersection(frame), b=$1.frame.intersection(frame)
            return max(0,a.width)*max(0,a.height) < max(0,b.width)*max(0,b.height)
        })
        guard let bounds=screen?.visibleFrame else { hint.orderOut(nil); return }
        let hintFrame=ScreenshotTrayModel.moveHintFrame(
            tray:.init(x:frame.minX,y:frame.minY,width:frame.width,height:frame.height),
            visible:.init(x:bounds.minX,y:bounds.minY,width:bounds.width,height:bounds.height))
        hint.setFrame(NSRect(x:hintFrame.x,y:hintFrame.y,width:hintFrame.width,height:hintFrame.height),display:true)
    }
    init() {
        super.init(contentRect:NSRect(x:0,y:0,width:72,height:72),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        isFloatingPanel=true; level = .floating; collectionBehavior=[.canJoinAllSpaces,.ignoresCycle]
        isOpaque=false; backgroundColor = .clear; hasShadow=true; hidesOnDeactivate=false
        isMovableByWindowBackground=false; becomesKeyOnlyIfNeeded=true; ignoresMouseEvents=false
        // Reuse the registered panel; the backing view only supplies transparent overflow.
        backing.frame=canvas.frame
        backing.wantsLayer=true; backing.layer?.masksToBounds=false
        backing.addSubview(canvas); contentView=backing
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

// During Move every point of the padded panel is a grab target, including the margin.
private final class TrayMoveBackingView: NSView {
    weak var moveTarget: NSView?
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let moveTarget, bounds.contains(convert(point,from:superview)) { return moveTarget }
        return super.hitTest(point)
    }
}

private final class TrayInteractiveView: NSView {
    var onAction: ((String,ScreenshotTrayModel.GestureTarget)->Void)?
    var onHover: ((Bool)->Void)?
    var onDragEnded: ((UUID, NSPoint, NSDragOperation, Date) -> Void)?
    var onGestureInvalidated: (() -> Void)?
    var onPlacement: ((String)->Void)?
    var onMoveDrop: (() -> Void)?
    var onMoveActivity: ((Bool) -> Void)?
    var onHoldChanged: ((ScreenshotTrayStateMachine.Hold, Bool) -> Void)?
    var externalDrag=false
    private var pressed=false
    private var moving=false
    private var wiggleGeometry: (layer: CALayer, anchor: CGPoint, position: CGPoint)?
    private var trackingMenu: NSMenu?
    private var moveOrigin=NSPoint.zero
    private var movePointer=NSPoint.zero
    func setMoving(_ value: Bool) {
        stopWiggle()
        resetInteractions(); pressed=false; dragStarted=false; movePointer = .zero; moveOrigin = .zero; moving=value;
        if !value { trackingMenu?.cancelTracking() }; closeButton.isHidden=true
        wantsLayer=true
        layer?.borderWidth=0
        alphaValue=1
        needsDisplay=true; window?.invalidateCursorRects(for:self)
    }
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        if moving && imageView.image == nil { ("Tray position" as NSString).draw(in:bounds.insetBy(dx:5,dy:20),withAttributes:[.font:NSFont.systemFont(ofSize:10),.foregroundColor:NSColor.labelColor]) }
    }
    func startWiggle() {
        guard moving, let layer else { return }
        stopWiggle()
        // Choose both cues from one sample after the deferred startup's epoch check.
        let reduceMotion=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        layer.borderWidth=reduceMotion ? 2 : 1
        layer.borderColor=(reduceMotion ? NSColor.controlAccentColor : NSColor.labelColor).cgColor
        guard !reduceMotion else { return }
        // Restore AppKit's geometry before any subsequent view frame change.
        wiggleGeometry=(layer,layer.anchorPoint,layer.position)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.anchorPoint=CGPoint(x:0.5,y:0.5)
        layer.position=CGPoint(x:frame.midX,y:frame.midY)
        CATransaction.commit()
        let turn=CAKeyframeAnimation(keyPath:"transform.rotation.z")
        let angle=2.5 * Double.pi / 180
        turn.values=[0,angle,0,-angle,0]; turn.duration=0.25
        turn.repeatCount = .infinity
        layer.add(turn,forKey:"moveTurn")
    }
    func updateWiggleGeometry() {
        guard let saved=wiggleGeometry else { return }
        let center=CGPoint(x:frame.midX,y:frame.midY)
        wiggleGeometry=(saved.layer,saved.anchor,CGPoint(x:frame.minX + frame.width * saved.anchor.x,y:frame.minY + frame.height * saved.anchor.y))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        saved.layer.position=center
        CATransaction.commit()
    }
    func stopWiggle() {
        guard let saved=wiggleGeometry else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        saved.layer.removeAnimation(forKey:"moveTurn")
        saved.layer.anchorPoint=saved.anchor
        saved.layer.position=saved.position
        CATransaction.commit()
        wiggleGeometry=nil
    }

    override func resetCursorRects() { if moving { addCursorRect(bounds,cursor:pressed ? .closedHand : .openHand) } }
    override func mouseMoved(with event:NSEvent) { if moving { onMoveActivity?(false) } }
    private var gestureID: UUID?
    private let imageView=NSImageView()
    private let playBadge=NSTextField(labelWithString:"▶")
    private let closeButton=TrayCloseButton(title:"×",target:nil,action:nil)
    var displayedItemID: UUID? { target?.id }
    private var target: ScreenshotTrayModel.GestureTarget?
    private var downTarget: ScreenshotTrayModel.GestureTarget?
    private var downPoint=NSPoint.zero
    private var dragEvent:NSEvent?
    var movePreview: ((NSRect, NSPoint) -> NSRect)?
    private var moveTileSize=NSSize.zero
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
        closeButton.onTracking = { [weak self] held in
            guard let self else { return }
            self.onHoldChanged?(.closeButton,held)
        }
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
    private func invalidateGesture() {
        let wasStaging=dragEvent != nil
        gestureID=nil; dragEvent=nil; downTarget=nil; onGestureInvalidated?()
        if wasStaging && !externalDrag { onHoldChanged?(.fileGesture,false) }
    }
    func resetInteractions() { invalidateGesture(); pendingClicks.removeAll(); clicks = .init(); generation=UUID(); clickSerial += 1; closeToken=UUID(); previousClickSerial=nil }
    func clearDisplay() { invalidateGesture(); target=nil; imageView.image=nil; playBadge.isHidden=true; needsDisplay=true }
    func show(image:NSImage,target:ScreenshotTrayModel.GestureTarget,isRecording:Bool) {
        if self.target?.id != target.id {
            // Cancel staged drags while preserving the pressed item's click through mouse-up.
            gestureID=nil; dragEvent=nil; onGestureInvalidated?()
        }
        self.target=target; imageView.image=image; playBadge.isHidden = !isRecording; closeButton.isHidden=true
    }
    override func mouseEntered(with event:NSEvent) { if !moving { closeButton.isHidden=false }; onHover?(true) }
    override func mouseExited(with event:NSEvent) { closeButton.isHidden=true; onHover?(false) }
    override func mouseDown(with event:NSEvent) {
        pressed=true; onHoldChanged?(.press,true)
        if moving { window?.invalidateCursorRects(for:self); NSCursor.closedHand.set(); dragStarted=false; movePointer=NSEvent.mouseLocation; moveOrigin=(window as? ScreenshotTrayPanel)?.tileFrame.origin ?? .zero; moveTileSize=(window as? ScreenshotTrayPanel)?.tileFrame.size ?? .zero; onMoveActivity?(false); return }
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
        if moving {
            guard ScreenshotTrayStateMachine.acceptsMoveDrag(pressed:pressed) else { return }
            let p=NSEvent.mouseLocation, dx=p.x-movePointer.x, dy=p.y-movePointer.y
            if hypot(dx,dy)>4 { dragStarted=true }
            if dragStarted {
                let proposal=NSRect(origin:NSPoint(x:moveOrigin.x+dx,y:moveOrigin.y+dy),size:moveTileSize)
                let tile=movePreview?(proposal,p) ?? proposal
                window?.setFrame(tile.insetBy(dx:-4,dy:-4),display:true)
            }
            onMoveActivity?(dragStarted); return
        }
        guard !dragStarted,hypot(event.locationInWindow.x-downPoint.x,event.locationInWindow.y-downPoint.y)>4 else{return}
        dragStarted=true; clicks = .init()
        guard downGeneration==generation,let downTarget,target?.id==downTarget.id else { Log.write("screenshot tray: refused drag after item changed"); return }
        dragEvent=event; onHoldChanged?(.fileGesture,true); onAction?("drag",downTarget)
        // Retain this gesture while the serial worker stages the copy. Mouse-up,
        // another mouse-down or an interaction reset invalidates it before handoff.
    }
    override func mouseUp(with event:NSEvent) {
        defer { pressed=false; onHoldChanged?(.press,false) }
        if moving { guard pressed else { return }; pressed=false; window?.invalidateCursorRects(for:self); NSCursor.openHand.set(); onMoveActivity?(false); if dragStarted { onMoveDrop?() }; return }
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
    override func otherMouseDown(with event:NSEvent) {
        onHoldChanged?(.otherButton(event.buttonNumber),true); onMoveActivity?(false)
    }
    override func otherMouseUp(with event:NSEvent) { onHoldChanged?(.otherButton(event.buttonNumber),false); onMoveActivity?(false) }
    override func otherMouseDragged(with event:NSEvent) { onMoveActivity?(false) }
    override func rightMouseDown(with event:NSEvent) {
        onHoldChanged?(.menu,true)
        defer { onHoldChanged?(.menu,false) }
        invalidateGesture()
        clickSerial += 1; pendingClicks.removeAll(); clicks = .init()
        let menu=NSMenu()
        if moving { let row=NSMenuItem(title:"Cancel move",action:#selector(placementAction(_:)),keyEquivalent:""); row.target=self; row.representedObject="cancel"; menu.addItem(row) }
        else {
        guard let target, !externalDrag else { return }
        let rows = ScreenshotWatcherModel.isRecording(target.url.lastPathComponent) ? [("Copy file","copyFile"),("Copy file path","copyPath"),("Show in Finder","reveal"),("Move to Trash","trash")] : [("Copy image","copyImage"),("Copy file path","copyPath"),("Show in Finder","reveal"),("Move to Trash","trash")]
        for (title,action) in rows {
            let row=NSMenuItem(title:title,action:#selector(contextAction(_:)),keyEquivalent:""); row.target=self; row.representedObject=TrayMenuAction(action:action,target:target,generation:generation); menu.addItem(row)
        }
        menu.addItem(.separator())
        func entry(_ title:String,_ action:String,_ parent:NSMenu) { let row=NSMenuItem(title:title,action:#selector(placementAction(_:)),keyEquivalent:""); row.target=self; row.representedObject=action; parent.addItem(row) }
        entry("Move tray","move",menu)
        let positions=NSMenu(); let parent=NSMenuItem(title:"Position",action:nil,keyEquivalent:""); parent.submenu=positions; menu.addItem(parent)
        for (title,raw) in [("Lower right","lowerRight"),("Lower left","lowerLeft"),("Upper right","upperRight"),("Upper left","upperLeft"),("Custom","custom")] {
            entry(title,raw,positions); positions.items.last?.state=Settings.screenshotTrayCorner == raw ? .on : .off
        }
        entry("Tray settings…","settings",menu)
        let dismiss=NSMenuItem(title:"Dismiss",action:#selector(contextAction(_:)),keyEquivalent:""); dismiss.target=self; dismiss.representedObject=TrayMenuAction(action:"dismiss",target:target,generation:generation); menu.addItem(dismiss)
        }
        trackingMenu=menu
        defer { trackingMenu=nil }
        menu.popUp(positioning:nil,at:event.locationInWindow,in:self)
        for row in menu.items { row.representedObject=nil }
    }
    @objc private func placementAction(_ sender:NSMenuItem) { if let action=sender.representedObject as? String { onPlacement?(action) } }
    @objc private func contextAction(_ sender:NSMenuItem) { guard let value=sender.representedObject as? TrayMenuAction, value.generation==generation else{return}; onAction?(value.action,value.target) }
    func stageGestureID(for id:UUID) -> UUID? {
        guard downGeneration==generation,dragStarted,id==downTarget?.id,target?.id==id,dragEvent != nil else { return nil }
        return gestureID
    }
    func startDragging(staged:URL,id:UUID,gestureID:UUID) -> Bool {
        guard ScreenshotTrayModel.gestureIsCurrent(itemID:target?.id,expectedID:id,gestureID:stageGestureID(for:id),expectedGestureID:gestureID), let event=dragEvent else{ return false }
        let dragItem=NSDraggingItem(pasteboardWriter:staged as NSURL); dragItem.setDraggingFrame(bounds,contents:imageView.image)
        let started=Date()
        externalDrag=true; onHoldChanged?(.externalDrag,true)
        beginDraggingSession(with:[dragItem],event:event,source:TrayDragSource(id:id,started:started,onEnded:{ [weak self] in self?.externalDrag=false; self?.onHoldChanged?(.externalDrag,false); self?.pressed=false; self?.onDragEnded?($0,$1,$2,$3); self?.onHoldChanged?(.press,false); self?.onHoldChanged?(.fileGesture,false) })); invalidateGesture()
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
    var onTracking: ((Bool) -> Void)?
    private var capturedAction: (() -> Void)?
    override func mouseDown(with event:NSEvent) {
        onTracking?(true)
        defer { capturedAction=nil; onTracking?(false) }
        capturedAction=captureAction?()
        target=self; action=#selector(fireCapturedAction)
        super.mouseDown(with:event)
        capturedAction=nil
    }
    @objc private func fireCapturedAction() { capturedAction?() }
}
