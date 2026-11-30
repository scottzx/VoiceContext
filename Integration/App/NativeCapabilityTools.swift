import Foundation

// MARK: - Shared Validation & Direct Execution

private enum NativeCapabilityValidation {
    static let maxArguments = 64
    static let maxArgumentsUTF8Bytes = 32 * 1024
    static let maxStdinUTF8Bytes = 64 * 1024
    static let maxTitleLength = 120

    struct Request: Sendable, Equatable {
        let command: String
        let arguments: [String]
        let stdinText: String?
    }

    static func invalid(_ detail: String) -> NSError {
        NSError(
            domain: "Yima.NativeCapabilityTools",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Invalid native capability arguments: \(detail)"]
        )
    }

    static func validateGroupedInvocation(
        _ args: [String: Any],
        allowedCommands: [String]
    ) throws -> Request {
        let allowedKeys: Set<String> = ["tool_title", "command", "arguments", "stdin_text"]
        guard Set(args.keys).isSubset(of: allowedKeys) else {
            throw invalid("unexpected parameter keys")
        }

        if let title = args["tool_title"] {
            guard let titleStr = title as? String, titleStr.count <= maxTitleLength else {
                throw invalid("tool_title must be a string <= \(maxTitleLength) characters")
            }
        }

        guard let command = args["command"] as? String,
              allowedCommands.contains(command) else {
            throw invalid("command must be one of: \(allowedCommands.joined(separator: ", "))")
        }

        let arguments = try validateArguments(args["arguments"])

        var stdinText: String? = nil
        if let rawStdin = args["stdin_text"] {
            guard let text = rawStdin as? String else {
                throw invalid("stdin_text must be a string")
            }
            guard text.utf8.count <= maxStdinUTF8Bytes else {
                throw invalid("stdin_text exceeds \(maxStdinUTF8Bytes) bytes")
            }
            guard !text.contains("\0") else {
                throw invalid("stdin_text must not contain NUL characters")
            }
            stdinText = text
        }

        return Request(command: command, arguments: arguments, stdinText: stdinText)
    }

    static func validateArguments(_ raw: Any?) throws -> [String] {
        guard let raw else { return [] }
        guard let arguments = raw as? [String] else {
            throw invalid("arguments must be an array of strings")
        }
        guard arguments.count <= maxArguments else {
            throw invalid("arguments count exceeds maximum of \(maxArguments)")
        }

        var totalBytes = 0
        for token in arguments {
            let bytes = token.utf8.count
            totalBytes += bytes
            guard totalBytes <= maxArgumentsUTF8Bytes else {
                throw invalid("total arguments UTF-8 size exceeds \(maxArgumentsUTF8Bytes) bytes")
            }
            guard !token.contains("\0") else {
                throw invalid("arguments must not contain NUL characters")
            }
            if token.hasPrefix("-") {
                guard !token.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                      !token.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains) else {
                    throw invalid("option flag contains control or whitespace characters: \(token)")
                }
            }
        }
        return arguments
    }

    static func fullCommandDescription(command: String, arguments: [String]) -> String {
        ([command] + arguments).joined(separator: " ")
    }
}

private nonisolated final class NativeCapabilityCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

@MainActor
private enum NativeCapabilityDirectExecutor {
    static func execute(
        command: String,
        arguments: [String],
        stdinText: String?,
        sessionId: String?
    ) async -> (output: String, success: Bool) {
        guard !Task.isCancelled else {
            return ("Operation cancelled; nothing executed.", false)
        }

        let fullCommand = NativeCapabilityValidation.fullCommandDescription(
            command: command,
            arguments: arguments
        )
        let permission = await OffloadPermissionManager.shared.checkPermission(
            for: command,
            sessionId: sessionId,
            fullCommand: fullCommand
        )
        if case .denied(let reason) = permission {
            return (reason, false)
        }

        guard !Task.isCancelled else {
            return ("Operation cancelled before dispatch; nothing executed.", false)
        }

        let cancellation = NativeCapabilityCancellation()
        let rawResult: (output: String, success: Bool) = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                NativeOffloadDirectRegistry.executeCommand(
                    command,
                    arguments: arguments,
                    stdinText: stdinText,
                    sessionId: sessionId,
                    shouldExecute: { !cancellation.isCancelled }
                ) { output, exitCode in
                    continuation.resume(returning: (output, exitCode == 0))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }

        if Task.isCancelled {
            return (
                "Operation cancelled. If a native operation had already started, verify its state before retrying.",
                false
            )
        }

        let (redacted, _) = EnvVarRedactor.redactIfEnabled(rawResult.output)
        return (redacted, rawResult.success)
    }
}

