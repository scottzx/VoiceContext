import Foundation

/// Per-recording record of which minutes action candidates were checked and
/// confirmed into Yima local todos.
///
/// Local-first: the JSON document is the durable local record and is mirrored
/// to the public iCloud container by the same conflict-preserving pass used
/// for transcripts. Confirmations are append-only by `request_id` (a new
/// candidate gets a new id at confirm time). When the same id appears on both
/// sides the newer `updated_at` wins; independent changes are preserved as
/// conflict copies by `PublicDocumentiCloudMirror` and surfaced as
/// `needs_attention`, so neither side is silently overwritten or dropped.
public struct ActionConfirmationDocument: Codable, Equatable, Sendable {
    public static let schema = "voice-context/action-confirmations@1"

    public let schema: String
    public let recordingID: String
    public var sourceRevision: Int?
    public var updatedAt: Date
    public var revision: Int
    public var entries: [Entry]

    public init(
        recordingID: String,
        sourceRevision: Int? = nil,
        entries: [Entry] = []
    ) {
        self.schema = Self.schema
        self.recordingID = recordingID
        self.sourceRevision = sourceRevision
        self.updatedAt = Date()
        self.revision = 0
        self.entries = entries
    }

    /// Combines `other` into this document. Entries with the same `request_id`
    /// (or the same pending title when no request id exists yet) collapse to the
    /// strictly newer `updated_at`; an equally-old incoming entry never
    /// overwrites the local one. Distinct entries are all kept, so nothing is
    /// dropped.
    public mutating func merge(_ other: ActionConfirmationDocument) {
        for entry in other.entries {
            if let requestID = entry.requestID,
               let index = entries.firstIndex(where: { $0.requestID == requestID }) {
                if entry.updatedAt > entries[index].updatedAt {
                    entries[index] = entry
                }
                continue
            }
            if entry.requestID == nil,
               let index = entries.firstIndex(
                   where: { $0.requestID == nil && $0.title == entry.title }
               ) {
                if entry.updatedAt > entries[index].updatedAt {
                    entries[index] = entry
                }
                continue
            }
            entries.append(entry)
        }
        if other.sourceRevision != nil {
            sourceRevision = other.sourceRevision
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let title: String
        public var requestID: String?
        public var todoID: String?
        public var receipt: String?
        public var status: Status
        public var updatedAt: Date

        public enum Status: String, Codable, Sendable {
            case pending
            case created
            case failed
            case deleted
        }

        public init(
            title: String,
            requestID: String? = nil,
            todoID: String? = nil,
            receipt: String? = nil,
            status: Status,
            updatedAt: Date = Date()
        ) {
            self.title = title
            self.requestID = requestID
            self.todoID = todoID
            self.receipt = receipt
            self.status = status
            self.updatedAt = updatedAt
        }
    }
}
