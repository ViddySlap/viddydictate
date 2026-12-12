import AppKit

final class ScreenshotTrayPanel: NSPanel {
    private let canvas = TrayInteractiveView(frame: NSRect(x:0,y:0,width:72,height:72))
    var onAction: ((String, UUID) -> Void)? { didSet { canvas.onAction = onAction } }
    var onHover: ((Bool) -> Void)? { didSet { canvas.onHover = onHover } }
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
    func show(image:NSImage,id:UUID,frame:NSRect) { canvas.show(image:image,id:id); setFrame(frame,display:true); orderFrontRegardless() }
    func resize(frame:NSRect,animated:Bool) {
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { NSAnimationContext.runAnimationGroup { $0.duration=0.12; animator().setFrame(frame,display:true) } }
        else { setFrame(frame,display:true) }
    }
    func resetInteractions() { canvas.resetInteractions() }
    func startDragging(staged:URL,id:UUID) { canvas.startDragging(staged:staged,id:id) }
}

private final class TrayInteractiveView: NSView {
    var onAction: ((String,UUID)->Void)?
    var onHover: ((Bool)->Void)?
    private let imageView=NSImageView()
    private let closeButton=TrayCloseButton(title:"×",target:nil,action:nil)
    private var itemID=UUID()
    private var downID=UUID()
    private var downPoint=NSPoint.zero
    private var dragEvent:NSEvent?
    private var dragStarted=false
    private var clicks=ScreenshotTrayModel.Clicks()
    private var pendingClicks: [UUID: Int] = [:]
    private var downDouble=false
    private var clickSerial=0
    private var closeToken=UUID()
    private var generation=UUID()
    private var downGeneration=UUID()
    override init(frame:NSRect) {
        super.init(frame:frame)
        imageView.frame=bounds; imageView.autoresizingMask=[.width,.height]; imageView.imageScaling = .scaleProportionallyUpOrDown; addSubview(imageView)
        closeButton.frame=NSRect(x:bounds.maxX-24,y:bounds.maxY-24,width:22,height:22); closeButton.autoresizingMask=[.minXMargin,.minYMargin]
        closeButton.bezelStyle = .smallSquare; closeButton.isHidden=true; closeButton.captureAction = { [weak self] in
            guard let self else { return {} }
            let id=self.itemID, token=UUID(), epoch=self.generation
            self.clickSerial += 1; self.pendingClicks.removeAll(); self.clicks = .init()
            self.closeToken=token
            return { [weak self] in
                guard let self, self.closeToken==token, self.generation==epoch else { return }
                self.onAction?("dismiss",id)
            }
        }; addSubview(closeButton)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    func resetInteractions() { pendingClicks.removeAll(); clicks = .init(); generation=UUID(); clickSerial += 1; closeToken=UUID(); dragEvent=nil }
    func show(image:NSImage,id:UUID) { itemID=id; imageView.image=image; closeButton.isHidden=true }
    override func mouseEntered(with event:NSEvent) { closeButton.isHidden=false; onHover?(true) }
    override func mouseExited(with event:NSEvent) { closeButton.isHidden=true; onHover?(false) }
    override func mouseDown(with event:NSEvent) {
        downDouble=clicks.down(id:itemID,at:event.timestamp,interval:NSEvent.doubleClickInterval)
        // Cancel only this item's pending Open; a click on a new arrival preserves the old click.
        pendingClicks.removeValue(forKey:itemID)
        clickSerial += 1; downGeneration=generation; downPoint=event.locationInWindow; downID=itemID; dragStarted=false }
    override func mouseDragged(with event:NSEvent) {
        guard !dragStarted,hypot(event.locationInWindow.x-downPoint.x,event.locationInWindow.y-downPoint.y)>4 else{return}
        dragStarted=true; clicks = .init()
        guard downGeneration==generation,itemID==downID else { Log.write("screenshot tray: refused drag after item changed"); return }
        dragEvent=event; onAction?("drag",downID)
    }
    override func mouseUp(with event:NSEvent) {
        guard downGeneration==generation,itemID==downID,!dragStarted else{return}
        let serial=clickSerial, epoch=downGeneration
        if downDouble { onAction?("reveal",downID) }
        else { let id=downID; pendingClicks[id]=serial; DispatchQueue.main.asyncAfter(deadline:.now()+NSEvent.doubleClickInterval) { [weak self] in guard let self,self.generation==epoch,self.pendingClicks[id]==serial else{return}; self.pendingClicks.removeValue(forKey:id); self.onAction?("open",id) } }
    }
    override func rightMouseDown(with event:NSEvent) {
        clickSerial += 1; pendingClicks.removeAll(); clicks = .init()
        let id=itemID, menu=NSMenu()
        for (title,action) in [("Copy image","copyImage"),("Copy file path","copyPath"),("Show in Finder","reveal"),("Move to Trash","trash"),("Dismiss","dismiss")] {
            let row=NSMenuItem(title:title,action:#selector(contextAction(_:)),keyEquivalent:""); row.target=self; row.representedObject=TrayMenuAction(action:action,id:id,generation:generation); menu.addItem(row)
        }
        menu.popUp(positioning:nil,at:event.locationInWindow,in:self)
    }
    @objc private func contextAction(_ sender:NSMenuItem) { guard let value=sender.representedObject as? TrayMenuAction, value.generation==generation else{return}; onAction?(value.action,value.id) }
    func startDragging(staged:URL,id:UUID) {
        guard downGeneration==generation,id==downID, itemID==id, let event=dragEvent else{ Log.write("screenshot tray: refused drag after gesture changed"); return }
        let dragItem=NSDraggingItem(pasteboardWriter:staged as NSURL); dragItem.setDraggingFrame(bounds,contents:imageView.image)
        beginDraggingSession(with:[dragItem],event:event,source:TrayDragSource()); dragEvent=nil
    }
}

private final class TrayMenuAction: NSObject {
    let action:String
    let id:UUID
    let generation:UUID
    init(action:String,id:UUID,generation:UUID) { self.action=action; self.id=id; self.generation=generation }
}
private final class TrayDragSource:NSObject,NSDraggingSource {
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation { .copy }
    func ignoreModifierKeys(for session:NSDraggingSession)->Bool { true }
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
