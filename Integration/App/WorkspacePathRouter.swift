import Foundation

/// External folder mounted under `/var/minis/mounts/<alias>`.
public struct WorkspaceExternalMount: Sendable, Equatable {
    public let alias: String
    public let hostURL: URL
    public let isWritable: Bool

    public init(alias: String, hostURL: URL, isWritable: Bool) {
        self.alias = alias
        self.hostURL = hostURL
        self.isWritable = isWritable
    }
}

/// Pure-Swift sandbox path router mapping `/var/minis/...` logical paths and
/// `minis://...` URLs directly to host persistent directories and external
/// mounted folders, without iSH / fakefs / `meta.db`.
///
/// Security invariants:
/// - Rejects relative paths, null bytes, and any `..` path component.
/// - Strictly denies `/var/minis/mcp-servers` and `minis://mcp-servers/...` so
///   LLM file tools can never read or write MCP credentials.
/// - Never falls back to `Documents/alpine-rootfs/data`.
/// - Enforces read-only external mounts on write resolution (`forWrite == true`).
public final class WorkspacePathRouter: @unchecked Sendable {
    public static let shared = WorkspacePathRouter()

    private static let perSessionBuckets: Set<String> = [
        "workspace",
        "attachments",
        "offloads",
        "browser",
    ]

    private static let deniedBuckets: Set<String> = [
        "mcp-servers",
    ]

    private let minisPersistentBaseProvider: () -> URL
    private let memoryDirProvider: () -> URL
    private let skillsDirProvider: () -> URL
    private let sharedDirProvider: () -> URL
    private let mcpServersDirProvider: () -> URL

    private let lock = NSLock()
    private var mountsStorage: [WorkspaceExternalMount] = []

    /// Designated testable initializer with explicit host directories.
    public init(
        minisPersistentBase: URL,
        memoryDir: URL,
        skillsDir: URL,
        sharedDir: URL,
        mcpServersDir: URL
    ) {
        self.minisPersistentBaseProvider = { minisPersistentBase }
        self.memoryDirProvider = { memoryDir }
        self.skillsDirProvider = { skillsDir }
        self.sharedDirProvider = { sharedDir }
        self.mcpServersDirProvider = { mcpServersDir }
    }

    private init(
        minisPersistentBaseProvider: @escaping () -> URL,
        memoryDirProvider: @escaping () -> URL,
        skillsDirProvider: @escaping () -> URL,
        sharedDirProvider: @escaping () -> URL,
        mcpServersDirProvider: @escaping () -> URL
    ) {
        self.minisPersistentBaseProvider = minisPersistentBaseProvider
        self.memoryDirProvider = memoryDirProvider
        self.skillsDirProvider = skillsDirProvider
        self.sharedDirProvider = sharedDirProvider
        self.mcpServersDirProvider = mcpServersDirProvider
    }

    /// Default shared router wired to app persistent storage in fusion builds,
    /// and local Library fallbacks when compiled standalone for host tests.
    private convenience init() {
        #if VOICE_AGENT_FUSION
        self.init(
            minisPersistentBaseProvider: { AIChatViewModel.minisPersistentBase },
            memoryDirProvider: { AIChatViewModel.minisMemoryPersistentDir },
            skillsDirProvider: { AIChatViewModel.minisSkillsPersistentDir },
            sharedDirProvider: { AIChatViewModel.minisSharedPersistentDir },
            mcpServersDirProvider: { AIChatViewModel.minisMcpServersPersistentDir }
        )
        #else
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let base = lib.appendingPathComponent("MinisChat/minis", isDirectory: true)
        let memory = lib.appendingPathComponent("MinisChat/memory", isDirectory: true)
        let skills = lib.appendingPathComponent("MinisChat/skills", isDirectory: true)
        let shared = lib.appendingPathComponent("MinisChat/shared", isDirectory: true)
        let mcpServers = lib.appendingPathComponent("MinisChat/mcp-servers", isDirectory: true)
        self.init(
            minisPersistentBase: base,
            memoryDir: memory,
            skillsDir: skills,
            sharedDir: shared,
            mcpServersDir: mcpServers
        )
        #endif
    }

    // MARK: - External Mounts

