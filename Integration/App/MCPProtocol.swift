import Foundation

// MARK: - Errors

/// Typed error surface for the pure-Swift native MCP client.
public enum MCPClientError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL(String)
    case unsupportedTransport(String)
    case serverNotFound(String)
    case serverDisabled(String)
    case authRequired(server: String, detail: String)
    case httpError(statusCode: Int, body: String)
    case parseError(String)
    case rpcError(code: Int, message: String, data: String?)
    case timeout(seconds: TimeInterval)
    case cancelled
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid MCP server URL: \(url). Only http:// and https:// URLs are supported."
        case .unsupportedTransport(let detail):
            return detail
        case .serverNotFound(let server):
            return "MCP server '\(server)' not found."
        case .serverDisabled(let server):
            return "MCP server '\(server)' is disabled for this session."
        case .authRequired(let server, let detail):
            let encoded = server.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? server
            let link = "[Authorize](minis://settings/mcp-servers/\(encoded))"
            if detail.isEmpty {
                return "Server '\(server)' requires OAuth authorization — tap \(link) to sign in."
            }
            return "\(detail) — tap \(link) to authorize."
        case .httpError(let statusCode, let body):
            let snippet = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if snippet.isEmpty {
                return "MCP server returned HTTP \(statusCode)."
            }
            return "MCP server returned HTTP \(statusCode): \(String(snippet.prefix(300)))"
        case .parseError(let detail):
            return "Failed to parse MCP server response: \(detail)"
        case .rpcError(let code, let message, let data):
            if let data, !data.isEmpty {
                return "MCP JSON-RPC error (\(code)): \(message) [\(data)]"
            }
            return "MCP JSON-RPC error (\(code)): \(message)"
        case .timeout(let seconds):
            return "MCP request timed out after \(Int(seconds))s."
        case .cancelled:
            return "MCP request was cancelled."
        case .transport(let detail):
            return "MCP transport error: \(detail)"
        }
    }

    /// True when the server indicates our MCP session is stale, unknown, or already initialized,
    /// meaning dropping the session and re-handshaking once should recover.
    public var isSessionStateError: Bool {
        switch self {
        case .httpError(let code, let body):
            let lower = body.lowercased()
            if code == 404 || code == 400 {
                return lower.contains("session") || lower.contains("already initialized")
            }
            return false
        case .rpcError(_, let message, let data):
            let combined = (message + " " + (data ?? "")).lowercased()
            return combined.contains("already initialized") || combined.contains("session")
        default:
            return false
        }
    }
}

// MARK: - Sendable JSON Value

