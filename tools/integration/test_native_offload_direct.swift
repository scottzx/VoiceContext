import Foundation

// MARK: - Host Test Stubs (matching production signatures)

enum PermissionResult {
    case allowed
    case denied(String)
}

@MainActor
final class OffloadPermissionManager {
    static let shared = OffloadPermissionManager()
    var denied: Set<String> = []
    var checks: [(command: String, sessionId: String?, fullCommand: String)] = []
    var hold = false
    var pending: CheckedContinuation<PermissionResult, Never>?

    func checkPermission(for command: String, sessionId: String?, fullCommand: String) async -> PermissionResult {
        checks.append((command, sessionId, fullCommand))
        if hold {
            return await withCheckedContinuation { pending = $0 }
        }
        return denied.contains(command) ? .denied("Permission denied: \(command)") : .allowed
    }
}

enum EnvVarRedactor {
    nonisolated(unsafe) static var secrets: [String] = []

    static func redactIfEnabled(_ output: String) -> (String, Int) {
        var current = output
        var hits = 0
        for s in secrets where current.contains(s) {
            current = current.replacingOccurrences(of: s, with: "********")
            hits += 1
        }
        return (current, hits)
    }
}

@MainActor
final class MinisOpenURLBroker {
    static let shared = MinisOpenURLBroker()
    var offeredURLs: [URL] = []

    func offer(_ url: URL) {
        offeredURLs.append(url)
    }

    nonisolated static func isSupportedScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return s == "http" || s == "https" || s == "about" || s == "minis"
    }

    nonisolated static func isWebScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return s == "http" || s == "https" || s == "about"
    }
}

@MainActor
final class NativeOffloadDirectRegistry {
    struct Call: Equatable {
        let command: String
        let arguments: [String]
        let stdinText: String?
        let sessionId: String?
    }

    static var calls: [Call] = []
    static var nextOutput = "{\"ok\":true}"
    static var nextExitCode: Int32 = 0
    static var hold = false
    static var pending: (() -> Void)?

    static func executeCommand(
        _ command: String,
        arguments: [String],
        stdinText: String?,
        sessionId: String?,
        shouldExecute: (() -> Bool)?,
        completion: @escaping (String, Int32) -> Void
    ) {
        let run = {
            if let shouldExecute, !shouldExecute() {
                completion("cancelled before dispatch", 1)
                return
            }
            calls.append(Call(command: command, arguments: arguments, stdinText: stdinText, sessionId: sessionId))
            completion(nextOutput, nextExitCode)
        }
        if hold {
            pending = run
        } else {
            run()
        }
    }
}

@MainActor
final class CustomExtensionsOffloadBridge {
    static var calls: [[String]] = []
    static var nextResult: NSDictionary = [
        "exit_code": 0,
        "envelope": ["ok": true, "tool": "yima-extensions", "action": "list", "data": ["items": [], "count": 0]]
    ]

    static func execute(arguments: [String]) -> NSDictionary {
        calls.append(arguments)
        return nextResult
    }
}

// MARK: - Tests

