import Foundation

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
        let visibleExternalWindows: [Rect]
        let windowListComplete: Bool
        let identityAtDisplay: Identity
        let identityBeforeStage: Identity
        let identityAfterStage: Identity
        let identityAtDrop: Identity?
        let sizeBeforeStage: UInt64
        let sizeAfterStage: UInt64
        let sizeAtDrop: UInt64?
        let modifiedBeforeStage: Date
        let modifiedAfterStage: Date
        let modifiedAtDrop: Date?
        let dragStarted: Date
        let cleanupEnabled: Bool
        let trayEnabled: Bool
    }
    struct Pending { let itemID: UUID; let deadline: Date }
    struct Ledger {
        private(set) var pending: [UUID: Pending] = [:]
        private(set) var requested: Set<UUID> = []
        mutating func arm(_ itemID: UUID, at date: Date) -> Pending? {
            guard !requested.contains(itemID), pending[itemID] == nil else { return nil }
            let value = Pending(itemID:itemID,deadline:date.addingTimeInterval(2))
            pending[itemID] = value
            return value
        }
        mutating func cancelAll() { pending.removeAll() }
        mutating func cancel(_ itemID: UUID) { pending.removeValue(forKey:itemID) }
        mutating func takeDue(_ itemID: UUID, now: Date, cleanupEnabled: Bool, trayEnabled: Bool) -> Bool {
            guard let job = pending[itemID], job.deadline <= now else { return false }
            pending.removeValue(forKey:itemID)
            guard cleanupEnabled, trayEnabled, !requested.contains(itemID) else { return false }
            requested.insert(itemID)
            return true
        }
    }

    static func shouldArm(_ e: Evidence) -> Bool {
        guard e.cleanupEnabled, e.trayEnabled, e.windowListComplete, e.trigger == .drag, e.operation == .copy,
              !e.visibleViddyWindows.contains(where: { $0.contains(e.endpoint) }),
              !e.visibleExternalWindows.contains(where: { $0.contains(e.endpoint) }),
              e.identityAtDisplay == e.identityBeforeStage,
              e.identityBeforeStage == e.identityAfterStage,
              e.identityAfterStage == e.identityAtDrop,
              e.sizeBeforeStage == e.sizeAfterStage, e.sizeAfterStage == e.sizeAtDrop,
              e.modifiedBeforeStage == e.modifiedAfterStage, e.modifiedAfterStage == e.modifiedAtDrop,
              e.modifiedAfterStage <= e.dragStarted.addingTimeInterval(-30) else { return false }
        return true
    }
}
