import Cocoa

/// Right-Option+C clipboard picker. The panel registers before its first display so capture exclusion
/// applies from construction, and every dismissal path removes its monitors.
final class RecentClipboardPanel: NSPanel {
    private let onOpenHistory: () -> Void
    private var localKey: Any?
    private var globalKey: Any?
    private var localMouse: Any?
    private var globalMouse: Any?
    private var failureLabel: NSTextField?
    private static let width: CGFloat = 400
    private static let rowHeight: CGFloat = 38

    init(onOpenHistory: @escaping () -> Void) {
        self.onOpenHistory = onOpenHistory
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true; level = .statusBar; isOpaque = false; backgroundColor = .clear
        hasShadow = true; hidesOnDeactivate = false; becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        CaptureExclusion.register(self)
    }
    required init?(coder: NSCoder) { fatalError("no coder") }

    func show() {
        rebuild()
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let origin = RecentDictationsPlacement.origin(for: frame.size, pointer: pointer, in: visible)
        setFrameOrigin(origin); orderFrontRegardless(); installMonitors()
    }
    func dismiss() { removeMonitors(); orderOut(nil) }

    private func rebuild() {
        let root = NSView(frame: .zero)
        root.wantsLayer = true; root.layer?.backgroundColor = Phosphor.panelBG.cgColor
        root.layer?.cornerRadius = 14; root.layer?.borderWidth = 1
        root.layer?.borderColor = Phosphor.green.withAlphaComponent(0.35).cgColor
        let entries = ClipboardHistory.shared.all()
        let input = entries.map { RecentClipboardModel.Entry(id: $0.id, date: $0.date,
                                                               preview: $0.preview,
                                                               isRestorable: !$0.snapshot.isEmpty) }
        let rows = RecentClipboardModel.rows(input)
        let title = NSTextField(labelWithString: "Recent clipboard")
        title.frame = NSRect(x: 12, y: 68, width: 270, height: 20)
        title.textColor = Phosphor.green; title.font = .systemFont(ofSize: 13, weight: .semibold)
        root.addSubview(title)
        let close = NSButton(title: "Close", target: self, action: #selector(closeTapped))
        close.bezelStyle = .rounded; close.controlSize = .small
        close.frame = NSRect(x: 330, y: 66, width: 56, height: 22); root.addSubview(close)
        var y: CGFloat = 22
        if rows.isEmpty {
            let empty = NSTextField(labelWithString: entries.isEmpty ? "Nothing copied yet." : "No items that can be copied again.")
            empty.frame = NSRect(x: 12, y: 34, width: 376, height: 20); root.addSubview(empty)
            y = 62
        } else {
            for (index, row) in rows.enumerated() {
                let button = NSButton(title: row.text, target: self, action: #selector(pick(_:)))
                button.identifier = NSUserInterfaceItemIdentifier(row.id.uuidString)
                button.alignment = .left; button.bezelStyle = .rounded; button.lineBreakMode = .byTruncatingTail
                button.frame = NSRect(x: 12, y: y + CGFloat(index) * Self.rowHeight, width: 376, height: 32)
                root.addSubview(button)
            }
            y += CGFloat(rows.count) * Self.rowHeight
        }
        let history = NSButton(title: "Open History", target: self, action: #selector(historyTapped))
        history.isBordered = false; history.contentTintColor = Phosphor.green
        history.frame = NSRect(x: 12, y: 6, width: 110, height: 18); root.addSubview(history)
        setContentSize(NSSize(width: Self.width, height: max(100, y + 26)))
        root.frame = NSRect(origin: .zero, size: frame.size)
        contentView = root
    }
    @objc private func pick(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw),
              let entry = ClipboardHistory.shared.all().first(where: { $0.id == id }) else { return }
        if ClipboardHistory.shared.copyToClipboard(entry) { dismiss() }
        else { failureLabel?.removeFromSuperview(); let label = NSTextField(labelWithString: "Could not copy that item."); label.textColor = .systemRed; label.frame = NSRect(x: 12, y: 26, width: 376, height: 18); contentView?.addSubview(label); failureLabel = label }
    }
    @objc private func closeTapped() { dismiss() }
    @objc private func historyTapped() { onOpenHistory(); dismiss() }
    private func installMonitors() {
        removeMonitors()
        localKey = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.keyCode == 53 else { return event }
            self.dismiss(); return nil
        }
        globalKey = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.dismiss() }
        }
        localMouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let point = self.convertPoint(fromScreen: NSEvent.mouseLocation)
            if !self.frame.contains(NSEvent.mouseLocation) { self.dismiss() }
            return event
        }
        globalMouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible else { return }
            if !self.frame.contains(NSEvent.mouseLocation) { self.dismiss() }
        }
    }
    private func removeMonitors() {
        for monitor in [localKey, globalKey, localMouse, globalMouse].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        localKey = nil; globalKey = nil; localMouse = nil; globalMouse = nil
    }
}