/// Sendable, lossless JSON value representation for JSON-RPC 2.0 payloads and MCP schemas.
public enum MCPJSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([MCPJSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: MCPJSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let b):
            try container.encode(b)
        case .int(let i):
            try container.encode(i)
        case .double(let d):
            try container.encode(d)
        case .string(let s):
            try container.encode(s)
        case .array(let arr):
            try container.encode(arr)
        case .object(let obj):
            try container.encode(obj)
        }
    }

    /// Converts an arbitrary Foundation JSONSerialization object into `MCPJSONValue`.
    public init(foundationObject: Any) {
        switch foundationObject {
        case is NSNull:
            self = .null
        case let value as MCPJSONValue:
            self = value
        case let b as Bool:
            self = .bool(b)
        case let n as NSNumber:
            // Distinguish CFBoolean from integer/floating-point NSNumber.
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                let d = n.doubleValue
                if d.rounded(.towardZero) == d,
                   d >= Double(Int64.min),
                   d <= Double(Int64.max),
                   let exact = Int64(exactly: d) {
                    self = .int(exact)
                } else {
                    self = .double(d)
                }
            }
        case let s as String:
            self = .string(s)
        case let arr as [Any]:
            self = .array(arr.map { MCPJSONValue(foundationObject: $0) })
        case let dict as [String: Any]:
            var out: [String: MCPJSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = MCPJSONValue(foundationObject: v)
            }
            self = .object(out)
        default:
            self = .string(String(describing: foundationObject))
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return Int(exactly: i)
        case .double(let d): return Int(exactly: d)
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    public var arrayValue: [MCPJSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: MCPJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public subscript(key: String) -> MCPJSONValue? {
        guard case .object(let dict) = self else { return nil }
        return dict[key]
    }

    public func jsonString(prettyPrinted: Bool = false) -> String {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        guard let data = try? encoder.encode(self),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

// MARK: - JSON-RPC 2.0 Wire Types

public struct MCPJSONRPCRequest: Encodable, Sendable {
    public let jsonrpc: String
    public let id: Int?
    public let method: String
    public let params: MCPJSONValue?

    public init(id: Int?, method: String, params: MCPJSONValue? = nil) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct MCPJSONRPCNotification: Encodable, Sendable {
    public let jsonrpc: String
    public let method: String
    public let params: MCPJSONValue?

    public init(method: String, params: MCPJSONValue? = nil) {
        self.jsonrpc = "2.0"
        self.method = method
        self.params = params
    }
}

public struct MCPJSONRPCError: Codable, Equatable, Sendable {
    public let code: Int
    public let message: String
    public let data: MCPJSONValue?
}

public struct MCPJSONRPCResponse: Decodable, Sendable {
    public let jsonrpc: String?
    public let id: MCPJSONValue?
    public let result: MCPJSONValue?
    public let error: MCPJSONRPCError?

    public var requestIDInt: Int? {
        id?.intValue
    }
}

// MARK: - MCP Domain Types

public struct MCPClientInfo: Codable, Equatable, Sendable {
    public let name: String
    public let version: String

    public init(name: String = "yima-mcp-client", version: String = "1.0.0") {
        self.name = name
        self.version = version
    }

    public static let `default` = MCPClientInfo()
}

public struct MCPServerCapabilities: Equatable, Sendable {
    public let protocolVersion: String?
    public let serverName: String?
    public let serverVersion: String?
    public let instructions: String?
    public let hasTools: Bool
    public let rawCapabilities: MCPJSONValue?

    public init(from result: MCPJSONValue?) {
        self.protocolVersion = result?["protocolVersion"]?.stringValue
        let serverInfo = result?["serverInfo"]
        self.serverName = serverInfo?["name"]?.stringValue
        self.serverVersion = serverInfo?["version"]?.stringValue
        self.instructions = result?["instructions"]?.stringValue
        let caps = result?["capabilities"]
        self.rawCapabilities = caps
        self.hasTools = caps?["tools"] != nil
    }
}

public struct MCPToolSchema: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let inputSchemaJSON: String

    public init(name: String, description: String, inputSchemaJSON: String) {
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
    }

    public static func parseList(from result: MCPJSONValue?) -> (tools: [MCPToolSchema], nextCursor: String?) {
        let nextCursor = result?["nextCursor"]?.stringValue
        guard let rawTools = result?["tools"]?.arrayValue else {
            return ([], nextCursor)
        }
        var tools: [MCPToolSchema] = []
        tools.reserveCapacity(rawTools.count)
        for item in rawTools {
            guard let name = item["name"]?.stringValue, !name.isEmpty else { continue }
            let description = item["description"]?.stringValue ?? ""
            let inputSchema = item["inputSchema"] ?? .object([:])
            tools.append(MCPToolSchema(
                name: name,
                description: description,
                inputSchemaJSON: inputSchema.jsonString(prettyPrinted: false)
            ))
        }
        return (tools, nextCursor)
    }
}

public enum MCPContentBlock: Equatable, Sendable {
    case text(String)
    case image(mimeType: String, dataBase64: String)
    case resource(uri: String?, mimeType: String?, text: String?, blobBase64: String?)
    case other(type: String, rawJSON: String)

    public static func parse(from value: MCPJSONValue) -> MCPContentBlock {
        let type = value["type"]?.stringValue ?? "unknown"
        switch type {
        case "text":
            return .text(value["text"]?.stringValue ?? "")
        case "image":
            return .image(
                mimeType: value["mimeType"]?.stringValue ?? "application/octet-stream",
                dataBase64: value["data"]?.stringValue ?? ""
            )
        case "resource":
            let res = value["resource"]
            return .resource(
                uri: res?["uri"]?.stringValue ?? value["uri"]?.stringValue,
                mimeType: res?["mimeType"]?.stringValue ?? value["mimeType"]?.stringValue,
                text: res?["text"]?.stringValue,
                blobBase64: res?["blob"]?.stringValue
            )
        default:
            return .other(type: type, rawJSON: value.jsonString(prettyPrinted: false))
        }
    }
}

public struct MCPToolCallOutcome: Equatable, Sendable {
    public let content: [MCPContentBlock]
    public let isError: Bool
    public let structuredContentJSON: String?

    public init(content: [MCPContentBlock], isError: Bool, structuredContentJSON: String? = nil) {
        self.content = content
        self.isError = isError
        self.structuredContentJSON = structuredContentJSON
    }

    public static func parse(from result: MCPJSONValue?) -> MCPToolCallOutcome {
        guard let result else {
            return MCPToolCallOutcome(content: [], isError: false, structuredContentJSON: nil)
        }
        let isError = result["isError"]?.boolValue ?? false
        let blocks: [MCPContentBlock]
        if let rawContent = result["content"]?.arrayValue {
            blocks = rawContent.map { MCPContentBlock.parse(from: $0) }
        } else {
            blocks = []
        }
        let structured = result["structuredContent"]?.jsonString(prettyPrinted: true)
        if blocks.isEmpty, structured == nil {
            // Non-standard server returned raw JSON result without a content[] envelope.
            return MCPToolCallOutcome(
                content: [.text(result.jsonString(prettyPrinted: true))],
                isError: isError,
                structuredContentJSON: nil
            )
        }
        return MCPToolCallOutcome(content: blocks, isError: isError, structuredContentJSON: structured)
    }

    /// Renders content blocks into a bounded UTF-8 text string suitable for agent tool results.
    public func renderedText(maxBytes: Int = 256 * 1024) -> String {
        var parts: [String] = []
        for block in content {
            switch block {
            case .text(let text):
                if !text.isEmpty {
                    parts.append(text)
                }
            case .image(let mimeType, let dataBase64):
                let approxBytes = (dataBase64.utf8.count * 3) / 4
                parts.append("[image: \(mimeType), ~\(approxBytes) bytes base64]")
            case .resource(let uri, let mimeType, let text, let blobBase64):
                var header = "[resource"
                if let uri, !uri.isEmpty { header += " uri=\(uri)" }
                if let mimeType, !mimeType.isEmpty { header += " mimeType=\(mimeType)" }
                header += "]"
                if let text, !text.isEmpty {
                    parts.append("\(header)\n\(text)")
                } else if let blobBase64, !blobBase64.isEmpty {
                    let approxBytes = (blobBase64.utf8.count * 3) / 4
                    parts.append("\(header) (binary blob, ~\(approxBytes) bytes)")
                } else {
                    parts.append(header)
                }
            case .other(let type, let rawJSON):
                parts.append("[\(type)] \(rawJSON)")
            }
        }
        if let structuredContentJSON, !structuredContentJSON.isEmpty {
            if parts.isEmpty {
                parts.append(structuredContentJSON)
            } else {
                parts.append("Structured content:\n\(structuredContentJSON)")
            }
        }
        let joined = parts.joined(separator: "\n\n")
        return Self.truncateUTF8(joined, maxBytes: maxBytes)
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0, text.utf8.count > maxBytes else { return text }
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

// MARK: - Environment Placeholder Resolution

/// Pure single-pass resolver for `$$VARNAME` and `$${VARNAME}` placeholders in MCP URLs and headers.
///
/// Semantics:
/// - Matches `$$VARNAME` and `$${VARNAME}` where `VARNAME` matches `[A-Za-z_][A-Za-z0-9_]*`.
/// - Single-pass (never recursively expands replacement values).
/// - Leaves literal `$`, `$100`, `$VAR`, `$$123`, or trailing `$$` untouched so ordinary URLs/tokens
///   containing `$` are not mangled.
/// - Unknown / disabled `$$VARNAME` placeholders resolve to `""` (matching `minis-mcp-cli` and
///   `MCPFormSheet`'s disabled-variable warning) unless `keepUnknownPlaceholders` is requested.
public enum MCPEnvPlaceholderResolver {
    private static let pattern = try! NSRegularExpression(
        pattern: #"\$\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))"#
    )

    public static func resolve(_ text: String, env: [String: String]) -> String {
        guard text.contains("$$") else { return text }
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0
        for match in matches {
            let fullRange = match.range(at: 0)
            if fullRange.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let nameRange = match.range(at: 1).location != NSNotFound
                ? match.range(at: 1)
                : match.range(at: 2)
            let name = ns.substring(with: nameRange)
            output += env[name] ?? ""
            cursor = fullRange.location + fullRange.length
        }
        if cursor < ns.length {
            output += ns.substring(from: cursor)
        }
        return output
    }

    public static func resolveHeaders(_ headers: [String: String]?, env: [String: String]) -> [String: String] {
        guard let headers, !headers.isEmpty else { return [:] }
        var resolved: [String: String] = [:]
        resolved.reserveCapacity(headers.count)
        for (key, value) in headers {
            resolved[key] = resolve(value, env: env)
        }
        return resolved
    }

    public static func referencedNames(in text: String) -> [String] {
        guard text.contains("$$") else { return [] }
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var names: [String] = []
        for match in matches {
            let nameRange = match.range(at: 1).location != NSNotFound
                ? match.range(at: 1)
                : match.range(at: 2)
            let name = ns.substring(with: nameRange)
            if seen.insert(name).inserted {
                names.append(name)
            }
        }
        return names
    }
}
