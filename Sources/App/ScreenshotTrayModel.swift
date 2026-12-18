import Foundation
import CoreFoundation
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
    typealias Metadata = Snapshot
    struct Snapshot: Equatable { let identity: FileIdentity; let size: UInt64; let modified: Date }
    static func unchanged(before: Snapshot, after: Snapshot?, pathSnapshot: Snapshot?) -> Bool {
        after == before && pathSnapshot == after
    }
    static func gestureIsCurrent(itemID: UUID?, expectedID: UUID, gestureID: UUID?, expectedGestureID: UUID) -> Bool {
        itemID == expectedID && gestureID == expectedGestureID
    }
    // Main cancels; the staging worker reads between chunks. No AppKit state crosses queues.
    final class StageCancellation {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }
    static let copyChunkSize = 1024 * 1024
    static func copyReadSize(remaining: UInt64) -> Int { Int(min(remaining, UInt64(copyChunkSize))) }
    // lstat needs directory search permission, not read permission on the entry.
    static func metadata(at url: URL) -> Metadata? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else { return nil }
        return Metadata(identity: OpenFile.identity(info), size: UInt64(info.st_size), modified: OpenFile.modified(info))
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
        var snapshot: Snapshot { .init(identity:identity,size:size,modified:modified) }
        func restat() -> Snapshot? {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_size >= 0 else { return nil }
            return .init(identity:Self.identity(info),size:UInt64(info.st_size),modified:Self.modified(info))
        }
        func verifiedSnapshot(at url: URL) -> Snapshot? {
            let after = restat()
            let pathSnapshot = ScreenshotTrayModel.metadata(at:url)
            return ScreenshotTrayModel.unchanged(before:snapshot,after:after,pathSnapshot:pathSnapshot) ? after : nil
        }
        // Copy only the captured size, so an active writer cannot prolong staging.
        // Handles short reads/writes and EINTR with one fixed-size buffer.
        func copyChunks(to url: URL, sourceURL: URL, cancelled: () -> Bool = { false }) -> Bool {
            guard !cancelled(), lseek(fd,0,SEEK_SET) == 0 else { return false }
            let output = open(url.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
            guard output >= 0 else { return false }
            var complete = false
            defer { close(output); if !complete { try? FileManager.default.removeItem(at:url) } }
            var remaining=size, buffer=[UInt8](repeating:0,count:ScreenshotTrayModel.copyChunkSize)
            while remaining > 0 {
                guard !cancelled() else { return false }
                let count=buffer.withUnsafeMutableBytes { read(fd,$0.baseAddress!,ScreenshotTrayModel.copyReadSize(remaining:remaining)) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                var offset=0
                while offset < count {
                    guard !cancelled() else { return false }
                    let written=buffer.withUnsafeBytes { write(output,$0.baseAddress!.advanced(by:offset),count-offset) }
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { return false }
                    offset += written
                }
                remaining -= UInt64(count)
            }
            var copied=stat()
            guard !cancelled(), fsync(output) == 0, !cancelled(), fstat(output,&copied) == 0, copied.st_size >= 0,
                  UInt64(copied.st_size) == size, verifiedSnapshot(at:sourceURL) != nil, !cancelled() else { return false }
            complete = true
            return true
        }
        fileprivate static func identity(_ info: stat) -> FileIdentity {
#if canImport(Darwin)
            let birth = info.st_birthtimespec
#else
            let birth = info.st_ctim
#endif
            return FileIdentity(inode: UInt64(info.st_ino), birth: Date(timeIntervalSince1970: Double(birth.tv_sec) + Double(birth.tv_nsec) / 1_000_000_000))
        }
        fileprivate static func modified(_ info: stat) -> Date {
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
        let point = CustomPoint(u: corner == .lowerLeft || corner == .upperLeft ? 0 : 1,
                                v: corner == .lowerLeft || corner == .lowerRight ? 0 : 1)
        let area = cornerArea(size: size, visible: visible, inset: inset)
        let fit = fitted(size, in: area)
        return Rect(x: area.x + point.u * max(0, area.width - fit.width), y: area.y + point.v * max(0, area.height - fit.height), width: fit.width, height: fit.height)
    }
    static func displayIndex(pointer: Rect, frames: [Rect]) -> Int { frames.indices.min { distance(pointer, frames[$0]) < distance(pointer, frames[$1]) } ?? 0 }
    private static func distance(_ a: Rect, _ b: Rect) -> Double { let dx = max(b.x-a.x-a.width, a.x-b.x-b.width, 0); let dy = max(b.y-a.y-a.height, a.y-b.y-b.height, 0); return dx*dx+dy*dy }
    static func dragDirectory(home: URL, bundleID: String, id: UUID) -> URL { home.appendingPathComponent("Library/Caches/\(bundleID)/tray-drag/\(id.uuidString)") }
    static func sidecarDeadline(_ start: Date) -> Date { start.addingTimeInterval(24 * 3600) }
    static func expired(deadline: Date, now: Date) -> Bool { deadline <= now }
    static func showLatestAvailable(_ enabled: Bool, _ itemExists: Bool) -> Bool { enabled && itemExists }
    static func isNewer(birth: Date, name: String, than oldBirth: Date, oldName: String) -> Bool {
        birth == oldBirth ? ScreenshotWatcherModel.orderingName(name) > ScreenshotWatcherModel.orderingName(oldName) : birth > oldBirth
    }
    static func expiryIsCurrent(itemID: UUID, expectedID: UUID, token: UUID, expectedToken: UUID) -> Bool {
        itemID == expectedID && token == expectedToken
    }
}

// Desktop coordinates are points; persistent identity is independent of screen names.
extension ScreenshotTrayModel {
    enum Position: String, CaseIterable { case lowerRight, lowerLeft, upperRight, upperLeft, custom }
    static func position(_ raw: String) -> Position { Position(rawValue: raw) ?? .lowerRight }
    struct CustomPoint: Equatable {
        let u: Double
        let v: Double
        var valid: Bool { u.isFinite && v.isFinite && (0...1).contains(u) && (0...1).contains(v) }
    }
    struct CustomLocations: Equatable {
        var displays: [UUID: CustomPoint] = [:]
        var lastDisplay: UUID?
        private(set) var writable = true
        init(displays: [UUID: CustomPoint] = [:], lastDisplay: UUID? = nil) {
            self.displays = displays.filter { $0.value.valid }
            self.lastDisplay = lastDisplay
        }
        init(payload: Any?, lastDisplay: String) {
            self.init()
            guard let payload else { return }
            writable = false
            guard PropertyListSerialization.propertyList(payload, isValidFor: .binary),
                  let map = payload as? [String: Any] else { return }
            if map.isEmpty { writable = true; return }
            guard let version = map["version"] as? NSNumber, version.doubleValue == 1,
                  CFGetTypeID(version) != CFBooleanGetTypeID(),
                  let records = map["displays"] as? [String: Any] else { return }
            writable = true
            for (key, value) in records {
                guard let id = UUID(uuidString: key), let record = value as? [String: Any],
                      let u = record["u"] as? NSNumber, let v = record["v"] as? NSNumber,
                      CFGetTypeID(u) != CFBooleanGetTypeID(), CFGetTypeID(v) != CFBooleanGetTypeID() else { writable = false; continue }
                let point = CustomPoint(u: u.doubleValue, v: v.doubleValue)
                if point.valid { displays[id] = point } else { writable = false }
            }
            if let id = UUID(uuidString: lastDisplay), displays[id] != nil { self.lastDisplay = id }
        }
        var payload: [String: Any] {
            return ["version": 1, "displays": Dictionary(uniqueKeysWithValues: displays.map {
                ($0.key.uuidString, ["u": $0.value.u, "v": $0.value.v])
            })]
        }
        // A failed candidate has no mutation, including to the last-display selection.
        mutating func commit(display: UUID?, point: CustomPoint) -> Bool {
            guard writable, let display, point.valid else { return false }
            displays[display] = point
            lastDisplay = display
            return true
        }
    }
    struct Display {
        let identity: UUID?
        let visible: Rect
        let frame: Rect
        let isMain: Bool
        init(identity: UUID?, visible: Rect, frame: Rect? = nil, isMain: Bool) {
            self.identity=identity; self.visible=visible; self.frame=frame ?? visible; self.isMain=isMain
        }
    }
    struct CustomPlacement {
        let displayIndex: Int
        let frame: Rect
        let isFallback: Bool
    }
    static func safeArea(_ visible: Rect, inset: Double = 16) -> Rect {
        let margin = min(max(0, inset), max(0, visible.width) / 2, max(0, visible.height) / 2)
        return Rect(x: visible.x + margin, y: visible.y + margin,
                    width: max(0, visible.width - 2 * margin), height: max(0, visible.height - 2 * margin))
    }
    static func fitted(_ size: Size, in visible: Rect) -> Size {
        guard size.width > 0, size.height > 0 else { return Size(width: 0, height: 0) }
        let scale = min(1, max(0, visible.width) / size.width, max(0, visible.height) / size.height)
        return Size(width: size.width * scale, height: size.height * scale)
    }
    // Reduce margin before reducing the thumbnail.
    static func cornerArea(size: Size, visible: Rect, inset: Double = 16) -> Rect {
        let margin = min(max(0,inset), max(0, (visible.width - size.width) / 2), max(0, (visible.height - size.height) / 2))
        return safeArea(visible, inset: margin)
    }
    enum PresentationLevel { case floating, dockPlusOne }
    static func presentationLevel(moving: Bool, position: Position) -> PresentationLevel {
        moving || position == .custom ? .dockPlusOne : .floating
    }
    // Reduce all margins together before scaling the tile, including on tiny displays.
    static func customArea(size: Size, visible: Rect, frame: Rect? = nil) -> Rect {
        let full = frame ?? visible
        let height = max(0, min(full.y + full.height, visible.y + visible.height) - full.y)
        let factor = min(1, max(0, (full.width - size.width) / 16), max(0, (height - size.height) / 24))
        return Rect(x: full.x + 8 * factor, y: full.y + 8 * factor,
                    width: max(0, full.width - 16 * factor), height: max(0, height - 24 * factor))
    }
    static func customHover(rest: Rect, size: Size, intrinsicSize: Size, display: Display) -> Rect {
        let area = customArea(size: intrinsicSize, visible: display.visible, frame: display.frame)
        let fit = fitted(size, in: area)
        return Rect(x: min(max(rest.x + rest.width / 2 - fit.width / 2, area.x), area.x + area.width - fit.width),
                    y: min(max(rest.y + rest.height / 2 - fit.height / 2, area.y), area.y + area.height - fit.height),
                    width: fit.width, height: fit.height)
    }
    static func movePreview(proposal: Rect, pointer: Rect, size: Size, displays: [Display]) -> CustomPlacement? {
        guard let index = dropDisplay(rest: proposal, pointer: pointer, displays: displays) else { return nil }
        let display = displays[index]
        // Identity is required only at commit; preview must also work on unresolved displays.
        let area = customArea(size: size, visible: display.visible, frame: display.frame)
        let point = normalizedDrop(rest: proposal, size: size, area: area)
        return CustomPlacement(displayIndex: index,
            frame: customFrame(size: size, visible: display.visible, frame: display.frame, point: point), isFallback: false)
    }
    static func customFrame(size: Size, visible: Rect, frame: Rect? = nil, point: CustomPoint) -> Rect {
        let area = customArea(size: size, visible: visible, frame: frame), fit = fitted(size, in: area)
        let u = point.u.isFinite ? min(1, max(0, point.u)) : 0
        let v = point.v.isFinite ? min(1, max(0, point.v)) : 0
        return Rect(x: area.x + u * max(0, area.width - fit.width), y: area.y + v * max(0, area.height - fit.height), width: fit.width, height: fit.height)
    }
    static func inverseDrop(rest: Rect, visible: Rect, frame: Rect? = nil, display: UUID?, intrinsicSize: Size? = nil) -> CustomPoint? {
        guard display != nil, [rest.x, rest.y, rest.width, rest.height, visible.x, visible.y, visible.width, visible.height].allSatisfy({ $0.isFinite }),
              rest.width >= 0, rest.height >= 0, visible.width >= 0, visible.height >= 0 else { return nil }
        let size = intrinsicSize ?? Size(width: rest.width, height: rest.height)
        guard [size.width, size.height].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let full = frame ?? visible
        guard [full.x, full.y, full.width, full.height].allSatisfy({ $0.isFinite }), full.width >= 0, full.height >= 0 else { return nil }
        return normalizedDrop(rest: rest, size: size, area: customArea(size: size, visible: visible, frame: frame))
    }
    private static func normalizedDrop(rest: Rect, size: Size, area: Rect) -> CustomPoint {
        let fit = fitted(size, in: area)
        let dx = max(0, area.width - fit.width), dy = max(0, area.height - fit.height)
        return CustomPoint(u: dx > 0 ? min(1, max(0, (rest.x - area.x) / dx)) : 0,
                           v: dy > 0 ? min(1, max(0, (rest.y - area.y) / dy)) : 0)
    }
    // Separate noninteractive move hint; keep its complete frame inside the safe area.
    static func moveHintFrame(tray: Rect, visible: Rect) -> Rect {
        let width = min(220, max(0, visible.width)), height = min(24, max(0, visible.height))
        let x = min(max(tray.x + tray.width / 2 - width / 2, visible.x), visible.x + visible.width - width)
        let above = tray.y + tray.height + 8
        let proposedY = above + height <= visible.y + visible.height ? above : tray.y - height - 8
        let y = min(max(proposedY, visible.y), visible.y + visible.height - height)
        return Rect(x: x, y: y, width: width, height: height)
    }
    static func dropDisplay(rest: Rect, pointer: Rect, displays: [Display]) -> Int? {
        let cx = rest.x + rest.width / 2, cy = rest.y + rest.height / 2
        if let index = displays.firstIndex(where: { cx >= $0.frame.x && cx <= $0.frame.x + $0.frame.width && cy >= $0.frame.y && cy <= $0.frame.y + $0.frame.height }) { return index }
        let areas = displays.map { screen in
            max(0, min(rest.x + rest.width, screen.frame.x + screen.frame.width) - max(rest.x, screen.frame.x)) *
            max(0, min(rest.y + rest.height, screen.frame.y + screen.frame.height) - max(rest.y, screen.frame.y))
        }
        if let index = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[index] > 0 { return index }
        return displays.firstIndex { pointer.x >= $0.frame.x && pointer.x <= $0.frame.x + $0.frame.width && pointer.y >= $0.frame.y && pointer.y <= $0.frame.y + $0.frame.height }
    }
    static func customPlacement(size: Size, locations: CustomLocations, displays: [Display]) -> CustomPlacement? {
        guard let id = locations.lastDisplay, let point = locations.displays[id], !displays.isEmpty else { return nil }
        let saved = displays.firstIndex { $0.identity == id }
        let index = saved ?? displays.firstIndex { $0.isMain } ?? 0
        return CustomPlacement(displayIndex: index, frame: customFrame(size: size, visible: displays[index].visible, frame: displays[index].frame, point: point), isFallback: saved == nil)
    }
}
