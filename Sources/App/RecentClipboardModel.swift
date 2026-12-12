import Foundation

/// Foundation-only projection for the clipboard pop-up. The caller supplies history newest-first or
/// arbitrary order; this model owns ordering, restorable filtering, and the five-row limit.
enum RecentClipboardModel {
    struct Entry {
        let id: UUID
        let date: Date
        let preview: String
        let isRestorable: Bool
    }
    struct Row {
        let id: UUID
        let date: Date
        let text: String
    }
    static func rows(_ entries: [Entry]) -> [Row] {
        entries.filter(\.isRestorable)
            .sorted { $0.date == $1.date ? $0.id.uuidString > $1.id.uuidString : $0.date > $1.date }
            .prefix(5).map { Row(id: $0.id, date: $0.date, text: $0.preview) }
    }
}