// MARK: - 0. AppleCoreTool (Standalone Access to Core Apple Capabilities)

@MainActor
enum AppleCoreTool {
    static let commands: [String] = [
        "apple-calendar",
        "apple-reminders",
        "apple-location",
        "apple-maps",
        "apple-weather",
        "apple-device",
    ]

    static let definition = AgentToolDefinition(
        name: "apple_core",
        description: "Direct native access to core Apple iOS frameworks without a shell: apple-calendar (list/freebusy/calendars/create/update/delete), apple-reminders (list/create/update/complete/delete), apple-location (current/geocode/forward), apple-maps (search/route/eta), apple-weather (current/hourly/minute/daily/alerts/report), and apple-device (info/battery/storage). Pass `--help` in arguments to inspect any command's subcommands and flags. Note: for Yima local todos/events prefer `yima_items` unless the user explicitly asks for Apple Calendar or Apple Reminders.",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short user-facing action summary in the user's language"
            ),
            "command": AgentToolParam(
                type: .string,
                description: "Core native Apple capability command",
                enumValues: commands
            ),
            "arguments": AgentToolParam(
                type: .stringArray,
                description: "Literal CLI tokens after the command name (e.g. [\"list\", \"--today\"] or [\"--help\"]). No shell syntax."
            ),
            "stdin_text": AgentToolParam(
                type: .string,
                description: "Optional UTF-8 stdin payload."
            ),
        ],
        required: ["command"]
    )

    static func validate(_ args: [String: Any]) throws -> (command: String, arguments: [String], stdinText: String?) {
        let req = try NativeCapabilityValidation.validateGroupedInvocation(args, allowedCommands: commands)
        return (req.command, req.arguments, req.stdinText)
    }

    static func execute(_ args: [String: Any], sessionId: String?) async -> (output: String, success: Bool) {
        do {
            let req = try validate(args)
            return await NativeCapabilityDirectExecutor.execute(
                command: req.command,
                arguments: req.arguments,
                stdinText: req.stdinText,
                sessionId: sessionId
            )
        } catch {
            return (error.localizedDescription, false)
        }
    }
}

// MARK: - 1. ApplePersonalTool

@MainActor
enum ApplePersonalTool {
    static let commands: [String] = [
        "apple-healthkit",
        "apple-homekit",
        "apple-photos",
        "apple-alarm",
        "apple-notification",
        "apple-clipboard",
    ]

    static let definition = AgentToolDefinition(
        name: "apple_personal",
        description: "Direct native access to Apple personal data & system personal tools without a shell: apple-healthkit (HealthKit metrics/workouts/sleep), apple-homekit (smart home devices/scenes), apple-photos (photo library search/export/import), apple-alarm (AlarmKit alarms), apple-notification (local notifications), and apple-clipboard (read/write clipboard text or image). Pass `--help` in arguments to inspect any command's subcommands and flags.",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short user-facing action summary in the user's language"
            ),
            "command": AgentToolParam(
                type: .string,
                description: "Native Apple personal capability command",
                enumValues: commands
            ),
            "arguments": AgentToolParam(
                type: .stringArray,
                description: "Literal CLI tokens after the command name (e.g. [\"query\", \"--type\", \"steps\", \"--days\", \"7\"] or [\"--help\"]). No shell syntax."
            ),
            "stdin_text": AgentToolParam(
                type: .string,
                description: "Optional UTF-8 stdin payload (e.g. text for `apple-clipboard set`)."
            ),
        ],
        required: ["command"]
    )

    static func validate(_ args: [String: Any]) throws -> (command: String, arguments: [String], stdinText: String?) {
        let req = try NativeCapabilityValidation.validateGroupedInvocation(args, allowedCommands: commands)
        return (req.command, req.arguments, req.stdinText)
    }

    static func execute(_ args: [String: Any], sessionId: String?) async -> (output: String, success: Bool) {
        do {
            let req = try validate(args)
            return await NativeCapabilityDirectExecutor.execute(
                command: req.command,
                arguments: req.arguments,
                stdinText: req.stdinText,
                sessionId: sessionId
            )
        } catch {
            return (error.localizedDescription, false)
        }
    }
}

// MARK: - 2. AppleMediaSensorsTool

@MainActor
enum AppleMediaSensorsTool {
    static let commands: [String] = [
        "apple-vision",
        "apple-nlp",
        "apple-media",
        "apple-player",
        "apple-speak",
        "apple-speech",
        "apple-bluetooth",
        "apple-nfc",
        "apple-open",
        "ffmpeg",
    ]

