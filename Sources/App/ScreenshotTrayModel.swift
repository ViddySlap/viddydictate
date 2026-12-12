import Foundation

enum ScreenshotTrayModel {
    enum Corner: String, CaseIterable { case lowerRight, lowerLeft, upperRight, upperLeft }
    struct Size { let width: Double; let height: Double }
    struct Rect { let x: Double; let y: Double; let width: Double; let height: Double }
    struct Item: Identifiable { let id: UUID; let url: URL; let birth: Date; let expiryToken: UUID }
    static let durationPresets = [10, 30, 60, 300, 0]
    static func duration(_ value: Int) -> Int { value == 0 || (5...3600).contains(value) ? value : 60 }
    static func corner(_ value: String) -> Corner { Corner(rawValue: value) ?? .lowerRight }
    static func hoverSize(width: Double, height: Double, visibleWidth: Double, visibleHeight: Double) -> Size {
        guard width > 0, height > 0 else { return Size(width:0,height:0) }
        let scale = min(480 / max(width,height), visibleWidth * 0.4 / width, visibleHeight * 0.4 / height)
        return Size(width: width * scale, height: height * scale)
    }
    static func restSize(width: Double, height: Double) -> Size {
        guard width > 0, height > 0 else { return Size(width:0,height:0) }
        let scale = 72 / max(width,height)
        return Size(width:width*scale,height:height*scale)
    }
    struct FileIdentity: Equatable { let inode: UInt64; let birth: Date }
    static func fileIdentity(at url: URL, regularOnly: Bool = true) -> FileIdentity? {
        guard let a=try? FileManager.default.attributesOfItem(atPath:url.path),
              let kind=a[.type] as? FileAttributeType,
              kind != .typeSymbolicLink, (!regularOnly || kind == .typeRegular),
              let inode=a[.systemFileNumber] as? NSNumber, let birth=a[.creationDate] as? Date else { return nil }
        return FileIdentity(inode:inode.uint64Value,birth:birth)
    }
    struct Watermark {
        private(set) var birth: Date?
        private(set) var name = ""
        mutating func admit(birth: Date, name: String) -> Bool {
            if let old=self.birth, !ScreenshotTrayModel.isNewer(birth:birth,name:name,than:old,oldName:self.name) { return false }
            self.birth=birth; self.name=name; return true
        }
    }
    static func remainingLifetime(deadline: Date, now: Date) -> TimeInterval { max(0,deadline.timeIntervalSince(now)) }
    static func placement(size: Size, visible: Rect, corner: Corner, inset: Double = 16) -> Rect {
        let x = corner == .lowerLeft || corner == .upperLeft ? visible.x + inset : visible.x + visible.width - size.width - inset
        let y = corner == .lowerLeft || corner == .lowerRight ? visible.y + inset : visible.y + visible.height - size.height - inset
        return Rect(x: min(max(x, visible.x), visible.x + visible.width - size.width), y: min(max(y, visible.y), visible.y + visible.height - size.height), width: size.width, height: size.height)
    }
    static func displayIndex(pointer: Rect, frames: [Rect]) -> Int { frames.indices.min { distance(pointer, frames[$0]) < distance(pointer, frames[$1]) } ?? 0 }
    private static func distance(_ a: Rect, _ b: Rect) -> Double { let dx = max(b.x-a.x-a.width, a.x-b.x-b.width, 0); let dy = max(b.y-a.y-a.height, a.y-b.y-b.height, 0); return dx*dx+dy*dy }
    static func dragDirectory(home: URL, bundleID: String, id: UUID) -> URL { home.appendingPathComponent("Library/Caches/\(bundleID)/tray-drag/\(id.uuidString)") }
    static func sidecarDeadline(_ start: Date) -> Date { start.addingTimeInterval(24 * 3600) }
    static func expired(deadline: Date, now: Date) -> Bool { deadline <= now }
    static func showLatestAvailable(_ enabled: Bool, _ itemExists: Bool) -> Bool { enabled && itemExists }
    static func isNewer(birth: Date, name: String, than oldBirth: Date, oldName: String) -> Bool {
        birth == oldBirth ? name > oldName : birth > oldBirth
    }
    static func expiryIsCurrent(itemID: UUID, expectedID: UUID, token: UUID, expectedToken: UUID) -> Bool {
        itemID == expectedID && token == expectedToken
    }
}
