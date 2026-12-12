import AppKit

final class ScreenshotTrayPanel: NSPanel {
    private let imageView = NSImageView()
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 72, height: 72), styleMask: .borderless,
                   backing: .buffered, defer: false)
        isFloatingPanel = true; level = .floating; collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = true; hidesOnDeactivate = false
        imageView.frame = contentView?.bounds ?? .zero; imageView.imageScaling = .scaleProportionallyUpOrDown
        contentView?.addSubview(imageView); CaptureExclusion.register(self)
    }
    func show(url: URL, frame: NSRect) { imageView.image = NSImage(contentsOf: url); setFrame(frame, display: true); orderFrontRegardless() }
}