    static let definition = AgentToolDefinition(
        name: "apple_media_sensors",
        description: "Direct native access to Apple vision, NLP, audio/video media, sensors, system URL opening, and embedded FFmpeg without a shell: apple-vision (OCR/barcode/classify/detect/faces/similarity/overlap), apple-nlp (language/sentiment/entities/tokenize), apple-media (media playback info/control), apple-player (in-app audio/video player), apple-speak (TTS speech synthesis), apple-speech (audio file/mic speech recognition), apple-bluetooth (BLE scan/GATT), apple-nfc (NFC tag read/write), apple-open (open system URLs/schemes/Settings), and ffmpeg (in-process audio/video conversion using /var/minis/... or minis://... paths). Pass `--help` in arguments to inspect subcommands and flags.",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short user-facing action summary in the user's language"
            ),
            "command": AgentToolParam(
                type: .string,
                description: "Native media, sensor, or FFmpeg command",
                enumValues: commands
            ),
            "arguments": AgentToolParam(
                type: .stringArray,
                description: "Literal CLI tokens after the command name (e.g. [\"ocr\", \"/var/minis/attachments/doc.png\"] or [\"-i\", \"/var/minis/workspace/in.mp4\", \"/var/minis/workspace/out.mp3\"]). No shell syntax."
            ),
            "stdin_text": AgentToolParam(
                type: .string,
                description: "Optional UTF-8 stdin payload (e.g. text for `apple-nlp` or `apple-speak`)."
            ),
        ],
        required: ["command"]
    )

    static func validate(_ args: [String: Any]) throws -> (command: String, arguments: [String], stdinText: String?) {
        let req = try NativeCapabilityValidation.validateGroupedInvocation(args, allowedCommands: commands)
        return (req.command, req.arguments, req.stdinText)
    }

    static func execute(_ args: [String: Any], sessionId: String?) async -> (output: String, success: Bool) {
        do {
            let req = try validate(args)
            return await NativeCapabilityDirectExecutor.execute(
                command: req.command,
                arguments: req.arguments,
                stdinText: req.stdinText,
                sessionId: sessionId
            )
        } catch {
            return (error.localizedDescription, false)
        }
    }
}

// MARK: - 3. MinisPlatformTool

@MainActor
enum MinisPlatformTool {
    static let commands: [String] = [
        "minis-scheduled",
        "minis-sessions-cli",
        "minis-config",
        "minis-model-use",
        "minis-open",
    ]

