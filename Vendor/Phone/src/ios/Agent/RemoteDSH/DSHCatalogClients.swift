import Foundation

/// One catalog client per origin and token.
///
/// Rebuilding the session list used to repeat the token exchange; keeping the
/// client means the credential already in hand is reused instead. A conversation
/// keeps its own client because a socket retires the Peer that named it.
@MainActor
enum DSHCatalogClients {
    private static var entries: [String: DSHClient] = [:]

    static func client(origin: String, token: String, make: () -> DSHClient) -> DSHClient {
        let key = origin + "\n" + token
        if let existing = entries[key] { return existing }
        // A rotated token supersedes every client still holding the old one.
        for stale in entries.keys where stale.hasPrefix(origin + "\n") {
            entries.removeValue(forKey: stale)?.disconnect()
        }
        let client = make()
        entries[key] = client
        return client
    }

    static func discard(origin: String, token: String) {
        entries.removeValue(forKey: origin + "\n" + token)?.disconnect()
    }

    static func reset() {
        for client in entries.values { client.disconnect() }
        entries.removeAll()
    }
}
