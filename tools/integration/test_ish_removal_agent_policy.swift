import Foundation

// MARK: - Minimal Host Stubs (production files compiled unchanged with -DDISABLE_ISH_RUNTIME -DVOICE_AGENT_FUSION)

func AppLocalized(_ text: String) -> String { text }
enum AgentToolPolicy { case standalone, orchestrator }
enum AgentRunRole { case main, executor }
enum BrowserAction: String, CaseIterable { case navigate, screenshot }
enum Modality { case imageInput }
struct Capabilities { var supportedModalities: Set<Modality> = [.imageInput] }
struct Model { var capabilities = Capabilities() }
struct Entry { var model = Model() }

struct SoulMetadata {
    var name: String
    var style = ""
    static let `default` = SoulMetadata(name: "Yima")
}
struct SoulFile { var metadata: SoulMetadata; var body: String }
enum AgentProfile { static let defaultAgentId = "agent-default" }
struct AppLogger {
    init(category: String) {}
    func warning(_ message: String) {}
    func info(_ message: String) {}
}
enum SoulStore {
    static func load(for id: String?) -> SoulFile? { nil }
    static func isOverLimit(_ body: String) -> (isOverLimit: Bool, count: Int) { (false, body.count) }
}

enum VisionGroupResolver { static let isConfigured = false }
enum ContextSizeMeter {
    static func estimateFixedTokens(systemPrompt: String, tools: [AgentToolDefinition]) -> Int { 100 }
}
enum UserAskPromptText {
    static func systemPromptText(exposed: Bool) -> String { exposed ? "- user_ask: Ask the user a question." : "" }
}
enum AgentJobRegistry { static let maxChildJobsPerParent = 3 }
enum SubAgentLimits { static let descriptionMaxLength = 200 }
struct SubAgentDefinition {
    static let toolName = "subagent_task"
    var name: String
    var description: String
    var modelGroupId: String? = nil
}
@MainActor final class SubAgentStore {
    static let shared = SubAgentStore()
    var subAgents: [SubAgentDefinition] = [SubAgentDefinition(name: "general", description: "General native worker")]
}
struct ModelGroup { var name: String }
@MainActor final class ProviderConfigStore {
    static let shared = ProviderConfigStore()
    var resolvedAgentLoopEntries: [Entry] = [Entry()]
    func group(for id: String) -> ModelGroup? { nil }
}

func stubDef(_ name: String) -> AgentToolDefinition {
    .init(name: name, description: name, parameters: [:], required: [])
}

enum MeetingAnswerUserTool {
    static var definition: AgentToolDefinition { stubDef("answer_user") }
    static func canRequestDelivery(sessionID: String?) -> Bool { true }
    static func didDeliver(sessionID: String?) -> Bool { false }
    static let deliveryReminder = "Reply through answer_user"
}
enum MeetingAppleTool { static var definition: AgentToolDefinition { stubDef("apple_native") } }
enum MeetingMinutesPrompt {
    static func systemPrompt(memoryEnabled: Bool) -> String { "Meeting minutes native prompt (memory=\(memoryEnabled))" }
}
enum YimaPlacesAgentTool { static var definition: AgentToolDefinition { stubDef("yima_places") } }
enum YimaItemsAgentTool { static var definition: AgentToolDefinition { stubDef("yima_items") } }
enum AppNavigationTool { static var definition: AgentToolDefinition { stubDef("app_navigation") } }
enum AppPresentationTool { static var definition: AgentToolDefinition { stubDef("app_present") } }
enum StoryPlayerTool { static var definition: AgentToolDefinition { stubDef("story_player") } }
@MainActor final class AppNavigationCenter {
    static let shared = AppNavigationCenter()
    var presentationBlockReason: (() -> String?)?
}
@MainActor final class YimaPlacesSaveConfirmation {
    static let shared = YimaPlacesSaveConfirmation()
    var isPresenting = false
}
@MainActor final class AsyncTaskNoticeManager {
    static let shared = AsyncTaskNoticeManager()
    var historyOnlyTaskTypes: Set<String> = []
}
enum ChatHistorySearchTool {
    static let name = "search_chat_history"
    static var definition: AgentToolDefinition { stubDef(name) }
    static var ownConversationsDefinition: AgentToolDefinition { stubDef(name) }
}
enum AgentDirectoryTools {
    static var definitions: [AgentToolDefinition] { [stubDef("create_agent"), stubDef("list_agents"), stubDef("send_agent_message")] }
    static func promptSection(canDispatch: Bool) -> String { "Agent directory: list_agents / send_agent_message / create_agent" }
}
enum XiaolanAgent { static let id = "agent-xiaolan" }
@MainActor final class XiaolanVoiceController {
    static let shared = XiaolanVoiceController()
    func executionGeneration(sessionID: String) -> UInt64? { nil }
}

