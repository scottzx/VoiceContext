import Foundation

// MARK: - Argument Parsing & Formatting Helpers (Platform-Independent)

public enum MCPAgentToolHelpers {
    public static let listToolsName = "mcp_list_tools"
    public static let callToolName = "mcp_call_tool"
    public static let toolNames: Set<String> = [listToolsName, callToolName]

    /// Parses `arguments` supplied to `mcp_call_tool`. Accepts:
    /// - `nil` or empty/whitespace string -> empty dictionary `[:]`
    /// - JSON object string (e.g. `"{\"query\":\"swift\"}"`)
    /// - Raw `[String: Any]` dictionary
    public static func parseToolArguments(_ raw: Any?) throws -> [String: MCPJSONValue] {
        guard let raw else { return [:] }
        if raw is NSNull { return [:] }

        if let dict = raw as? [String: Any] {
            var out: [String: MCPJSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = MCPJSONValue(foundationObject: v)
            }
            return out
        }

        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [:] }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else {
                throw MCPClientError.parseError("`arguments` must be a valid JSON object string (e.g. '{\"key\":\"value\"}').")
            }
            guard let dict = obj as? [String: Any] else {
                throw MCPClientError.parseError("`arguments` must be a JSON object (dictionary), not an array or scalar.")
            }
            var out: [String: MCPJSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = MCPJSONValue(foundationObject: v)
            }
            return out
        }

        throw MCPClientError.parseError("`arguments` must be a JSON object or JSON object string.")
    }

    public static func formatToolList(server: String, tools: [MCPToolSchema], maxBytes: Int = 256 * 1024) -> String {
        if tools.isEmpty {
            return "MCP server '\(server)' reported no tools."
        }
        var entries: [[String: Any]] = []
        entries.reserveCapacity(tools.count)
        for tool in tools {
            var entry: [String: Any] = [
                "name": tool.name,
                "description": tool.description,
            ]
            if let data = tool.inputSchemaJSON.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                entry["inputSchema"] = obj
            } else {
                entry["inputSchema"] = [:]
            }
            entries.append(entry)
        }
        let envelope: [String: Any] = [
            "server": server,
            "count": tools.count,
            "tools": entries,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return tools.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
        }
        if text.utf8.count <= maxBytes {
            return text
        }
        let suffix = "\n… [truncated to \(maxBytes) bytes]"
        let budget = max(0, maxBytes - suffix.utf8.count)
        var bytes = 0
        var endIndex = text.startIndex
        for idx in text.indices {
            let charBytes = text[idx].utf8.count
            if bytes + charBytes > budget { break }
            bytes += charBytes
            endIndex = text.index(after: idx)
        }
        return String(text[..<endIndex]) + suffix
    }
}

// MARK: - First-Class Agent Tool Definitions & Execution (App Builds)

#if VOICE_AGENT_FUSION

/// First-class pure-Swift MCP tools (`mcp_list_tools` and `mcp_call_tool`) replacing `minis-mcp-cli`.
enum MCPAgentTools {
    static let toolNames: Set<String> = MCPAgentToolHelpers.toolNames