    public func setExternalMounts(_ mounts: [WorkspaceExternalMount]) {
        lock.lock()
        mountsStorage = mounts
        lock.unlock()
    }

    public func externalMounts() -> [WorkspaceExternalMount] {
        lock.lock()
        let copy = mountsStorage
        lock.unlock()
        return copy
    }

    public func isUnderReadOnlyExternalMount(_ guestPath: String) -> Bool {
        let normalizedGuest: String
        if guestPath.hasPrefix("minis://") {
            guard let url = URL(string: guestPath),
                  url.scheme?.lowercased() == "minis",
                  let bucket = url.host, !bucket.isEmpty else {
                return false
            }
            let rawSub = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
            normalizedGuest = "/var/minis/\(bucket)" + (rawSub.isEmpty ? "" : "/\(rawSub)")
        } else {
            normalizedGuest = guestPath
        }

        guard let components = Self.validatedGuestComponents(normalizedGuest),
              components.count >= 4,
              components[0] == "var",
              components[1] == "minis",
              components[2] == "mounts" else {
            return false
        }

        let alias = components[3]
        guard let mount = externalMounts().first(where: { $0.alias == alias }) else {
            return false
        }
        return !mount.isWritable
    }

    public func isUnderReadOnlyExternalMount(hostURL: URL) -> Bool {
        let candidate = Self.normalizeComparablePath(hostURL.standardizedFileURL.path)
        for mount in externalMounts() where !mount.isWritable {
            let root = Self.normalizeComparablePath(mount.hostURL.standardizedFileURL.path)
            if Self.pathIsAtOrUnder(candidate, root: root) {
                return true
            }
        }
        return false
    }

    // MARK: - Forward Resolution (Guest / minis:// -> Host)

    public func hostURL(
        forGuestPath guestPath: String,
        sessionId: String?,
        forWrite: Bool = false
    ) -> URL? {
        guard let components = Self.validatedGuestComponents(guestPath),
              components.count >= 3,
              components[0] == "var",
              components[1] == "minis" else {
            return nil
        }

        let bucket = components[2]
        if Self.deniedBuckets.contains(bucket) {
            return nil
        }

        let tailComponents = Array(components.dropFirst(3))

        if Self.perSessionBuckets.contains(bucket) {
            guard let sid = Self.validatedSessionId(sessionId) else {
                return nil
            }
            let base = minisPersistentBaseProvider()
                .appendingPathComponent(sid, isDirectory: true)
                .appendingPathComponent(bucket, isDirectory: true)
            return Self.appendComponents(tailComponents, to: base)
        }

        switch bucket {
        case "memory":
            return Self.appendComponents(tailComponents, to: memoryDirProvider())
        case "skills":
            return Self.appendComponents(tailComponents, to: skillsDirProvider())
        case "shared":
            return Self.appendComponents(tailComponents, to: sharedDirProvider())
        case "mounts":
            guard let alias = tailComponents.first, !alias.isEmpty else {
                return nil
            }
            guard let mount = externalMounts().first(where: { $0.alias == alias }) else {
                return nil
            }
            if forWrite && !mount.isWritable {
                return nil
            }
            let mountTail = Array(tailComponents.dropFirst())
            return Self.appendComponents(mountTail, to: mount.hostURL)
        default:
            return nil
        }
    }