    static let definition = AgentToolDefinition(
        name: "minis_platform",
        description: "Direct native access to Minis platform capabilities without a shell: minis-scheduled (create/list/enable/disable/delete/run scheduled jobs), minis-sessions-cli (inspect/search chat sessions and status), minis-config (read/update app & provider settings), minis-model-use (invoke another configured text/vision/image/audio model), and minis-open (open an http(s) URL, minis:// URL, or /var/minis/... file in the built-in in-app preview). Pass `--help` in arguments to inspect subcommands and flags.",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short user-facing action summary in the user's language"
            ),
            "command": AgentToolParam(
                type: .string,
                description: "Minis platform command",
                enumValues: commands
            ),
            "arguments": AgentToolParam(
                type: .stringArray,
                description: "Literal CLI tokens after the command name (e.g. [\"list\"] or [\"https://example.com\"] or [\"/var/minis/workspace/report.md\"]). No shell syntax."
            ),
            "stdin_text": AgentToolParam(
                type: .string,
                description: "Optional UTF-8 stdin payload (e.g. JSON messages for `minis-model-use run`)."
            ),
        ],
        required: ["command"]
    )

    static func validate(_ args: [String: Any]) throws -> (command: String, arguments: [String], stdinText: String?) {
        let req = try NativeCapabilityValidation.validateGroupedInvocation(args, allowedCommands: commands)
        return (req.command, req.arguments, req.stdinText)
    }

    /// Resolve a `minis-open` target (`http(s)://`, `about:`, `minis://`, or `/var/minis/<bucket>/<path>`)
    /// into a validated in-app preview URL, rejecting path traversal and `/var/minis/mcp-servers`.
    static func resolveMinisOpenURL(_ target: String) -> URL? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }

        let candidateString: String
        if trimmed.hasPrefix("/var/minis/") {
            let rel = String(trimmed.dropFirst("/var/minis/".count))
            let rawParts = rel.split(separator: "/", omittingEmptySubsequences: false)
            var cleanParts: [String] = []
            for part in rawParts {
                if part.isEmpty || part == "." { continue }
                if part == ".." { return nil }
                cleanParts.append(String(part))
            }
            guard cleanParts.count >= 2 else { return nil }
            let bucket = cleanParts[0]
            guard bucket != "mcp-servers" else { return nil }
            let encodedTail = cleanParts.dropFirst().map { seg -> String in
                let decoded = seg.removingPercentEncoding ?? seg
                return decoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seg
            }.joined(separator: "/")
            candidateString = "minis://\(bucket)/\(encodedTail)"
        } else {
            candidateString = trimmed
        }

        guard let url = URL(string: candidateString),
              MinisOpenURLBroker.isSupportedScheme(url.scheme) else {
            return nil
        }

        if url.scheme?.lowercased() == "minis" {
            guard let host = url.host, !host.isEmpty, host != "mcp-servers" else {
                return nil
            }
            let pathSegments = url.path.split(separator: "/", omittingEmptySubsequences: true)
            if pathSegments.contains("..") { return nil }
            if let decoded = url.path.removingPercentEncoding,
               decoded.split(separator: "/", omittingEmptySubsequences: true).contains("..") {
                return nil
            }
        }

        return url
    }

    static func execute(_ args: [String: Any], sessionId: String?) async -> (output: String, success: Bool) {
        do {
            let req = try validate(args)
            if req.command == "minis-open" {
                return await executeMinisOpen(arguments: req.arguments, sessionId: sessionId)
            }
            return await NativeCapabilityDirectExecutor.execute(
                command: req.command,
                arguments: req.arguments,
                stdinText: req.stdinText,
                sessionId: sessionId
            )
        } catch {
            return (error.localizedDescription, false)
        }
    }

    private static func executeMinisOpen(
        arguments: [String],
        sessionId: String?
    ) async -> (output: String, success: Bool) {
        if arguments.contains("--help") || arguments.contains("-h") {
            let help = """
            minis-open - Open a URL or workspace resource inside the app preview

            USAGE:
              minis-open <url-or-path>

            SUPPORTED TARGETS:
              http://... / https://... / about:...  In-app WebKit preview
              minis://<bucket>/<path>               Built-in file preview
              /var/minis/<bucket>/<path>            Converted to minis:// built-in file preview
            """
            return (help, true)
        }

        guard !Task.isCancelled else {
            return ("Operation cancelled; nothing executed.", false)
        }

        let fullCommand = NativeCapabilityValidation.fullCommandDescription(
            command: "minis-open",
            arguments: arguments
        )
        let permission = await OffloadPermissionManager.shared.checkPermission(
            for: "minis-open",
            sessionId: sessionId,
            fullCommand: fullCommand
        )
        if case .denied(let reason) = permission {
            return (reason, false)
        }

        guard !Task.isCancelled else {
            return ("Operation cancelled before dispatch; nothing executed.", false)
        }

        guard let target = arguments.first(where: { !$0.hasPrefix("-") }) else {
            return ("Invalid minis-open arguments: expected a URL or /var/minis/<bucket>/<path>.", false)
        }
        guard let url = resolveMinisOpenURL(target) else {
            return ("Unsupported or disallowed minis-open target: \(target)", false)
        }

        MinisOpenURLBroker.shared.offer(url)
        let kind = MinisOpenURLBroker.isWebScheme(url.scheme) ? "in-app browser" : "in-app preview"
        let rawOutput = "Opened in \(kind): \(url.absoluteString)"
        let (redacted, _) = EnvVarRedactor.redactIfEnabled(rawOutput)
        return (redacted, true)
    }
}

// MARK: - 4. YimaExtensionsTool

@MainActor
enum YimaExtensionsTool {
    static let commandName = "yima-extensions"
    static let actions: [String] = ["list", "get", "add", "update", "move", "delete"]

