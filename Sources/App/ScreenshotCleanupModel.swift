import Foundation
import Dispatch

/// Policy and pending-request ledger for screenshot tray drag cleanup.
enum ScreenshotCleanupModel {
    enum Operation: Equatable { case copy, move, delete, none }
    enum Trigger: Equatable { case drag, show, timeout, dismiss, replacement, singleClick, doubleClick, showInFinder, copyImage, copyFilePath }
    struct Point { let x: Double; let y: Double }
    struct Rect {
        let x: Double; let y: Double; let width: Double; let height: Double
        func contains(_ point: Point) -> Bool {
            point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
        }
    }
    struct Identity: Equatable { let inode: UInt64; let birth: Date }
    struct Evidence {
        let itemID: UUID
        let operation: Operation
        let trigger: Trigger
        let endpoint: Point
        let visibleViddyWindows: [Rect]
        let identityAtDisplay: Identity
        let identityBeforeStage: Identity
        let identityAfterStage: Identity?
        let identityAtDrop: Identity?
        let sizeBeforeStage: UInt64
        let sizeAfterStage: UInt64?
        let sizeAtDrop: UInt64?
        let modifiedBeforeStage: Date
        let modifiedAfterStage: Date?
        let modifiedAtDrop: Date?
        let dragStarted: Date
        let cleanupEnabled: Bool
        let trayEnabled: Bool
    }
    struct Snapshot {
        let identity: Identity
        let size: UInt64
        let modified: Date
        init(_ file: ScreenshotTrayModel.OpenFile) {
            identity = .init(inode:file.identity.inode,birth:file.identity.birth)
            size = file.size
            modified = file.modified
        }
    }
    struct StagedCopy {
        let url: URL
        let before: Snapshot
        let after: Snapshot?
    }
    // A complete copy remains usable even if the original changes afterwards.
    // The snapshots decide cleanup eligibility only, at drag completion.
    static func verifiedCopy(at url: URL, byteCount: Int, before: Snapshot, after: Snapshot?) -> StagedCopy? {
        guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              size == byteCount else { return nil }
        return StagedCopy(url:url,before:before,after:after)
    }
    struct Pending { let itemID: UUID; let token: UUID; let deadline: DispatchTime }
    struct Ledger {
        private(set) var pending: [UUID: Pending] = [:]
        private(set) var requested: Set<UUID> = []
        mutating func arm(_ itemID: UUID, at time: DispatchTime) -> Pending? {
            guard !requested.contains(itemID), pending[itemID] == nil else { return nil }
            let value = Pending(itemID:itemID,token:UUID(),deadline:time + .seconds(2))
            pending[itemID] = value
            return value
        }
        mutating func cancelAll() { pending.removeAll() }
        mutating func cancel(_ itemID: UUID) { pending.removeValue(forKey:itemID) }
        mutating func takeDue(_ itemID: UUID, token: UUID, now: DispatchTime, cleanupEnabled: Bool, trayEnabled: Bool) -> Bool {
            guard let job = pending[itemID], job.token == token, job.deadline <= now else { return false }
            pending.removeValue(forKey:itemID)
            return cleanupEnabled && trayEnabled && !requested.contains(itemID)
        }
        // Called immediately before issuing Trash, after the final source check.
        mutating func markRequested(_ itemID: UUID) -> Bool {
            requested.insert(itemID).inserted
        }
    }

    static func shouldArm(_ e: Evidence) -> Bool {
        guard e.cleanupEnabled, e.trayEnabled, e.trigger == .drag, e.operation == .copy,
              !e.visibleViddyWindows.contains(where: { $0.contains(e.endpoint) }),
              e.identityAtDisplay == e.identityBeforeStage,
              e.identityBeforeStage == e.identityAfterStage,
              e.identityAfterStage == e.identityAtDrop,
              e.sizeBeforeStage == e.sizeAfterStage, e.sizeAfterStage == e.sizeAtDrop,
              e.modifiedBeforeStage == e.modifiedAfterStage, e.modifiedAfterStage == e.modifiedAtDrop,
              e.modifiedBeforeStage <= e.dragStarted.addingTimeInterval(-30) else { return false }
        return true
    }
}