// NativeCapabilityTools stubs
enum PermissionResult { case allowed, denied(String) }
@MainActor final class OffloadPermissionManager {
    static let shared = OffloadPermissionManager()
    var denied: Set<String> = []
    var checks: [String] = []
    func checkPermission(for command: String, sessionId: String?, fullCommand: String) async -> PermissionResult {
        checks.append(command)
        return denied.contains(command) ? .denied("Denied \(command)") : .allowed
    }
}
enum EnvVarRedactor {
    nonisolated(unsafe) static var secrets: [String] = []
    nonisolated static func redactIfEnabled(_ output: String) -> (String, Int) {
        var out = output
        var hits = 0
        for s in secrets where out.contains(s) {
            out = out.replacingOccurrences(of: s, with: "********")
            hits += 1
        }
        return (out, hits)
    }
}
@MainActor final class MinisOpenURLBroker {
    static let shared = MinisOpenURLBroker()
    func offer(_ url: URL) {}
    nonisolated static func isSupportedScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return ["http", "https", "about", "minis"].contains(s)
    }
    nonisolated static func isWebScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return ["http", "https", "about"].contains(s)
    }
}
@MainActor final class NativeOffloadDirectRegistry {
    static var calls: [(String, [String])] = []
    static var nextOutput = "{\"ok\":true,\"secret\":\"sk-live-999\"}"
    static func executeCommand(
        _ command: String,
        arguments: [String],
        stdinText: String?,
        sessionId: String?,
        shouldExecute: (() -> Bool)?,
        completion: @escaping (String, Int32) -> Void
    ) {
        calls.append((command, arguments))
        completion(nextOutput, 0)
    }
}
@MainActor final class CustomExtensionsOffloadBridge {
    static func execute(arguments: [String]) -> NSDictionary {
        ["exit_code": 0, "envelope": ["ok": true]]
    }
}

// MCPAgentTools stubs
struct MCPServerConfig {
    var id: String
    var enabled: Bool = true
    var url: String? = "https://mcp.example.com"
    var command: String? = nil
    var isHTTP: Bool { !(url?.isEmpty ?? true) }
    var isSTDIO: Bool { !(command?.isEmpty ?? true) }
}
@MainActor final class MCPStore {
    static let shared = MCPStore()
    var servers: [MCPServerConfig] = []
    func isEnabledForSession(_ id: String, sessionId: String) -> Bool { true }
}
actor MCPClientManager {
    static let shared = MCPClientManager()
    func listTools(server: String, refresh: Bool) async throws -> [MCPToolSchema] { [] }
    func callTool(server: String, tool: String, arguments: [String: MCPJSONValue]) async throws -> MCPToolCallOutcome {
        MCPToolCallOutcome(content: [.text("ok")], isError: false)
    }
}

// Stubbed AIChatViewModel hosting the real +ToolDefinitions and +SystemPrompt extensions
@MainActor final class AIChatViewModel {
    enum ToolKind { case browser, agents }
    static var userAskToolDefinition: AgentToolDefinition { stubDef("user_ask") }
    static func toolEnabled(_ kind: ToolKind) -> Bool { true }

    var _cachedTimeDate: Date = .distantPast
    var _cachedTimeString: String = ""
    var contextFixedTokens: Int = 0
    var agentId: String? = nil
    var agentRole: AgentRunRole = .main
    var groupId: String? = nil
    var groupPromptBlock: String? = nil
    var sessionId: String? = "sess-test"
    var sessionSource: String? = nil
    var resolvedToolPolicy: AgentToolPolicy = .standalone
    var memoryEnabled: Bool = true
    var isNoticeDriven: Bool = false
    var chatMode: ChatMode = .normal
    var selectedModel = Model()
    var isHelper: Bool = false
    var helperConfig: String? = nil
    var helperIdentitySection: String = "Helper identity natively on iOS."
    var userAskExposed: Bool = false

    var runtimePolicy: AgentRuntimePolicy { AgentRuntimePolicies.policy(for: sessionSource) }
    var effectiveToolPolicy: AgentToolPolicy {
        if agentRole == .executor { return .standalone }
        return runtimePolicy.toolPolicyOverride ?? resolvedToolPolicy
    }
    var liteModeActive: Bool {
        chatMode == .lite && agentRole != .executor && runtimePolicy.allowsLiteMode
    }
    func resolveCurrentEntry() -> Entry? { nil }
}

// MARK: - Verification Suite