    static let listToolsDefinition = AgentToolDefinition(
        name: MCPAgentToolHelpers.listToolsName,
        description: "List available tools and their JSON input schemas from an enabled HTTP/HTTPS MCP server. Use this before calling `mcp_call_tool` to inspect exact tool names and parameter schemas.",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short action summary in the user's language (e.g. 'List tools from Notion MCP')."
            ),
            "server": AgentToolParam(
                type: .string,
                description: "Name of an enabled HTTP MCP server listed in the system prompt."
            ),
            "refresh": AgentToolParam(
                type: .boolean,
                description: "Optional. Set true to reconnect and bypass the cached tool list."
            ),
        ],
        required: ["tool_title", "server"],
        propertyOrdering: ["tool_title", "server", "refresh"]
    )

    static let callToolDefinition = AgentToolDefinition(
        name: MCPAgentToolHelpers.callToolName,
        description: "Invoke a tool on an enabled HTTP/HTTPS MCP server over native Swift HTTP/SSE. Pass arguments as a JSON object string matching the tool's inputSchema from `mcp_list_tools`. Local STDIO MCP servers are not supported on iOS (use a DSH desktop remote session instead).",
        parameters: [
            "tool_title": AgentToolParam(
                type: .string,
                description: "Short action summary in the user's language (e.g. 'Search pages via Notion MCP')."
            ),
            "server": AgentToolParam(
                type: .string,
                description: "Name of an enabled HTTP MCP server."
            ),
            "tool": AgentToolParam(
                type: .string,
                description: "Exact tool name returned by `mcp_list_tools`."
            ),
            "arguments": AgentToolParam(
                type: .string,
                description: "Optional JSON object string of arguments matching the tool's inputSchema (e.g. '{\"query\":\"roadmap\"}'). Omit or pass '{}' when no arguments are needed."
            ),
        ],
        required: ["tool_title", "server", "tool"],
        propertyOrdering: ["tool_title", "server", "tool", "arguments"]
    )

    static let definitions: [AgentToolDefinition] = [
        listToolsDefinition,
        callToolDefinition,
    ]

    /// Executes `mcp_list_tools` or `mcp_call_tool`. Returns `nil` when `toolName` is not an MCP tool.
    @MainActor
    static func execute(
        toolName: String,
        args: [String: Any],
        sessionId: String?
    ) async -> (output: String, success: Bool)? {
        guard toolNames.contains(toolName) else { return nil }

        guard let rawServer = args["server"] as? String else {
            return ("Missing required parameter: server.", false)
        }
        let server = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !server.isEmpty else {
            return ("Parameter `server` must not be empty.", false)
        }

        // Validate server existence, transport type, and session enablement.
        let store = MCPStore.shared
        guard let config = store.servers.first(where: { $0.id == server }) else {
            return ("MCP server '\(server)' not found. Check configured servers in Settings → MCP Integrations.", false)
        }
        if config.isSTDIO || !config.isHTTP {
            return (
                "MCP server '\(server)' uses local STDIO transport, which is not supported on iOS. "
                + "This device only supports HTTP/HTTPS MCP servers; please switch to a DSH desktop remote session to use STDIO MCP servers.",
                false
            )
        }
        let isEnabled: Bool
        if let sid = sessionId, !sid.isEmpty {
            isEnabled = store.isEnabledForSession(server, sessionId: sid)
        } else {
            isEnabled = config.enabled
        }
        guard isEnabled else {
            return ("MCP server '\(server)' is disabled for this session. Enable it in the session's MCP settings to use it.", false)
        }

        switch toolName {
        case MCPAgentToolHelpers.listToolsName:
            let refresh = (args["refresh"] as? Bool) ?? false
            do {
                let tools = try await MCPClientManager.shared.listTools(server: server, refresh: refresh)
                let formatted = MCPAgentToolHelpers.formatToolList(server: server, tools: tools)
                let redacted = await redactOffMain(formatted)
                return (redacted, true)
            } catch {
                let redacted = await redactOffMain(error.localizedDescription)
                return (redacted, false)
            }

        case MCPAgentToolHelpers.callToolName:
            guard let rawTool = args["tool"] as? String else {
                return ("Missing required parameter: tool.", false)
            }
            let tool = rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tool.isEmpty else {
                return ("Parameter `tool` must not be empty.", false)
            }
            do {
                let parsedArgs = try MCPAgentToolHelpers.parseToolArguments(args["arguments"])
                let outcome = try await MCPClientManager.shared.callTool(
                    server: server,
                    tool: tool,
                    arguments: parsedArgs
                )
                let rendered = outcome.renderedText(maxBytes: 256 * 1024)
                let redacted = await redactOffMain(rendered)
                return (redacted, !outcome.isError)
            } catch {
                let redacted = await redactOffMain(error.localizedDescription)
                return (redacted, false)
            }

        default:
            return nil
        }
    }

    private static func redactOffMain(_ text: String) async -> String {
        await Task.detached(priority: .userInitiated) {
            EnvVarRedactor.redactIfEnabled(text).0
        }.value
    }
}

#endif
