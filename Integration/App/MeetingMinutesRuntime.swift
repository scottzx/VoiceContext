import Foundation

/// The meeting-minutes run surface.
///
/// One source, two steps, one restricted tool set: the model may read, create
/// and edit text files, manage Yima local todos, and nothing else. There is no `shell_execute` and no
/// `browser_use`, so a minutes run has no way to reach the network — the
/// restriction is the registered runtime policy, not a line of prompt. A model
/// that asks for `shell_execute` anyway is refused before dispatch.
enum MeetingMinutesRuntime {
    /// Source name the runtime policy is registered under.
    static let source = "meeting_minutes"
    /// The only tools a minutes run may call. `memory_get` is read-only: it
    /// lets the run look up the assistant's confirmed notes and project
    /// conventions so the transcript's terms have context. `yima_items` lets
    /// a confirmed action be written to Yima's local todos.
    static let allowedTools: Set<String> = ["file_read", "file_write", "file_edit", "memory_get", "yima_items"]
    /// Tools that stay unreachable even if a later policy widens the allow list.
    /// `memory_write` is deliberately here: a minutes run reads background,
    /// it never records the meeting into the long-term log.
    static let blockedTools: Set<String> = [
        "shell_execute", "browser_use",
        "spawn_subagent", "spawn_cloud_subagent", "check_subagent",
        "message_subagent", "stop_subagent",
        "memory_write", "user_ask",
    ]

    /// Sandbox root the model reads the snapshot from and writes results into.
    static let sharedRoot = "/var/minis/shared/VoiceContext"
    /// Published, read-only snapshot of the app's public documents.
    static let sourceRoot = "\(sharedRoot)/Source"
    /// Derived results; the minutes workspace lists this directory.
    static let generatedRoot = "\(sharedRoot)/Generated"

    /// Artifact file names. They are also what the minutes workspace shows.
    static let polishedArtifactName = "polished-transcript.md"
    static let minutesArtifactName = "meeting-minutes.md"
    // Coverage state is derived from the artifact headers (`来源 revision`),
    // not from a separate state file, so there is no second source to drift.

    /// Snapshot path for one published file. `relativePath` is the path the
    /// recorder published (`Transcripts/<id>.json`, or a meeting directory).
    static func sourcePath(_ relativePath: String) -> String {
        "\(sourceRoot)/\(relativePath)"
    }

    /// Path of a published file relative to the public document root.
    ///
    /// A directory walk resolves `/var` to `/private/var`. Slicing that path
    /// against the unresolved root drops the wrong prefix, so the snapshot is
    /// written somewhere the minutes run cannot read.
    static func relativePath(ofFile filePath: String, underRoot rootPath: String) -> String? {
        let file = URL(fileURLWithPath: filePath).resolvingSymlinksInPath().standardizedFileURL.path
        var root = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
        if root.hasSuffix("/") { root.removeLast() }
        if let relative = pathSuffix(of: file, under: root) { return relative }
        // A walk can return /private/var while the document root is still /var,
        // and a missing path is not resolved by the filesystem.
        return pathSuffix(of: strippingPrivatePrefix(file), under: strippingPrivatePrefix(root))
    }

    private static func strippingPrivatePrefix(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    private static func pathSuffix(of file: String, under root: String) -> String? {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard file.hasPrefix(prefix) else { return nil }
        let parts = file.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    /// Joins a published relative path one component at a time. A single
    /// `appendingPathComponent` of a slash-containing string is not a directory.
    static func appending(relativePath: String, to root: URL) -> URL? {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard !relativePath.hasPrefix("/"), !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        return parts.reduce(root) { $0.appendingPathComponent($1) }
    }

    static var templatePath: String { "\(sourceRoot)/Templates/default-meeting-minutes.md" }

    static func polishedArtifactPath(recordingID: String) -> String {
        "\(generatedRoot)/\(recordingID)/\(polishedArtifactName)"
    }

    static func minutesArtifactPath(recordingID: String) -> String {
        "\(generatedRoot)/\(recordingID)/\(minutesArtifactName)"
    }

    /// Reads `来源 revision：12` from an artifact header. Missing means the
    /// file cannot be matched to a transcript version.
    static func sourceRevision(in markdown: String) -> Int? {
        for line in markdown.split(whereSeparator: \.isNewline).prefix(12) {
            let text = String(line)
            guard text.contains("revision") else { continue }
            let digits = text.split(whereSeparator: { !$0.isNumber }).last.map(String.init) ?? ""
            if let value = Int(digits) { return value }
        }
        return nil
    }
}
