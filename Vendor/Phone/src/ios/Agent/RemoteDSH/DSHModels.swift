import Foundation

// Wire vocabulary verified against DSH 0.2.1-rc.2, build 332895e0.
struct DSHSessionSummary: Identifiable {
    let id: String
    let title: String
    let updatedAt: Date
    let isRunning: Bool
    let cwd: String?
    var isArchived: Bool = false
}

struct DSHSessionSearchResult: Identifiable {
    let id: String
    let snippet: String
}

enum DSHChatRole: String { case user, assistant, tool }
enum DSHConnectionState: Equatable { case connecting, connected, reconnecting, disconnected }

struct DSHChatTool: Identifiable {
    let id: String
    let name: String
    let arguments: String
    var status: String = "running"
    var output: String?
}

/// The numbered text envelope returned by DSH read_file, not a general XML format.
struct DSHFileReadOutput {
    let path: String
    let content: String
    let notices: String?

    static func parse(_ raw: String) -> DSHFileReadOutput? {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let header = "</path>\n<type>file</type>\n<content>"
        guard text.hasPrefix("<path>"), let headerEnd = text.range(of: header),
              let closing = text.range(of: "\n</content>", options: .backwards),
              closing.lowerBound >= headerEnd.upperBound,
              text[closing.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let path = String(text[text.index(text.startIndex, offsetBy: 6)..<headerEnd.lowerBound])
        guard !path.isEmpty, !path.contains("\n") else { return nil }
        var body = String(text[headerEnd.upperBound..<closing.lowerBound])
        if body.hasPrefix("\n") { body.removeFirst() }
        if body.isEmpty { return DSHFileReadOutput(path: path, content: "", notices: nil) }

        var content: [String] = []
        var notices: [String] = []
        var previousLine: Int?
        for line in body.components(separatedBy: "\n") {
            if let colon = line.firstIndex(of: ":"), !line[..<colon].isEmpty,
               line[..<colon].unicodeScalars.allSatisfy({ (48...57).contains($0.value) }),
               let number = Int(line[..<colon]), number > 0 {
                let afterColon = line.index(after: colon)
                guard afterColon == line.endIndex || line[afterColon] == " ", notices.isEmpty else { return nil }
                if let previousLine {
                    guard previousLine < Int.max, number == previousLine + 1 else { return nil }
                }
                let start = afterColon == line.endIndex ? afterColon : line.index(after: afterColon)
                content.append(String(line[start...]))
                previousLine = number
            } else {
                // A numbered file's trailing EOF/truncation metadata stays visible separately.
                // Mixed or unnumbered formats fall back to the original literal tool result.
                guard previousLine != nil else { return nil }
                notices.append(line)
            }
        }
        return DSHFileReadOutput(path: path, content: content.joined(separator: "\n"),
                                 notices: notices.isEmpty ? nil : notices.joined(separator: "\n"))
    }
}

enum DSHChatPartKind {
    case text(String)
    case reasoning(String)
    case tool(DSHChatTool)
}

struct DSHChatPart: Identifiable {
    let id: String
    var kind: DSHChatPartKind
}

struct DSHChatEntry: Identifiable {
    let id: String
    var role: DSHChatRole
    var text: String = ""
    var reasoning: String = ""
    var isStreaming: Bool = false
    var toolName: String?
    var toolOutput: String?
    var toolStatus: String?
    var tools: [DSHChatTool] = []
    /// Authoritative display order; aggregate fields above remain available to existing callers.
    var parts: [DSHChatPart] = []
    var turn: Int?
    var step: Int?
    var sourceMessageID: String?
}

enum DSHInteractionKind { case approval, questions }
struct DSHQuestionOption: Identifiable {
    var id: String { label }
    let label: String
    let detail: String
}
struct DSHQuestion: Identifiable {
    let id: String
    let prompt: String
    let detail: String
    let options: [DSHQuestionOption]
    let allowsMultiple: Bool
}
struct DSHQuestionAnswer {
    let id: String
    let selected: [String]
    var custom: String? = nil
}
struct DSHInteraction: Identifiable {
    let id: String
    let sessionID: String
    let kind: DSHInteractionKind
    let title: String
    let detail: String
    let questions: [DSHQuestion]
}
struct DSHAgentPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let isDefault: Bool
    let order: Int

    var displayName: String { name.isEmpty ? id : name }
    var isACP: Bool { id.hasPrefix("oneagents-acp-") }
}

enum DSHSessionPath {
    /// A Mac absolute path the user has already confirmed. Relative text is rejected
    /// so a half-typed value cannot become the directory sent to session/create.
    static func confirmedAbsolutePath(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("/") else { return nil }
        return value
    }

