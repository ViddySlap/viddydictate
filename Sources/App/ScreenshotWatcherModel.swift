import Foundation

enum ScreenshotWatcherModel {
    static let filenamePattern = #"^(?:Screenshot \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2}(?:[ \x{202F}\x{00A0}](?:AM|PM))?(?: \(\d+\))?\.(?:png|jpg|jpeg|heic|tiff)|Screen Recording \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2}(?:[ \x{202F}\x{00A0}](?:AM|PM))?(?: \(\d+\))?\.(?:mov|mp4))\z"#
    struct Identity: Hashable, Comparable {
        let inode: UInt64
        let name: String
        static func < (a: Self, b: Self) -> Bool { a.inode == b.inode ? a.name < b.name : a.inode < b.inode }
    }
    struct Candidate {
        let identity: Identity; let birth: Date; let firstSeen: Date
        let firstSeenUptime = DispatchTime.now().uptimeNanoseconds
        var size: UInt64; var stableReads: Int; var lastRead: Date; var unchangedSince: UInt64
        func elapsed(at uptime: UInt64) -> TimeInterval { Double(uptime - firstSeenUptime) / 1_000_000_000 }
    }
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
    static func withinDeliveryWindow(firstSeen: Date, modified: Date?, now: Date, elapsed: TimeInterval? = nil) -> Bool {
        guard pendingExpired(firstSeen: firstSeen, now: now, elapsed: elapsed) else { return true }
        guard let modified else { return false }
        return modified >= firstSeen && modified <= firstSeen.addingTimeInterval(30)
    }
    static func inspection(ready: Bool, firstSeen: Date, modified: Date?, now: Date, elapsed: TimeInterval? = nil) -> Inspection {
        if ready && withinDeliveryWindow(firstSeen: firstSeen, modified: modified, now: now, elapsed: elapsed) { return .deliver }
        return pendingExpired(firstSeen: firstSeen, now: now, elapsed: elapsed) ? .expire : .retry
    }
    static func shouldDecode(stable: Bool, firstSeen: Date, modified: Date?, now: Date, elapsed: TimeInterval? = nil) -> Bool {
        withinDeliveryWindow(firstSeen: firstSeen, modified: modified, now: now, elapsed: elapsed) && (stable || pendingExpired(firstSeen: firstSeen, now: now, elapsed: elapsed))
    }
    // Wall time covers sleep; monotonic time prevents a clock rollback extending retries.
    static func pendingExpired(firstSeen: Date, now: Date, elapsed: TimeInterval? = nil) -> Bool { max(now.timeIntervalSince(firstSeen), elapsed ?? 0) >= 30 }
    static func eligibleFile(isRegular: Bool, isSymlink: Bool) -> Bool { isRegular && !isSymlink }
    static func baseline(_ identities: Set<Identity>) -> (handled: Set<Identity>, pending: Set<Identity>) { (identities, []) }
    static func reconcile(existing: Set<Identity>, handled: Set<Identity>, pending: Set<Identity>) -> (handled: Set<Identity>, pending: Set<Identity>) {
        let live = existing.subtracting(handled)
        return (handled.intersection(existing), pending.intersection(live).union(live))
    }
    // Compare naming styles equally without changing the actual file identity/path.
    static func orderingName(_ name: String) -> String {
        name.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }
    static func latest<T>(_ items: [T], birth: (T) -> Date, name: (T) -> String) -> T? {
        items.sorted { birth($0) == birth($1) ? orderingName(name($0)) > orderingName(name($1)) : birth($0) > birth($1) }.first
    }
}
