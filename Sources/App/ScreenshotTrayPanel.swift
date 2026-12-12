import AppKit

final class ScreenshotTrayPanel: NSPanel {
    private let canvas = TrayInteractiveView(frame: NSRect(x:0,y:0,width:72,height:72))
    var onAction: ((String, UUID) -> Void)? { didSet { canvas.onAction = onAction } }
    var onHover: ((Bool) -> Void)? { didSet { canvas.onHover = onHover } }
    init() {
        super.init(contentRect:NSRect(x:0,y:0,width:72,height:72),styleMask:.borderless,backing:.buffered,defer:false)
        isFloatingPanel=true; level = .floating; collectionBehavior=[.canJoinAllSpaces,.ignoresCycle]
        isOpaque=false; backgroundColor = .clear; hasShadow=true; hidesOnDeactivate=false
        isMovableByWindowBackground=false; becomesKeyOnlyIfNeeded=true
        canvas.autoresizingMask=[.width,.height]
        contentView=canvas
        CaptureExclusion.register(self)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    func show(url:URL,id:UUID,frame:NSRect) { canvas.show(url:url,id:id); setFrame(frame,display:true); orderFrontRegardless() }
    func resize(frame:NSRect,animated:Bool) {
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { NSAnimationContext.runAnimationGroup { $0.duration=0.12; animator().setFrame(frame,display:true) } }
        else { setFrame(frame,display:true) }
    }
    func startDragging(staged:URL,id:UUID) { canvas.startDragging(staged:staged,id:id) }
}

private final class TrayInteractiveView: NSView {
    var onAction: ((String,UUID)->Void)?
    var onHover: ((Bool)->Void)?
    private let imageView=NSImageView()
    private let closeButton=NSButton(title:"×",target:nil,action:nil)
    private var itemID=UUID()
    private var downID=UUID()
    private var downPoint=NSPoint.zero
    private var dragEvent:NSEvent?
    private var dragStarted=false
    private var clickSerial=0
    override init(frame:NSRect) {
        super.init(frame:frame)
        imageView.frame=bounds; imageView.autoresizingMask=[.width,.height]; imageView.imageScaling = .scaleProportionallyUpOrDown; addSubview(imageView)
        closeButton.frame=NSRect(x:bounds.maxX-24,y:bounds.maxY-24,width:22,height:22); closeButton.autoresizingMask=[.minXMargin,.minYMargin]
        closeButton.bezelStyle = .smallSquare; closeButton.isHidden=true; closeButton.target=self; closeButton.action=#selector(closePressed); addSubview(closeButton)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self,userInfo:nil))
    }
    func show(url:URL,id:UUID) { itemID=id; imageView.image=NSImage(contentsOf:url); closeButton.isHidden=true }
    override func mouseEntered(with event:NSEvent) { closeButton.isHidden=false; onHover?(true) }
    override func mouseExited(with event:NSEvent) { closeButton.isHidden=true; onHover?(false) }
    override func mouseDown(with event:NSEvent) { downPoint=event.locationInWindow; downID=itemID; dragStarted=false }
    override func mouseDragged(with event:NSEvent) {
        guard !dragStarted,itemID==downID,hypot(event.locationInWindow.x-downPoint.x,event.locationInWindow.y-downPoint.y)>4 else{return}
        dragStarted=true; dragEvent=event; onAction?("drag",downID)
    }
    override func mouseUp(with event:NSEvent) {
        guard itemID==downID,!dragStarted else{return}
        clickSerial += 1; let serial=clickSerial
        if event.clickCount>=2 { onAction?("reveal",downID) }
        else { let id=downID; DispatchQueue.main.asyncAfter(deadline:.now()+NSEvent.doubleClickInterval) { [weak self] in guard let self,self.clickSerial==serial else{return}; self.onAction?("open",id) } }
    }
    override func rightMouseDown(with event:NSEvent) {
        let id=itemID, menu=NSMenu()
        for (title,action) in [("Copy image PNG","copyImage"),("Copy file path","copyPath"),("Show in Finder","reveal"),("Move to Trash","trash"),("Dismiss","dismiss")] {
            let row=NSMenuItem(title:title,action:#selector(contextAction(_:)),keyEquivalent:""); row.target=self; row.representedObject=TrayMenuAction(action:action,id:id); menu.addItem(row)
        }
        menu.popUp(positioning:nil,at:event.locationInWindow,in:self)
    }
    @objc private func contextAction(_ sender:NSMenuItem) { guard let value=sender.representedObject as? TrayMenuAction else{return}; onAction?(value.action,value.id) }
    @objc private func closePressed() { onAction?("dismiss",itemID) }
    func startDragging(staged:URL,id:UUID) {
        guard let event=dragEvent else{return}
        let dragItem=NSDraggingItem(pasteboardWriter:staged as NSURL); dragItem.setDraggingFrame(bounds,contents:imageView.image)
        beginDraggingSession(with:[dragItem],event:event,source:TrayDragSource()); dragEvent=nil
    }
}

private final class TrayMenuAction: NSObject {
    let action:String
    let id:UUID
    init(action:String,id:UUID) { self.action=action; self.id=id }
}
private final class TrayDragSource:NSObject,NSDraggingSource {
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation { .copy }
    func ignoreModifierKeys(for session:NSDraggingSession)->Bool { true }
}