    public func hostURL(
        forMinisURL urlString: String,
        sessionId: String?,
        forWrite: Bool = false
    ) -> URL? {
        guard !urlString.contains("\0") else { return nil }
        guard let url = Self.parseMinisURL(urlString),
              url.scheme?.lowercased() == "minis",
              let bucket = url.host,
              !bucket.isEmpty else {
            return nil
        }

        if Self.deniedBuckets.contains(bucket) {
            return nil
        }

        let rawPath = url.path
        let single = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        var subPathCandidates = [single]
        if let twice = single.removingPercentEncoding, twice != single {
            // Reject double-encoded traversal attempts outright.
            if Self.containsParentTraversal(twice) {
                return nil
            }
            subPathCandidates.append(twice)
        }

        var resolvedCandidates: [URL] = []
        resolvedCandidates.reserveCapacity(subPathCandidates.count)
        for subPath in subPathCandidates {
            let guestPath = subPath.isEmpty
                ? "/var/minis/\(bucket)"
                : "/var/minis/\(bucket)/\(subPath)"
            if let resolved = hostURL(forGuestPath: guestPath, sessionId: sessionId, forWrite: forWrite) {
                resolvedCandidates.append(resolved)
            }
        }

        guard !resolvedCandidates.isEmpty else { return nil }
        let fm = FileManager.default
        if let existing = resolvedCandidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            return existing
        }
        return resolvedCandidates.first
    }

    public func hostURL(
        forPathOrURL pathOrURL: String,
        sessionId: String?,
        forWrite: Bool = false
    ) -> URL? {
        if pathOrURL.hasPrefix("minis://") {
            return hostURL(forMinisURL: pathOrURL, sessionId: sessionId, forWrite: forWrite)
        }
        return hostURL(forGuestPath: pathOrURL, sessionId: sessionId, forWrite: forWrite)
    }

    // MARK: - Reverse Resolution (Host -> Logical Guest Path)

    public func logicalPath(forHostURL hostURL: URL, sessionId: String?) -> String? {
        let normalizedHost = Self.normalizeComparablePath(hostURL.standardizedFileURL.path)

        // Never expose MCP credential storage as a logical workspace path.
        let mcpRoot = Self.normalizeComparablePath(mcpServersDirProvider().standardizedFileURL.path)
        if Self.pathIsAtOrUnder(normalizedHost, root: mcpRoot) {
            return nil
        }

        // 1. External mounts
        for mount in externalMounts() {
            let mountRoot = Self.normalizeComparablePath(mount.hostURL.standardizedFileURL.path)
            if let tail = Self.relativeTail(of: normalizedHost, under: mountRoot) {
                return tail.isEmpty
                    ? "/var/minis/mounts/\(mount.alias)"
                    : "/var/minis/mounts/\(mount.alias)/\(tail)"
            }
        }

        // 2. Global buckets
        let globalRoots: [(prefix: String, dir: URL)] = [
            ("/var/minis/memory", memoryDirProvider()),
            ("/var/minis/skills", skillsDirProvider()),
            ("/var/minis/shared", sharedDirProvider()),
        ]
        for entry in globalRoots {
            let root = Self.normalizeComparablePath(entry.dir.standardizedFileURL.path)
            if let tail = Self.relativeTail(of: normalizedHost, under: root) {
                return tail.isEmpty ? entry.prefix : "\(entry.prefix)/\(tail)"
            }
        }

        // 3. Per-session buckets
        let baseRoot = Self.normalizeComparablePath(minisPersistentBaseProvider().standardizedFileURL.path)
        if let rest = Self.relativeTail(of: normalizedHost, under: baseRoot), !rest.isEmpty {
            let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return nil }
            let pathSid = String(parts[0])
            let bucket = String(parts[1])
            guard Self.perSessionBuckets.contains(bucket) else { return nil }
            if let expectedSid = sessionId, !expectedSid.isEmpty, expectedSid != pathSid {
                return nil
            }
            if parts.count == 3, !parts[2].isEmpty {
                return "/var/minis/\(bucket)/\(parts[2])"
            }
            return "/var/minis/\(bucket)"
        }

        return nil
    }

    // MARK: - NativeOffload Resolution

    public func resolveForNativeOffload(guestPath: String, sessionId: String?) -> String? {
        guard !guestPath.isEmpty, !guestPath.contains("\0") else { return nil }

        let home = NSHomeDirectory()
        let privateHome = "/private" + home
        if Self.pathIsAtOrUnder(guestPath, root: home)
            || Self.pathIsAtOrUnder(guestPath, root: privateHome)
            || guestPath.hasPrefix("/var/mobile/Containers/Shared/")
            || guestPath.hasPrefix("/private/var/mobile/Containers/Shared/") {
            return guestPath
        }

        return hostURL(forPathOrURL: guestPath, sessionId: sessionId)?.path
    }

    // MARK: - Snapshot Roots

    /// Returns the accessible bucket roots (session buckets + global memory/skills/shared)
    /// for file-change snapshotting, deliberately excluding `mcp-servers`.
    public func snapshotBucketRoots(sessionId: String?) -> [(logicalPrefix: String, hostURL: URL)] {
        var roots: [(String, URL)] = []
        if let sid = Self.validatedSessionId(sessionId) {
            let sessionBase = minisPersistentBaseProvider().appendingPathComponent(sid, isDirectory: true)
            for bucket in ["workspace", "attachments", "offloads", "browser"] {
                roots.append(("/var/minis/\(bucket)", sessionBase.appendingPathComponent(bucket, isDirectory: true)))
            }
        }
        roots.append(("/var/minis/memory", memoryDirProvider()))
        roots.append(("/var/minis/skills", skillsDirProvider()))
        roots.append(("/var/minis/shared", sharedDirProvider()))
        return roots
    }

    #if !DISABLE_ISH_RUNTIME
    // MARK: - Legacy Rootfs Cleanup

    /// Safely removes legacy `alpine-rootfs` and `.alpine-rootfs-broken-*` directories
    /// under `documentsDirectory`, without touching any sibling directories or files.
    @discardableResult
    public static func cleanupLegacyAlpineRootfsIfPresent(
        documentsDirectory: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    ) -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: documentsDirectory.path) else {
            return []
        }

        var removed: [String] = []
        for name in entries.sorted() {
            guard name == "alpine-rootfs" || name.hasPrefix(".alpine-rootfs-broken-") else {
                continue
            }
            let target = documentsDirectory.appendingPathComponent(name)
            do {
                try fm.removeItem(at: target)
                removed.append(name)
            } catch {
                // Best-effort cleanup; ignore entries that cannot be removed.
            }
        }
        return removed
    }
    #endif

    // MARK: - Private Helpers

    private static func validatedGuestComponents(_ path: String) -> [String]? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let rawParts = path.split(separator: "/", omittingEmptySubsequences: false)
        var components: [String] = []
        components.reserveCapacity(rawParts.count)
        for part in rawParts {
            if part.isEmpty || part == "." { continue }
            if part == ".." { return nil }
            components.append(String(part))
        }
        return components
    }

    private static func containsParentTraversal(_ subPath: String) -> Bool {
        subPath.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func validatedSessionId(_ sessionId: String?) -> String? {
        guard let sid = sessionId, !sid.isEmpty else { return nil }
        if sid == "." || sid == ".." || sid.contains("/") || sid.contains("\0") {
            return nil
        }
        return sid
    }

    private static func appendComponents(_ components: [String], to base: URL) -> URL {
        var url = base
        for component in components {
            url = url.appendingPathComponent(component)
        }
        return url
    }

    private static func parseMinisURL(_ urlString: String) -> URL? {
        if let url = URL(string: urlString) {
            return url
        }
        let prefix = "minis://"
        guard urlString.hasPrefix(prefix) else { return nil }
        let rest = String(urlString.dropFirst(prefix.count))
        let encoded = rest.split(separator: "/", omittingEmptySubsequences: false)
            .map { seg -> String in
                let s = String(seg)
                let decoded = s.removingPercentEncoding ?? s
                return decoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s
            }
            .joined(separator: "/")
        return URL(string: prefix + encoded)
    }

    private static func normalizeComparablePath(_ path: String) -> String {
        var result = path
        if result == "/private/var" {
            result = "/var"
        } else if result.hasPrefix("/private/var/") {
            result = String(result.dropFirst("/private".count))
        } else if result == "/private/tmp" {
            result = "/tmp"
        } else if result.hasPrefix("/private/tmp/") {
            result = String(result.dropFirst("/private".count))
        }
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func pathIsAtOrUnder(_ path: String, root: String) -> Bool {
        let normalizedRoot = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
        if path == normalizedRoot { return true }
        return path.hasPrefix(normalizedRoot + "/")
    }

    private static func relativeTail(of path: String, under root: String) -> String? {
        if path == root { return "" }
        let prefix = root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
}

/// Objective-C bridge so `NativeOffloadUtils.m` can resolve guest paths
/// through `WorkspacePathRouter.shared` without linking iSH.
@objc(WorkspacePathRouterBridge)
public final class WorkspacePathRouterBridge: NSObject {
    @objc public static func resolveHostPath(_ guestPath: String, sessionId: String?) -> String? {
        WorkspacePathRouter.shared.resolveForNativeOffload(guestPath: guestPath, sessionId: sessionId)
    }
}
