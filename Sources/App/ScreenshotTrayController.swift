import AppKit

final class ScreenshotTrayController {
    private let panel = ScreenshotTrayPanel()
    private var watcher: ScreenshotWatcher?
    private var latest: URL?
    private var expiry: Timer?
    private var observer: NSObjectProtocol?
    private var folder: URL { ScreenshotFolder.resolve() }
    var onAvailabilityChange: ((Bool) -> Void)?
    init() { observer=NotificationCenter.default.addObserver(forName: Settings.didChange, object:nil, queue:.main) { [weak self] _ in self?.sync() }; sync() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) }; stop() }
    func start() { sync() }
    func stop() { watcher?.stop(); watcher=nil; expiry?.invalidate(); expiry=nil; latest=nil; panel.orderOut(nil); onAvailabilityChange?(false) }
    func sync() {
        guard Settings.screenshotTrayEnabled else { stop(); return }
        if watcher == nil { let w=ScreenshotWatcher(folder:folder); w.onImage = { [weak self] url,date in self?.arrived(url,date:date) }; watcher=w; w.start() }
        else if watcher?.folder != folder { watcher?.changeFolder(folder); latest=nil; panel.orderOut(nil); onAvailabilityChange?(false) }
        if let latest { display(latest) }
    }
    func showLatest() { if let latest { display(latest) } }
    func openFolder() { NSWorkspace.shared.open(folder) }
    private func arrived(_ url: URL, date: Date) { latest=url; display(url) }
    private func display(_ url: URL) {
        guard let image=NSImage(contentsOf:url), let screen=NSScreen.screens.first else{return}
        let ratio=min(72/max(image.size.width,image.size.height),1); let size=NSSize(width:image.size.width*ratio,height:image.size.height*ratio); let f=screen.visibleFrame
        let rect=NSRect(x:f.maxX-size.width-16,y:f.minY+16,width:size.width,height:size.height)
        panel.show(url:url,frame:rect); onAvailabilityChange?(true); expiry?.invalidate()
        if Settings.screenshotTrayDurationSeconds > 0 { expiry=Timer.scheduledTimer(withTimeInterval:TimeInterval(Settings.screenshotTrayDurationSeconds),repeats:false) { [weak self] _ in self?.panel.orderOut(nil) } }
    }
}