    static func lastComponent(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

/// Choices carried from an existing session into the next new draft.
struct DSHDraftSeed {
    let serviceID: UUID
    let cwd: String?
    let preset: String
    static var pending: DSHDraftSeed?
}

struct DSHModelOption: Identifiable {
    var id: String { provider + "/" + model }
    let provider: String
    let model: String
    let name: String
    let reasoningEfforts: [String]
}
struct DSHModelSelection {
    let provider: String
    let model: String
    let reasoningEffort: String?
}
struct DSHChatSnapshot {
    let sessionID: String
    var title: String = ""
    var entries: [DSHChatEntry] = []
    var isRunning: Bool = false
    var interactions: [DSHInteraction] = []
    var connectionState: DSHConnectionState = .connecting
    var hasMore: Bool = false
    var agentPreset: String?
    var modelSelection: DSHModelSelection?
}

enum DSHClientError: LocalizedError {
    case invalidAddress, unauthorized, invalidResponse, unsupportedVersion, historyGap, staleInteraction
    case notADSHWebService
    case remote(String, String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return NSLocalizedString("远程服务地址无效。", comment: "DSH remote chat")
        case .unauthorized: return NSLocalizedString("远程服务登录已失效，请更新连接凭据。", comment: "DSH remote chat")
        case .invalidResponse: return NSLocalizedString("远程服务返回了无法识别的数据。", comment: "DSH remote chat")
        case .unsupportedVersion: return NSLocalizedString("此远程服务的协议版本暂不受支持。", comment: "DSH remote chat")
        case .historyGap: return NSLocalizedString("远程会话更新不完整，正在重新读取。", comment: "DSH remote chat")
        case .staleInteraction: return NSLocalizedString("此请求已失效，请等待重新连接后的最新请求。", comment: "DSH remote chat")
        case .notADSHWebService:
            return NSLocalizedString("这个地址上没有 DSH Web 服务。请确认电脑上运行的是 dsh web，并使用它打印的地址和端口。", comment: "DSH remote chat")
        case .remote(let code, let message):
            switch code.lowercased() {
            case "rate_limited":
                return NSLocalizedString("请求太密，电脑暂时拒绝了。请等大约一分钟再试。", comment: "DSH remote chat")
            case "unauthorized", "auth_required", "token_expired":
                return NSLocalizedString("远程服务登录已失效，请更新连接凭据。", comment: "DSH remote chat")
            default:
                return "\(message)（\(code)）"
            }
        }
    }

    /// True when retrying cannot succeed without a new credential or address.
    ///
    /// Every other failure is worth keeping the connection for: a dropped
    /// socket or a busy Host must not force another token exchange.
    var poisonsCredential: Bool {
        switch self {
        case .unauthorized, .invalidAddress:
            return true
        case .remote(let code, _):
            return ["unauthorized", "auth_required", "auth_invalid", "token_expired",
                    "account_auth_required", "device_revoked"].contains(code.lowercased())
        default:
            return false
        }
    }
}

enum DSHWire {
    static func object(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
    static func array(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }
    /// Wire timestamps are integer milliseconds. JSONSerialization boxes them as
    /// NSNumber/Int, so `as? Double` misses the live session/list payload.
    static func milliseconds(_ value: Any?) -> Double? {
        if value is Bool { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    /// Archive membership lives on `workspace/follow`, not on `session/list`.
    /// Returns nil when the frame does not carry the archive set.
    static func archivedSessionIDs(in frame: [String: Any]) -> Set<String>? {
        let type = frame["type"] as? String
        if type == "archived" { return stringSet(frame["archivedSessionIds"]) }
        if type == "baseline" || type == "replace" {
            return stringSet(object(frame["value"])["archivedSessionIds"])
        }
        if frame["archivedSessionIds"] != nil { return stringSet(frame["archivedSessionIds"]) }
        return nil
    }

    static func stringSet(_ value: Any?) -> Set<String> {
        Set(((value as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty })
    }
    static func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    static func decode(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DSHClientError.invalidResponse
        }
        return value
    }
    static func text(_ content: Any?) -> String {
        if let string = content as? String { return string }
        return array(content).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
    }
    static func open(streamID: String, endpoint: String, arguments: [String: Any]) -> [String: Any] {
        ["type": "open", "streamId": streamID, "endpoint": endpoint, "payload": ["args": arguments]]
    }
    static func response(_ data: Data, requestID: String) throws -> Any {
        let envelope = try decode(data)
        guard envelope["type"] as? String == "server-response", envelope["rpcId"] as? String == requestID,
              let result = envelope["result"] as? [String: Any], let ok = result["ok"] as? Bool else {
            throw DSHClientError.invalidResponse
        }
        if !ok {
            let error = object(result["error"])
            throw DSHClientError.remote(error["code"] as? String ?? "gateway/internal",
                                        error["message"] as? String ?? NSLocalizedString("远程请求失败", comment: "DSH remote chat"))
        }
        return result["value"] ?? NSNull()
    }
}