    static let definition = AgentToolDefinition(
        name: "yima_extensions",
        description: "Manage Yima custom function shortcuts directly in-process without a shell. Actions: list, get (--id <uuid>), add (--name <name> --url <http(s)://...>), update (--id <uuid> [--name] [--url] [--clear-logo]), move (--id <uuid> --position <n>), delete (--id <uuid>).",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short user-facing action summary in the user's language"
            ),
            "action": AgentToolParam(
                type: .string,
                description: "Shortcut management action",
                enumValues: actions
            ),
            "arguments": AgentToolParam(
                type: .stringArray,
                description: "Literal option tokens for the selected action, e.g. [\"--name\", \"Dashboard\", \"--url\", \"https://example.com\"]."
            ),
        ],
        required: ["action"]
    )

    static func validate(_ args: [String: Any]) throws -> (action: String, arguments: [String]) {
        let allowedKeys: Set<String> = ["tool_title", "action", "arguments"]
        guard Set(args.keys).isSubset(of: allowedKeys) else {
            throw NativeCapabilityValidation.invalid("unexpected parameter keys")
        }
        if let title = args["tool_title"] {
            guard let titleStr = title as? String,
                  titleStr.count <= NativeCapabilityValidation.maxTitleLength else {
                throw NativeCapabilityValidation.invalid(
                    "tool_title must be a string <= \(NativeCapabilityValidation.maxTitleLength) characters"
                )
            }
        }
        guard let action = args["action"] as? String, actions.contains(action) else {
            throw NativeCapabilityValidation.invalid(
                "action must be one of: \(actions.joined(separator: ", "))"
            )
        }
        let arguments = try NativeCapabilityValidation.validateArguments(args["arguments"])
        return (action, arguments)
    }

    static func execute(_ args: [String: Any], sessionId: String?) async -> (output: String, success: Bool) {
        do {
            let req = try validate(args)
            guard !Task.isCancelled else {
                return ("Operation cancelled; nothing executed.", false)
            }

            let cliArgs = [req.action] + req.arguments
            let fullCommand = NativeCapabilityValidation.fullCommandDescription(
                command: commandName,
                arguments: cliArgs
            )
            let permission = await OffloadPermissionManager.shared.checkPermission(
                for: commandName,
                sessionId: sessionId,
                fullCommand: fullCommand
            )
            if case .denied(let reason) = permission {
                return (reason, false)
            }

            guard !Task.isCancelled else {
                return ("Operation cancelled before dispatch; nothing executed.", false)
            }

            let raw = CustomExtensionsOffloadBridge.execute(arguments: cliArgs)
            let exitCode = (raw["exit_code"] as? NSNumber)?.intValue ?? 1
            let envelope = raw["envelope"] ?? [:]
            let outputString: String
            if JSONSerialization.isValidJSONObject(envelope),
               let data = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                outputString = text
            } else {
                outputString = "{\"ok\":false,\"tool\":\"yima-extensions\",\"error\":{\"code\":\"internal_error\",\"message\":\"Failed to serialize response\"}}"
            }

            let (redacted, _) = EnvVarRedactor.redactIfEnabled(outputString)
            return (redacted, exitCode == 0)
        } catch {
            return (error.localizedDescription, false)
        }
    }
}

// MARK: - Unified Facade

@MainActor
enum NativeCapabilityTools {
    /// All 4 grouped native capability tool definitions (excluding `apple_native`
    /// which remains owned by `MeetingAppleTool`, and excluding DEBUG-only tools).
    static let allDefinitions: [AgentToolDefinition] = [
        ApplePersonalTool.definition,
        AppleMediaSensorsTool.definition,
        MinisPlatformTool.definition,
        YimaExtensionsTool.definition,
    ]

    static let toolNames: Set<String> = Set(allDefinitions.map(\.name))

    /// Full standalone native capability definitions (including `apple_core` for
    /// non-voice standalone chats & local executor subagents, while `apple_native`
    /// remains owned by `MeetingAppleTool` for voice turns).
    static let standaloneDefinitions: [AgentToolDefinition] = [
        AppleCoreTool.definition,
    ] + allDefinitions

    static let standaloneToolNames: Set<String> = Set(standaloneDefinitions.map(\.name))

    /// Dispatch a grouped native capability tool call by name.
    /// Returns `nil` when `toolName` is not one of the grouped native tools.
    static func execute(
        toolName: String,
        args: [String: Any],
        sessionId: String?
    ) async -> (output: String, success: Bool)? {
        switch toolName {
        case AppleCoreTool.definition.name:
            return await AppleCoreTool.execute(args, sessionId: sessionId)
        case ApplePersonalTool.definition.name:
            return await ApplePersonalTool.execute(args, sessionId: sessionId)
        case AppleMediaSensorsTool.definition.name:
            return await AppleMediaSensorsTool.execute(args, sessionId: sessionId)
        case MinisPlatformTool.definition.name:
            return await MinisPlatformTool.execute(args, sessionId: sessionId)
        case YimaExtensionsTool.definition.name:
            return await YimaExtensionsTool.execute(args, sessionId: sessionId)
        default:
            return nil
        }
    }
}
