import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
        exit(1)
    }
}

func expectEqual<T: Equatable>(_ actual: T?, _ expected: T?, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if actual != expected {
        fputs("FAIL [\(file):\(line)]: \(message)\n  actual:   \(String(describing: actual))\n  expected: \(String(describing: expected))\n", stderr)
        exit(1)
    }
}

@main
enum WorkspacePathRouterTests {
    static func main() throws {
let fm = FileManager.default
let rootDir = fm.temporaryDirectory.appendingPathComponent("workspace-path-router-test-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: rootDir) }

let minisBase = rootDir.appendingPathComponent("minis", isDirectory: true)
let memoryDir = rootDir.appendingPathComponent("memory", isDirectory: true)
let skillsDir = rootDir.appendingPathComponent("skills", isDirectory: true)
let sharedDir = rootDir.appendingPathComponent("shared", isDirectory: true)
let mcpDir = rootDir.appendingPathComponent("mcp-servers", isDirectory: true)
let roMountDir = rootDir.appendingPathComponent("ext-readonly", isDirectory: true)
let rwMountDir = rootDir.appendingPathComponent("ext-readwrite", isDirectory: true)

for dir in [minisBase, memoryDir, skillsDir, sharedDir, mcpDir, roMountDir, rwMountDir] {
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
}

let router = WorkspacePathRouter(
    minisPersistentBase: minisBase,
    memoryDir: memoryDir,
    skillsDir: skillsDir,
    sharedDir: sharedDir,
    mcpServersDir: mcpDir
)

let sid = "session-1234"
let otherSid = "session-9999"

// 1. Per-session buckets + nil/empty session rejection
for bucket in ["workspace", "attachments", "offloads", "browser"] {
    let resolved = router.hostURL(forGuestPath: "/var/minis/\(bucket)/sub/file.txt", sessionId: sid)
    let expected = minisBase
        .appendingPathComponent(sid, isDirectory: true)
        .appendingPathComponent(bucket, isDirectory: true)
        .appendingPathComponent("sub/file.txt")
    expectEqual(resolved?.standardizedFileURL.path, expected.standardizedFileURL.path, "per-session bucket \(bucket) resolves")

    let bucketRoot = router.hostURL(forGuestPath: "/var/minis/\(bucket)", sessionId: sid)
    let expectedRoot = minisBase
        .appendingPathComponent(sid, isDirectory: true)
        .appendingPathComponent(bucket, isDirectory: true)
    expectEqual(bucketRoot?.standardizedFileURL.path, expectedRoot.standardizedFileURL.path, "per-session bucket root \(bucket)")

    expect(router.hostURL(forGuestPath: "/var/minis/\(bucket)/file.txt", sessionId: nil) == nil, "nil sessionId rejected for \(bucket)")
    expect(router.hostURL(forGuestPath: "/var/minis/\(bucket)/file.txt", sessionId: "") == nil, "empty sessionId rejected for \(bucket)")
    expect(router.hostURL(forGuestPath: "/var/minis/\(bucket)/file.txt", sessionId: "../escape") == nil, "traversal sessionId rejected for \(bucket)")
}

// 2. Global buckets (memory, skills, shared including VoiceContext/Generated)
expectEqual(
    router.hostURL(forGuestPath: "/var/minis/memory/SOUL.md", sessionId: nil)?.standardizedFileURL.path,
    memoryDir.appendingPathComponent("SOUL.md").standardizedFileURL.path,
    "memory bucket resolves without sessionId"
)
expectEqual(
    router.hostURL(forGuestPath: "/var/minis/skills/voicecontext/SKILL.md", sessionId: nil)?.standardizedFileURL.path,
    skillsDir.appendingPathComponent("voicecontext/SKILL.md").standardizedFileURL.path,
    "skills bucket resolves without sessionId"
)
expectEqual(
    router.hostURL(forGuestPath: "/var/minis/shared/VoiceContext/Generated/rec-42/meeting-minutes.md", sessionId: nil)?.standardizedFileURL.path,
    sharedDir.appendingPathComponent("VoiceContext/Generated/rec-42/meeting-minutes.md").standardizedFileURL.path,
    "shared VoiceContext Generated path resolves"
)

// 3. Strict mcp-servers denial (guest path + minis:// URL + read & write)
for blocked in [
    "/var/minis/mcp-servers",
    "/var/minis/mcp-servers/",
    "/var/minis/mcp-servers/servers.json",
    "/var/minis/mcp-servers/sub/token.json",
] {
    expect(router.hostURL(forGuestPath: blocked, sessionId: sid, forWrite: false) == nil, "read blocked for \(blocked)")
    expect(router.hostURL(forGuestPath: blocked, sessionId: sid, forWrite: true) == nil, "write blocked for \(blocked)")
    expect(router.hostURL(forPathOrURL: blocked, sessionId: sid, forWrite: false) == nil, "forPathOrURL blocked for \(blocked)")
}
for blockedURL in [
    "minis://mcp-servers",
    "minis://mcp-servers/",
    "minis://mcp-servers/servers.json",
    "minis://mcp-servers/sub/token.json",
] {
    expect(router.hostURL(forMinisURL: blockedURL, sessionId: sid, forWrite: false) == nil, "minis URL read blocked for \(blockedURL)")
    expect(router.hostURL(forMinisURL: blockedURL, sessionId: sid, forWrite: true) == nil, "minis URL write blocked for \(blockedURL)")
    expect(router.hostURL(forPathOrURL: blockedURL, sessionId: sid, forWrite: false) == nil, "forPathOrURL blocked for \(blockedURL)")
}
expect(router.logicalPath(forHostURL: mcpDir.appendingPathComponent("servers.json"), sessionId: sid) == nil, "logicalPath never exposes mcp-servers")

// 4. Path traversal and out-of-sandbox rejection
for invalid in [
    "",
    "relative/path.txt",
    "/etc/passwd",
    "/root/secret",
    "/tmp/x",
    "/var/minis",
    "/var/minis/unknown/file.txt",
    "/var/minis/workspace/../mcp-servers/servers.json",
    "/var/minis/workspace/a/../../etc/passwd",
    "/var/minis/shared/..",
    "/var/minis/workspace/bad\0name",
] {
    expect(router.hostURL(forGuestPath: invalid, sessionId: sid) == nil, "invalid path rejected: \(invalid)")
}
expect(router.hostURL(forMinisURL: "minis://workspace/%2e%2e/mcp-servers/servers.json", sessionId: sid) == nil, "single-encoded traversal rejected")
expect(router.hostURL(forMinisURL: "minis://workspace/%252e%252e/mcp-servers/servers.json", sessionId: sid) == nil, "double-encoded traversal rejected")

// 5. External mounts (read-only vs read-write)
let roMount = WorkspaceExternalMount(alias: "vault-ro", hostURL: roMountDir, isWritable: false)
let rwMount = WorkspaceExternalMount(alias: "vault-rw", hostURL: rwMountDir, isWritable: true)
router.setExternalMounts([roMount, rwMount])
expectEqual(router.externalMounts(), [roMount, rwMount], "externalMounts round-trip")

// Read-only mount allows read, rejects write
expectEqual(
    router.hostURL(forGuestPath: "/var/minis/mounts/vault-ro/notes/a.md", sessionId: sid, forWrite: false)?.standardizedFileURL.path,
    roMountDir.appendingPathComponent("notes/a.md").standardizedFileURL.path,
    "read-only external mount allows read"
)
expect(router.hostURL(forGuestPath: "/var/minis/mounts/vault-ro/notes/a.md", sessionId: sid, forWrite: true) == nil, "read-only external mount rejects write")
expect(router.hostURL(forMinisURL: "minis://mounts/vault-ro/notes/a.md", sessionId: sid, forWrite: true) == nil, "read-only external mount rejects minis:// write")
expect(router.isUnderReadOnlyExternalMount("/var/minis/mounts/vault-ro/notes/a.md"), "guest path detected as read-only")
expect(router.isUnderReadOnlyExternalMount("minis://mounts/vault-ro/notes/a.md"), "minis:// path detected as read-only")
expect(router.isUnderReadOnlyExternalMount(hostURL: roMountDir.appendingPathComponent("notes/a.md")), "hostURL detected as read-only")

// Writable mount allows both read and write
expectEqual(
    router.hostURL(forGuestPath: "/var/minis/mounts/vault-rw/notes/b.md", sessionId: sid, forWrite: false)?.standardizedFileURL.path,
    rwMountDir.appendingPathComponent("notes/b.md").standardizedFileURL.path,
    "writable external mount allows read"
)
expectEqual(
    router.hostURL(forGuestPath: "/var/minis/mounts/vault-rw/notes/b.md", sessionId: sid, forWrite: true)?.standardizedFileURL.path,
    rwMountDir.appendingPathComponent("notes/b.md").standardizedFileURL.path,
    "writable external mount allows write"
)
expect(!router.isUnderReadOnlyExternalMount("/var/minis/mounts/vault-rw/notes/b.md"), "writable guest path not read-only")
expect(!router.isUnderReadOnlyExternalMount(hostURL: rwMountDir.appendingPathComponent("notes/b.md")), "writable hostURL not read-only")

// Unknown mount alias or bare /var/minis/mounts rejected
expect(router.hostURL(forGuestPath: "/var/minis/mounts", sessionId: sid) == nil, "bare /var/minis/mounts rejected")
expect(router.hostURL(forGuestPath: "/var/minis/mounts/missing/a.md", sessionId: sid) == nil, "unknown mount alias rejected")

// 6. minis:// single & double percent-encoding resolution
let cjkFilename = "会议纪要 2026.md"
let cjkDir = sharedDir.appendingPathComponent("VoiceContext/Generated/rec-1", isDirectory: true)
try fm.createDirectory(at: cjkDir, withIntermediateDirectories: true)
let cjkFile = cjkDir.appendingPathComponent(cjkFilename)
try Data("hello".utf8).write(to: cjkFile)

let singleEncoded = cjkFilename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
let doubleEncoded = singleEncoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!

expectEqual(
    router.hostURL(forMinisURL: "minis://shared/VoiceContext/Generated/rec-1/\(singleEncoded)", sessionId: sid)?.standardizedFileURL.path,
    cjkFile.standardizedFileURL.path,
    "single-encoded minis:// URL resolves"
)
expectEqual(
    router.hostURL(forMinisURL: "minis://shared/VoiceContext/Generated/rec-1/\(doubleEncoded)", sessionId: sid)?.standardizedFileURL.path,
    cjkFile.standardizedFileURL.path,
    "double-encoded minis:// URL resolves existing file"
)
expectEqual(
    router.hostURL(forPathOrURL: "minis://shared/VoiceContext/Generated/rec-1/\(doubleEncoded)", sessionId: sid)?.standardizedFileURL.path,
    cjkFile.standardizedFileURL.path,
    "forPathOrURL handles double-encoded minis:// URL"
)

// 7. Reverse mapping logicalPath(forHostURL:sessionId:) including /private/var normalization
let wsFile = minisBase.appendingPathComponent("\(sid)/workspace/report.md")
expectEqual(router.logicalPath(forHostURL: wsFile, sessionId: sid), "/var/minis/workspace/report.md", "reverse maps session workspace file")
expect(router.logicalPath(forHostURL: wsFile, sessionId: otherSid) == nil, "reverse mapping enforces session isolation")

// Simulate /private/var vs /var difference
let rawPath = wsFile.standardizedFileURL.path
let flippedPath: String
if rawPath.hasPrefix("/private/var/") {
    flippedPath = String(rawPath.dropFirst("/private".count))
} else if rawPath.hasPrefix("/var/") {
    flippedPath = "/private" + rawPath
} else if rawPath.hasPrefix("/private/tmp/") {
    flippedPath = String(rawPath.dropFirst("/private".count))
} else if rawPath.hasPrefix("/tmp/") {
    flippedPath = "/private" + rawPath
} else {
    flippedPath = rawPath
}
expectEqual(
    router.logicalPath(forHostURL: URL(fileURLWithPath: flippedPath), sessionId: sid),
    "/var/minis/workspace/report.md",
    "reverse mapping normalizes /private/var vs /var"
)
expectEqual(
    router.logicalPath(forHostURL: sharedDir.appendingPathComponent("VoiceContext/Generated/rec-1/out.md"), sessionId: nil),
    "/var/minis/shared/VoiceContext/Generated/rec-1/out.md",
    "reverse maps global shared path"
)
expectEqual(
    router.logicalPath(forHostURL: rwMountDir.appendingPathComponent("notes/b.md"), sessionId: nil),
    "/var/minis/mounts/vault-rw/notes/b.md",
    "reverse maps external mount path"
)
expect(router.logicalPath(forHostURL: URL(fileURLWithPath: "/etc/hosts"), sessionId: sid) == nil, "reverse mapping rejects out-of-sandbox URL")

// 8. resolveForNativeOffload idempotence + guest translation
let homePath = NSHomeDirectory() + "/Documents/test.png"
let privateHomePath = "/private" + homePath
let sharedContainerPath = "/var/mobile/Containers/Shared/AppGroup/1234/file.wav"
let privateSharedContainerPath = "/private/var/mobile/Containers/Shared/AppGroup/1234/file.wav"

expectEqual(router.resolveForNativeOffload(guestPath: homePath, sessionId: sid), homePath, "home sandbox path is idempotent")
expectEqual(router.resolveForNativeOffload(guestPath: privateHomePath, sessionId: sid), privateHomePath, "/private+home sandbox path is idempotent")
expectEqual(router.resolveForNativeOffload(guestPath: sharedContainerPath, sessionId: sid), sharedContainerPath, "shared container path is idempotent")
expectEqual(router.resolveForNativeOffload(guestPath: privateSharedContainerPath, sessionId: sid), privateSharedContainerPath, "/private shared container path is idempotent")
expectEqual(
    router.resolveForNativeOffload(guestPath: "/var/minis/workspace/img.png", sessionId: sid),
    minisBase.appendingPathComponent("\(sid)/workspace/img.png").path,
    "resolveForNativeOffload translates guest path"
)
expect(router.resolveForNativeOffload(guestPath: "/var/minis/mcp-servers/servers.json", sessionId: sid) == nil, "resolveForNativeOffload denies mcp-servers")
expect(router.resolveForNativeOffload(guestPath: "/etc/passwd", sessionId: sid) == nil, "resolveForNativeOffload denies out-of-sandbox path")

// Exercise Objective-C bridge symbol
expectEqual(
    WorkspacePathRouterBridge.resolveHostPath(homePath, sessionId: sid),
    homePath,
    "WorkspacePathRouterBridge resolves sandbox path idempotently"
)
expect(
    WorkspacePathRouterBridge.resolveHostPath("/var/minis/mcp-servers/servers.json", sessionId: sid) == nil,
    "WorkspacePathRouterBridge denies mcp-servers"
)

#if !DISABLE_ISH_RUNTIME
// 9. cleanupLegacyAlpineRootfsIfPresent removes alpine-rootfs & .alpine-rootfs-broken-* only
let docsDir = rootDir.appendingPathComponent("Documents", isDirectory: true)
try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
let legacyMain = docsDir.appendingPathComponent("alpine-rootfs", isDirectory: true)
let legacyBroken1 = docsDir.appendingPathComponent(".alpine-rootfs-broken-12345", isDirectory: true)
let legacyBroken2 = docsDir.appendingPathComponent(".alpine-rootfs-broken-99999", isDirectory: true)
let voiceContextDir = docsDir.appendingPathComponent("VoiceContext", isDirectory: true)
let siblingFile = docsDir.appendingPathComponent("notes.txt")

for d in [legacyMain, legacyBroken1, legacyBroken2, voiceContextDir] {
    try fm.createDirectory(at: d, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: d.appendingPathComponent("marker.txt"))
}
try Data("keep".utf8).write(to: siblingFile)

let removed = WorkspacePathRouter.cleanupLegacyAlpineRootfsIfPresent(documentsDirectory: docsDir)
expectEqual(removed, [".alpine-rootfs-broken-12345", ".alpine-rootfs-broken-99999", "alpine-rootfs"], "cleanup removes exact legacy entries")
expect(!fm.fileExists(atPath: legacyMain.path), "alpine-rootfs removed")
expect(!fm.fileExists(atPath: legacyBroken1.path), ".alpine-rootfs-broken-12345 removed")
expect(!fm.fileExists(atPath: legacyBroken2.path), ".alpine-rootfs-broken-99999 removed")
expect(fm.fileExists(atPath: voiceContextDir.appendingPathComponent("marker.txt").path), "VoiceContext sibling preserved")
expect(fm.fileExists(atPath: siblingFile.path), "sibling file preserved")

// Second run is idempotent
let removedSecond = WorkspacePathRouter.cleanupLegacyAlpineRootfsIfPresent(documentsDirectory: docsDir)
expectEqual(removedSecond, [], "second cleanup is a no-op")
#endif

print("PASS: WorkspacePathRouter unit tests (per-session, global, mcp-servers denial, traversal denial, external mounts RO/RW, minis:// double-encoding, reverse mapping, native offload bridge)")
    }
}
