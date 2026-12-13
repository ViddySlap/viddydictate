import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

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
    struct GestureTarget { let id: UUID; let identity: FileIdentity; let url: URL }
    struct Metadata { let identity: FileIdentity; let size: UInt64 }
    // lstat needs directory search permission, not read permission on the entry.
    static func metadata(at url: URL) -> Metadata? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else { return nil }
        return Metadata(identity: OpenFile.identity(info), size: UInt64(info.st_size))
    }
    // Identity, metadata and bytes belong to one O_NOFOLLOW open. O_EVTONLY
    // permits vnode observation of unreadable candidates on macOS; it is never read.
    final class OpenFile {
        let fd: Int32
        let identity: FileIdentity
        let size: UInt64
        let modified: Date
        init?(url: URL, regularOnly: Bool = true, eventsOnly: Bool = false) {
#if canImport(Darwin)
            let access = eventsOnly ? O_EVTONLY : O_RDONLY
#else
            let access = O_RDONLY
#endif
            let opened = open(url.path, access | O_NOFOLLOW | O_NONBLOCK)
            guard opened >= 0 else { return nil }
            var info = stat()
            guard fstat(opened, &info) == 0,
                  (regularOnly ? (info.st_mode & S_IFMT) == S_IFREG : (info.st_mode & S_IFMT) == S_IFDIR),
                  info.st_size >= 0 else { close(opened); return nil }
            fd = opened
            identity = Self.identity(info)
            size = UInt64(info.st_size)
            modified = Self.modified(info)
        }
        deinit { close(fd) }
        fileprivate static func identity(_ info: stat) -> FileIdentity {
#if canImport(Darwin)
            let birth = info.st_birthtimespec
#else
            let birth = info.st_ctim
#endif
            return FileIdentity(inode: UInt64(info.st_ino), birth: Date(timeIntervalSince1970: Double(birth.tv_sec) + Double(birth.tv_nsec) / 1_000_000_000))
        }
        private static func modified(_ info: stat) -> Date {
#if canImport(Darwin)
            let time = info.st_mtimespec
#else
            let time = info.st_mtim
#endif
            return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
        }
        func readData() -> Data? {
            guard lseek(fd, 0, SEEK_SET) == 0 else { return nil }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
                if count < 0 { if errno == EINTR { continue }; return nil }
                if count == 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            var after = stat()
            guard fstat(fd, &after) == 0, Self.identity(after) == identity,
                  after.st_size >= 0, UInt64(after.st_size) == size, data.count == size, Self.modified(after) == modified else { return nil }
            return data
        }
    }
    static func fileIdentity(at url: URL, regularOnly: Bool = true) -> FileIdentity? {
        OpenFile(url: url, regularOnly: regularOnly)?.identity
    }
    static func folderChanged(previousPath: URL?, path: URL, previousIdentity: FileIdentity?, identity: FileIdentity?) -> Bool {
        previousPath != path || previousIdentity != identity
    }
    struct Clicks {
        private var previous: UUID?
        mutating func down(id: UUID, clickCount: Int) -> Bool {
            let double = previous == id && clickCount >= 2
            previous = id
            return double
        }
    }
    struct Watermark {
        private(set) var birth: Date?
        private(set) var name = ""
        mutating func resetForFolderChange() { birth = nil; name = "" }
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
