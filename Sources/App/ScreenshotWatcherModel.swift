import Foundation

enum ScreenshotWatcherModel {
    static let filenamePattern = #"^(?:Screenshot \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2}(?: (?:AM|PM))?(?: \(\d+\))?\.(?:png|jpg|jpeg|heic|tiff)|Screen Recording \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2}(?: (?:AM|PM))?(?: \(\d+\))?\.(?:mov|mp4))\z"#
    struct Identity: Hashable, Comparable {
        let inode: UInt64
        let name: String
        static func < (a: Self, b: Self) -> Bool { a.inode == b.inode ? a.name < b.name : a.inode < b.inode }
    }
    struct Candidate { let identity: Identity; let birth: Date; let firstSeen: Date; var size: UInt64; var stableReads: Int; var lastRead: Date; var unchangedSince: UInt64 }
    static func accepts(_ name: String) -> Bool { name.range(of: filenamePattern, options: .regularExpression) != nil }
    static func isRecording(_ name: String) -> Bool { name.hasPrefix("Screen Recording ") && accepts(name) }
    static func recordingStable(size: UInt64, previousSize: UInt64, unchangedFor: TimeInterval) -> Bool {
        size > 0 && size == previousSize && unchangedFor >= 1.5
    }
    static func stable(size: UInt64, previousSize: UInt64, stableReads: Int) -> Bool { size > 0 && size == previousSize && stableReads >= 1 }
    static func markHandled(_ id: Identity, in handled: Set<Identity>) -> Set<Identity> { handled.union([id]) }
    enum Inspection { case deliver, expire, retry }
    // After the wall-clock deadline, only a completed write inside the original
    // window can pass the final stable decode. Late writes never extend the window.
    static func withinDeliveryWindow(firstSeen: Date, modified: Date?, now: Date) -> Bool {
        guard pendingExpired(firstSeen: firstSeen, now: now) else { return true }
        guard let modified else { return false }
        return modified >= firstSeen && modified <= firstSeen.addingTimeInterval(30)
    }
    static func inspection(ready: Bool, firstSeen: Date, modified: Date?, now: Date) -> Inspection {
        if ready && withinDeliveryWindow(firstSeen: firstSeen, modified: modified, now: now) { return .deliver }
        return pendingExpired(firstSeen: firstSeen, now: now) ? .expire : .retry
    }
    static func shouldDecode(stable: Bool, firstSeen: Date, modified: Date?, now: Date) -> Bool {
        withinDeliveryWindow(firstSeen: firstSeen, modified: modified, now: now) && (stable || pendingExpired(firstSeen: firstSeen, now: now))
    }
    static func pendingExpired(firstSeen: Date, now: Date) -> Bool { now.timeIntervalSince(firstSeen) >= 30 }
    static func eligibleFile(isRegular: Bool, isSymlink: Bool) -> Bool { isRegular && !isSymlink }
    static func baseline(_ identities: Set<Identity>) -> (handled: Set<Identity>, pending: Set<Identity>) { (identities, []) }
    static func reconcile(existing: Set<Identity>, handled: Set<Identity>, pending: Set<Identity>) -> (handled: Set<Identity>, pending: Set<Identity>) {
        let live = existing.subtracting(handled)
        return (handled.intersection(existing), pending.intersection(live).union(live))
    }
    static func latest<T>(_ items: [T], birth: (T) -> Date, name: (T) -> String) -> T? {
        items.sorted { birth($0) == birth($1) ? name($0) > name($1) : birth($0) > birth($1) }.first
    }
}