@main struct ISHRemovalAgentPolicyChecks {
    static let forbiddenCaseInsensitiveSubstrings: [String] = [
        "shell_execute",
        "apk add",
        "apk search",
        "minis-mcp-cli",
        "alpine",
        "busybox",
        "matplotlib",
        "open_terminal",
    ]

    static let ishWordRegex = try! NSRegularExpression(pattern: #"\bish\b"#, options: [.caseInsensitive])

    static func assertNoForbidden(_ label: String, _ text: String) {
        let lower = text.lowercased()
        for token in forbiddenCaseInsensitiveSubstrings {
            precondition(!lower.contains(token),
                         "[\(label)] must not contain forbidden token '\(token)'")
        }
        precondition(!text.contains("iSH"), "[\(label)] must not contain 'iSH'")
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        precondition(ishWordRegex.firstMatch(in: text, options: [], range: range) == nil,
                     "[\(label)] must not contain standalone word 'ish'")
    }

    @MainActor static func main() async {
        VoiceAgentConfiguration.install()

        // 1. Shell runtime policy defaults to false across all session sources under DISABLE_ISH_RUNTIME
        precondition(AgentRuntimePolicy().requiresShellRuntime == false)
        precondition(AgentRuntimePolicies.bootsShellForUnconfiguredSessions == false)
        for src: String? in [nil, "chat", "shortcut", "hardware", "group", "subagent",
                             "meeting_minutes", "xiaolan_voice", "meeting_assistant"] {
            precondition(AgentRuntimePolicies.requiresShellRuntime(for: src) == false,
                         "requiresShellRuntime must be false for \(String(describing: src))")
        }

        // 2. Lite mode has zero shell_execute and clean prompt
        let liteTools = LiteModePrompt.toolDefinitions
        precondition(!liteTools.contains(where: { $0.name == "shell_execute" }))
        precondition(liteTools.map(\.name) == ["file_read", "file_write"])
        let litePrompt = LiteModePrompt.render(agentId: nil, timeString: "2026-12-01 10:00")
        assertNoForbidden("LiteModePrompt.render", litePrompt)

        // 3. Standalone main chat: no shell_execute, exposes all native capability groups + HTTP MCP
        let standaloneVM = AIChatViewModel()
        let standaloneTools = standaloneVM.makeAgentTools()
        let standaloneNames = Set(standaloneTools.map(\.name))
        precondition(!standaloneNames.contains("shell_execute"), "standalone must never register shell_execute")
        for expected in [
            "file_read", "file_write", "file_edit", "browser_use", "read_image",
            "memory_write", "memory_get",
            "apple_core", "apple_personal", "apple_media_sensors", "minis_platform", "yima_extensions",
            "mcp_list_tools", "mcp_call_tool",
        ] {
            precondition(standaloneNames.contains(expected), "standalone missing expected tool: \(expected)")
        }
        // Verify tool descriptions & parameter descriptions have no shell/Linux/open_terminal/cookie-sh leftovers
        for tool in standaloneTools {
            assertNoForbidden("tool.description(\(tool.name))", tool.description)
            precondition(!tool.description.contains("Linux filesystem"), "\(tool.name) still mentions Linux filesystem")
            precondition(!tool.description.contains("env_cookies_xxx.sh"), "\(tool.name) still mentions env_cookies_xxx.sh")
            for (paramName, param) in tool.parameters {
                assertNoForbidden("tool.param(\(tool.name).\(paramName))", param.description)
            }
        }

        // 4. runtimeToolRefusal ALWAYS refuses shell_execute, even if forged into `tools`
        let forgedTools = standaloneTools + [stubDef("shell_execute")]
        let refusal = standaloneVM.runtimeToolRefusal(name: "shell_execute", tools: forgedTools)
        precondition(refusal != nil, "runtimeToolRefusal must unconditionally refuse shell_execute")

        // 5. Lite mode via makeAgentTools()
        let liteVM = AIChatViewModel()
        liteVM.chatMode = .lite
        let liteVMTools = liteVM.makeAgentTools()
        precondition(!liteVMTools.contains(where: { $0.name == "shell_execute" }))
        precondition(Set(liteVMTools.map(\.name)) == ["file_read", "file_write"])
        assertNoForbidden("liteVM.baseSystemPrompt", liteVM.baseSystemPrompt)

        // 6. Local executor subagent
        let execVM = AIChatViewModel()
        execVM.agentRole = .executor
        let execNames = Set(execVM.makeAgentTools().map(\.name))
        precondition(!execNames.contains("shell_execute"))
        precondition(execNames.contains("apple_core"))
        precondition(execNames.contains("apple_personal"))
        precondition(execNames.contains("apple_media_sensors"))
        precondition(execNames.contains("minis_platform"))
        precondition(execNames.contains("yima_extensions"))
        precondition(execNames.contains("mcp_list_tools"))
        precondition(execNames.contains("mcp_call_tool"))
        precondition(!execNames.contains("memory_write"))
        assertNoForbidden("execVM.baseSystemPrompt", execVM.baseSystemPrompt)

        // 7. MeetingMinutesRuntime stays strictly limited (no native/MCP/browser/shell leak)
        let minutesVM = AIChatViewModel()
        minutesVM.sessionSource = MeetingMinutesRuntime.source
        let minutesNames = Set(minutesVM.makeAgentTools().map(\.name))
        precondition(minutesNames == ["file_read", "file_write", "file_edit", "memory_get", "yima_items"],
                     "MeetingMinutesRuntime leaked tools: \(minutesNames)")

        // 8. Xiaolan & Meeting Assistant stay strictly orchestrator-scoped
        for src in ["xiaolan_voice", "meeting_assistant"] {
            let vm = AIChatViewModel()
            vm.sessionSource = src
            let names = Set(vm.makeAgentTools().map(\.name))
            precondition(!names.contains("shell_execute"))
            precondition(names.contains("apple_native"))
            precondition(names.contains("answer_user"))
            precondition(names.contains("yima_items"))
            precondition(!names.contains("apple_core"))
            precondition(!names.contains("mcp_call_tool"))
            assertNoForbidden("voicePrompt(\(src))", vm.baseSystemPrompt)
        }

        // 9. System prompts & orchestrator prompts contain ZERO forbidden iSH tokens
        assertNoForbidden("standaloneVM.baseSystemPrompt", standaloneVM.baseSystemPrompt)
        precondition(standaloneVM.baseSystemPrompt.contains("DSH remote session"))
        precondition(standaloneVM.baseSystemPrompt.contains("mcp_list_tools"))
        precondition(standaloneVM.baseSystemPrompt.contains("apple_core"))

        let orchVM = AIChatViewModel()
        orchVM.resolvedToolPolicy = .orchestrator
        let orchPrompt = orchVM.baseSystemPrompt
        assertNoForbidden("orchVM.baseSystemPrompt", orchPrompt)
        precondition(orchPrompt.contains("DSH remote session"))

        let preamble = OrchestratorPrompt.executorPreamble(taskId: "task-123")
        assertNoForbidden("OrchestratorPrompt.executorPreamble", preamble)
        precondition(!preamble.contains("mkdir -p"), "executorPreamble must not instruct mkdir -p")
        precondition(preamble.contains("create_dirs: true"))

        for def in SubagentTools.definitions {
            assertNoForbidden("SubagentTools.\(def.name)", def.description)
        }
        assertNoForbidden("SystemPromptBuilder.identitySection", SystemPromptBuilder.identitySection(for: nil))

        // 10. ScheduledPresetToolCall rejects shell presets under DISABLE_ISH_RUNTIME
        let presetResult = ScheduledPresetToolCall.fromCLI(
            command: "echo hi", timeoutSeconds: nil, tool: nil, toolArgs: nil
        )
        if case .failure = presetResult {
            // expected
        } else {
            preconditionFailure("ScheduledPresetToolCall.fromCLI must reject shell commands under DISABLE_ISH_RUNTIME")
        }

        // 11. AppleCoreTool covers all 6 core Apple commands + permission check + redaction
        precondition(AppleCoreTool.commands == [
            "apple-calendar", "apple-reminders", "apple-location",
            "apple-maps", "apple-weather", "apple-device",
        ])
        EnvVarRedactor.secrets = ["sk-live-999"]
        let coreRes = await NativeCapabilityTools.execute(
            toolName: "apple_core",
            args: ["tool_title": "查今日日程", "command": "apple-calendar", "arguments": ["list", "--today"]],
            sessionId: "sess-1"
        )!
        precondition(coreRes.success)
        precondition(!coreRes.output.contains("sk-live-999"))
        precondition(coreRes.output.contains("********"))
        precondition(NativeOffloadDirectRegistry.calls.last?.0 == "apple-calendar")
        precondition(OffloadPermissionManager.shared.checks.last == "apple-calendar")

        let badCore = await NativeCapabilityTools.execute(
            toolName: "apple_core",
            args: ["command": "apple-healthkit"],
            sessionId: "sess-1"
        )!
        precondition(!badCore.success)

        print("PASS: DISABLE_ISH_RUNTIME agent policy, tool definitions, prompts, orchestrator/lite/voice/minutes boundaries, and AppleCoreTool all verified with zero iSH/shell_execute leftovers.")
    }
}
