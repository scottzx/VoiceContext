import Foundation

/// Reads and writes `Generated/<recordingID>/action-confirmations.json` in the
/// public VoiceContext tree, then mirrors it best-effort. The local write always
/// happens first, so offline or mirror failures never lose a confirmation.
public actor ActionConfirmationStore {
    public static let shared = ActionConfirmationStore()

    private let rootURL: URL
    private let fileManager: FileManager
    private let iCloudMirror: PublicDocumentiCloudMirror
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(
        rootURL: URL = PublicDocumentContainer.localRootURL(),
        fileManager: FileManager = .default,
        iCloudMirror: PublicDocumentiCloudMirror? = nil
    ) {
        self.rootURL = rootURL
        self.fileManager = fileManager
        self.iCloudMirror = iCloudMirror
            ?? PublicDocumentiCloudMirror(localRootURL: rootURL, fileManager: fileManager)
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    static func relativePath(recordingID: UUID) -> String {
        PublicDocumentLayout.actionConfirmationsRelativePath(recordingID: recordingID)
    }

    private func localURL(recordingID: UUID) throws -> URL {
        try PublicDocumentFileIO.resolveURL(
            rootURL: rootURL,
            relativePath: Self.relativePath(recordingID: recordingID)
        )
    }

    /// Reads the persisted confirmation document, or nil when none exists yet.
    public func document(for recordingID: UUID) async -> ActionConfirmationDocument? {
        guard let url = try? localURL(recordingID: recordingID),
              fileManager.fileExists(atPath: url.path) else { return nil }
        guard let data = try? PublicDocumentFileIO.readCompletedData(at: url) else { return nil }
        return try? decoder.decode(ActionConfirmationDocument.self, from: data)
    }

    /// Persists the confirmation entries for a recording and mirrors them.
    /// The local document is the source of truth; a mirror failure only sets
    /// `needs_attention` and never rolls the local confirmation back.
    public func save(_ incoming: ActionConfirmationDocument, for recordingID: UUID) async {
        var merged = (await document(for: recordingID))
            ?? ActionConfirmationDocument(
                recordingID: recordingID.uuidString,
                sourceRevision: incoming.sourceRevision
            )
        merged.merge(incoming)
        merged.revision += 1
        merged.updatedAt = Date()

        guard let url = try? localURL(recordingID: recordingID),
              let data = try? encoder.encode(merged) else { return }
        do {
            try PublicDocumentFileIO.writeAtomically(data, to: url, fileManager: fileManager)
        } catch {
            let attention = DocumentSyncAttention.classify(error: error)
            await MainActor.run { DocumentSyncStatusCenter.shared.record(attention) }
            return
        }

        let result = await iCloudMirror.mirrorConfirmationDocument(
            at: Self.relativePath(recordingID: recordingID)
        )
        await MainActor.run { DocumentSyncStatusCenter.shared.record(publicMirror: result) }
    }
}
