import Foundation
import Testing
@testable import speech_note

/// M-08: action-confirmation state is local-first and mirrored best-effort.
/// The local document is the source of truth, `request_id` merges dedupe, and a
/// mirror failure never drops the local confirmation.
struct ActionConfirmationTests {
    @Test func mergeDeduplicatesByRequestIDAndKeepsDistinctEntries() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        var document = ActionConfirmationDocument(recordingID: "rec-1")
        document.entries = [
            .init(title: "甲", requestID: "r1", status: .pending, updatedAt: older),
            .init(title: "乙", requestID: "r2", status: .created, updatedAt: newer),
        ]
        let incoming = ActionConfirmationDocument(recordingID: "rec-1", sourceRevision: 3)
        incoming.entries = [
            // Same request id, newer: replaces the pending entry.
            .init(title: "甲", requestID: "r1", status: .created, updatedAt: newer),
            // Same request id, not newer: must not overwrite the local created entry.
            .init(title: "乙", requestID: "r2", status: .pending, updatedAt: older),
            // New candidate: appended, nothing dropped.
            .init(title: "丙", requestID: "r3", status: .pending, updatedAt: newer),
        ]
        document.merge(incoming)

        #expect(document.sourceRevision == 3)
        #expect(document.entries.count == 3)
        #expect(document.entries.first { $0.requestID == "r1" }?.status == .created)
        #expect(document.entries.first { $0.requestID == "r2" }?.status == .created)
        #expect(document.entries.first { $0.requestID == "r3" }?.status == .pending)
    }

    @Test func mergeFallsBackToTitleForPendingEntriesWithoutRequestID() {
        var document = ActionConfirmationDocument(recordingID: "rec-2")
        document.entries = [.init(title: "甲", status: .pending, updatedAt: Date(timeIntervalSince1970: 1_000))]
        let incoming = ActionConfirmationDocument(recordingID: "rec-2")
        incoming.entries = [.init(title: "甲", status: .pending, updatedAt: Date(timeIntervalSince1970: 2_000))]
        document.merge(incoming)
        #expect(document.entries.count == 1)
        #expect(document.entries.first?.title == "甲")
    }

    @Test func storeWritesLocalFirstThenMirrorsAndReadsBack() async throws {
        let root = temporaryDirectory("ConfirmLocal")
        let cloud = temporaryDirectory("ConfirmCloud")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: cloud)
        }
        let mirror = PublicDocumentiCloudMirror(
            localRootURL: root,
            configuration: .init(
                isDocumentSyncEnabled: { true },
                ubiquityDocumentsURL: { cloud }
            )
        )
        let store = ActionConfirmationStore(rootURL: root, iCloudMirror: mirror)
        let recordingID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let requestID = UUID().uuidString
        let document = ActionConfirmationDocument(
            recordingID: recordingID.uuidString,
            sourceRevision: 2,
            entries: [.init(title: "甲", requestID: requestID, todoID: requestID, status: .created)]
        )
        await store.save(document, for: recordingID)

        // Local durable record exists and reads back identically.
        let readBack = await store.document(for: recordingID)
        #expect(readBack?.recordingID == recordingID.uuidString)
        #expect(readBack?.sourceRevision == 2)
        #expect(readBack?.entries.first?.status == .created)
        #expect(readBack?.entries.first?.todoID == requestID)

        // Same mirrored path under the public tree.
        let mirroredURL = cloud.appendingPathComponent(
            ActionConfirmationStore.relativePath(recordingID: recordingID)
        )
        #expect(FileManager.default.fileExists(atPath: mirroredURL.path))
    }

    @Test func storeKeepsLocalConfirmationWhenMirrorWriteFails() async throws {
        let root = temporaryDirectory("ConfirmFailLocal")
        let cloud = temporaryDirectory("ConfirmFailCloud")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: cloud)
        }
        let failingWriter: PublicDocumentiCloudMirror.AtomicWriter = { _, _ in
            throw PublicDocumentFileIO.FileIOError.insufficientSpace
        }
        let mirror = PublicDocumentiCloudMirror(
            localRootURL: root,
            configuration: .init(
                isDocumentSyncEnabled: { true },
                ubiquityDocumentsURL: { cloud },
                atomicWriter: failingWriter
            )
        )
        let store = ActionConfirmationStore(rootURL: root, iCloudMirror: mirror)
        let recordingID = UUID(uuidString: "22222222-3333-4444-5555-666666666666")!
        await store.save(
            ActionConfirmationDocument(
                recordingID: recordingID.uuidString,
                entries: [.init(title: "甲", requestID: UUID().uuidString, status: .created)]
            ),
            for: recordingID
        )

        // The local confirmation survives; the mirror failure only surfaces attention.
        let readBack = await store.document(for: recordingID)
        #expect(readBack?.entries.first?.status == .created)
        let localURL = root.appendingPathComponent(
            ActionConfirmationStore.relativePath(recordingID: recordingID)
        )
        #expect(FileManager.default.fileExists(atPath: localURL.path))
    }

    private func temporaryDirectory(_ prefix: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