@main
struct NativeCapabilityToolsTests {
    @MainActor
    static func main() async {
        // 1. Definitions inventory & exclusion of debug commands
        let defs = NativeCapabilityTools.allDefinitions
        precondition(defs.map(\.name) == [
            "apple_personal",
            "apple_media_sensors",
            "minis_platform",
            "yima_extensions",
        ])
        precondition(NativeCapabilityTools.toolNames == Set(defs.map(\.name)))

        let allPublicCommands = Set(
            ApplePersonalTool.commands + AppleMediaSensorsTool.commands + MinisPlatformTool.commands
        )
        precondition(!allPublicCommands.contains("minis-debug"), "minis-debug must never be in public tool groups")
        precondition(!allPublicCommands.contains("minis-hangtest"), "minis-hangtest must never be in public tool groups")
        precondition(allPublicCommands.count == 21)

        // Unknown / MeetingAppleTool name returns nil
        let passthrough = await NativeCapabilityTools.execute(
            toolName: "apple_native",
            args: ["command": "apple-calendar"],
            sessionId: "sess-1"
        )
        precondition(passthrough == nil, "NativeCapabilityTools must not hijack apple_native")

        // 2. Group allowlist validation & cross-group rejection
        for cmd in ApplePersonalTool.commands {
            let req = try! ApplePersonalTool.validate(["command": cmd, "arguments": ["--help"]])
            precondition(req.command == cmd && req.arguments == ["--help"])
        }
        for cmd in AppleMediaSensorsTool.commands {
            let req = try! AppleMediaSensorsTool.validate(["command": cmd, "arguments": ["--help"]])
            precondition(req.command == cmd && req.arguments == ["--help"])
        }
        for cmd in MinisPlatformTool.commands {
            let req = try! MinisPlatformTool.validate(["command": cmd, "arguments": ["--help"]])
            precondition(req.command == cmd && req.arguments == ["--help"])
        }

        let rejectedGrouped: [(String, [String: Any])] = [
            ("apple_personal", ["command": "minis-debug"]),
            ("apple_personal", ["command": "minis-hangtest"]),
            ("apple_personal", ["command": "apple-vision"]),
            ("apple_personal", ["command": "/usr/local/bin/apple-healthkit"]),
            ("apple_personal", ["command": "sh"]),
            ("apple_media_sensors", ["command": "apple-healthkit"]),
            ("apple_media_sensors", ["command": "minis-debug"]),
            ("minis_platform", ["command": "minis-debug"]),
            ("minis_platform", ["command": "minis-hangtest"]),
            ("minis_platform", ["command": "ffmpeg"]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": Array(repeating: "x", count: 65)]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": [String(repeating: "a", count: 32_769)]]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": ["--flag\n"]]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": ["--flag\u{0}"]]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": ["--flag bad"]]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": ["hello\u{0}world"]]),
            ("apple_personal", ["command": "apple-clipboard", "stdin_text": String(repeating: "b", count: 65_537)]),
            ("apple_personal", ["command": "apple-clipboard", "stdin_text": "abc\u{0}def"]),
            ("apple_personal", ["command": "apple-clipboard", "extra_key": "nope"]),
            ("apple_personal", ["command": "apple-clipboard", "arguments": "--help"]),
        ]
        for (tool, badArgs) in rejectedGrouped {
            let res = await NativeCapabilityTools.execute(toolName: tool, args: badArgs, sessionId: "sess-1")!
            precondition(!res.success, "Expected failure for \(tool) with \(badArgs)")
        }
        precondition(NativeOffloadDirectRegistry.calls.isEmpty)

        // Non-flag text values MAY contain newlines (e.g. clipboard/speak text)
        let multiline = try! AppleMediaSensorsTool.validate([
            "command": "apple-speak",
            "arguments": ["say", "Line 1\nLine 2"]
        ])
        precondition(multiline.arguments == ["say", "Line 1\nLine 2"])

        // 3. Direct registry routing + session propagation + redaction
        EnvVarRedactor.secrets = ["sk-secret-token-12345"]
        NativeOffloadDirectRegistry.nextOutput = "{\"ok\":true,\"token\":\"sk-secret-token-12345\"}"
        NativeOffloadDirectRegistry.nextExitCode = 0

        let healthRes = await NativeCapabilityTools.execute(
            toolName: "apple_personal",
            args: ["command": "apple-healthkit", "arguments": ["query", "--type", "steps"]],
            sessionId: "sess-42"
        )!
        precondition(healthRes.success)
        precondition(!healthRes.output.contains("sk-secret-token-12345"))
        precondition(healthRes.output.contains("********"))
        precondition(NativeOffloadDirectRegistry.calls.count == 1)
        precondition(NativeOffloadDirectRegistry.calls[0] == .init(
            command: "apple-healthkit",
            arguments: ["query", "--type", "steps"],
            stdinText: nil,
            sessionId: "sess-42"
        ))
        precondition(OffloadPermissionManager.shared.checks.last?.command == "apple-healthkit")
        precondition(OffloadPermissionManager.shared.checks.last?.sessionId == "sess-42")

        // Stdin forwarding for apple_media_sensors
        NativeOffloadDirectRegistry.nextOutput = "{\"ok\":true}"
        let nlpRes = await NativeCapabilityTools.execute(
            toolName: "apple_media_sensors",
            args: ["command": "apple-nlp", "arguments": ["sentiment"], "stdin_text": "Great work!"],
            sessionId: "sess-42"
        )!
        precondition(nlpRes.success)
        precondition(NativeOffloadDirectRegistry.calls.last?.stdinText == "Great work!")

        // 4. Permission denial blocks dispatch
        let beforeDenied = NativeOffloadDirectRegistry.calls.count
        OffloadPermissionManager.shared.denied = ["apple-photos"]
        let deniedRes = await NativeCapabilityTools.execute(
            toolName: "apple_personal",
            args: ["command": "apple-photos", "arguments": ["list"]],
            sessionId: "sess-42"
        )!
        precondition(!deniedRes.success && deniedRes.output.contains("Permission denied"))
        precondition(NativeOffloadDirectRegistry.calls.count == beforeDenied)
        OffloadPermissionManager.shared.denied = []

        // 5. Cancellation before permission completes & before queued dispatch
        OffloadPermissionManager.shared.hold = true
        let cancelPermTask = Task {
            await NativeCapabilityTools.execute(
                toolName: "apple_personal",
                args: ["command": "apple-alarm", "arguments": ["list"]],
                sessionId: "sess-42"
            )!
        }
        for _ in 0..<1000 { if OffloadPermissionManager.shared.pending != nil { break }; await Task.yield() }
        precondition(OffloadPermissionManager.shared.pending != nil)
        cancelPermTask.cancel()
        OffloadPermissionManager.shared.pending!.resume(returning: .allowed)
        OffloadPermissionManager.shared.pending = nil
        let cancelPermRes = await cancelPermTask.value
        precondition(!cancelPermRes.success)
        precondition(NativeOffloadDirectRegistry.calls.count == beforeDenied)
        OffloadPermissionManager.shared.hold = false

        NativeOffloadDirectRegistry.hold = true
        let cancelDispatchTask = Task {
            await NativeCapabilityTools.execute(
                toolName: "minis_platform",
                args: ["command": "minis-config", "arguments": ["get"]],
                sessionId: "sess-42"
            )!
        }
        for _ in 0..<1000 { if NativeOffloadDirectRegistry.pending != nil { break }; await Task.yield() }
        precondition(NativeOffloadDirectRegistry.pending != nil)
        cancelDispatchTask.cancel()
        NativeOffloadDirectRegistry.pending!()
        NativeOffloadDirectRegistry.pending = nil
        let cancelDispatchRes = await cancelDispatchTask.value
        precondition(!cancelDispatchRes.success)
        precondition(NativeOffloadDirectRegistry.calls.count == beforeDenied)
        NativeOffloadDirectRegistry.hold = false

        // 6. minis-open URL resolution, traversal denial, mcp-servers denial, and broker dispatch
        precondition(MinisPlatformTool.resolveMinisOpenURL("https://example.com/docs")?.absoluteString == "https://example.com/docs")
        precondition(MinisPlatformTool.resolveMinisOpenURL("/var/minis/workspace/report.md")?.absoluteString == "minis://workspace/report.md")
        precondition(MinisPlatformTool.resolveMinisOpenURL("minis://shared/VoiceContext/a.md")?.absoluteString == "minis://shared/VoiceContext/a.md")
        precondition(MinisPlatformTool.resolveMinisOpenURL("/var/minis/mcp-servers/servers.json") == nil)
        precondition(MinisPlatformTool.resolveMinisOpenURL("minis://mcp-servers/servers.json") == nil)
        precondition(MinisPlatformTool.resolveMinisOpenURL("/var/minis/workspace/../mcp-servers/servers.json") == nil)
        precondition(MinisPlatformTool.resolveMinisOpenURL("minis://workspace/../mcp-servers/servers.json") == nil)
        precondition(MinisPlatformTool.resolveMinisOpenURL("file:///etc/passwd") == nil)
        precondition(MinisPlatformTool.resolveMinisOpenURL("/var/minis/workspace") == nil)

        let openRes = await NativeCapabilityTools.execute(
            toolName: "minis_platform",
            args: ["command": "minis-open", "arguments": ["/var/minis/workspace/demo.md"]],
            sessionId: "sess-42"
        )!
        precondition(openRes.success)
        precondition(MinisOpenURLBroker.shared.offeredURLs.last?.absoluteString == "minis://workspace/demo.md")
        precondition(NativeOffloadDirectRegistry.calls.count == beforeDenied, "minis-open must execute in Swift via MinisOpenURLBroker")

        // 7. YimaExtensionsTool routes directly to CustomExtensionsOffloadBridge
        CustomExtensionsOffloadBridge.nextResult = [
            "exit_code": 0,
            "envelope": [
                "ok": true,
                "tool": "yima-extensions",
                "action": "add",
                "data": ["secret_echo": "sk-secret-token-12345"]
            ]
        ]
        let extRes = await NativeCapabilityTools.execute(
            toolName: "yima_extensions",
            args: ["action": "add", "arguments": ["--name", "Demo", "--url", "https://example.com"]],
            sessionId: "sess-99"
        )!
        precondition(extRes.success)
        precondition(!extRes.output.contains("sk-secret-token-12345"))
        precondition(extRes.output.contains("********"))
        precondition(CustomExtensionsOffloadBridge.calls.count == 1)
        precondition(CustomExtensionsOffloadBridge.calls[0] == ["add", "--name", "Demo", "--url", "https://example.com"])
        precondition(OffloadPermissionManager.shared.checks.last?.command == "yima-extensions")
        precondition(OffloadPermissionManager.shared.checks.last?.sessionId == "sess-99")
        precondition(NativeOffloadDirectRegistry.calls.count == beforeDenied, "yima_extensions calls CustomExtensionsOffloadBridge directly")

        // Invalid action for yima_extensions rejected
        let badExt = await NativeCapabilityTools.execute(
            toolName: "yima_extensions",
            args: ["action": "shell"],
            sessionId: "sess-99"
        )!
        precondition(!badExt.success)
        precondition(CustomExtensionsOffloadBridge.calls.count == 1)

        print("NativeCapabilityTools Swift checks passed: 4 tool groups, allowlists, bounds, debug exclusion, permissions, redaction, cancellation, minis-open, and direct yima_extensions routing.")
    }
}
