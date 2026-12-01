import Foundation

#if DSH_OFFLINE_TESTS
// The protocol suite supplies its own credential closures and must never touch Keychain.
nonisolated enum DSHCookieCredentialStore {
    static func cookie(for url: URL) -> String? { preconditionFailure("Inject the offline credential loader") }
    static func save(cookie: String, for url: URL) throws { preconditionFailure("Inject the offline credential saver") }
}
#endif

/// Offline protocol checks. No DSH process, model, iPhone, or simulator is contacted.
private final class DSHFixtureProtocol: URLProtocol {
    static var respond: ((URLRequest) throws -> (Int, [String: String], Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, bytes) = try Self.respond(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main
struct DSHProtocolTests {
    @MainActor
    static func main() async throws {
        try journalTests()
        try orderedContentTests()
        fileReadOutputTests()
        try wireTests()
        reconnectPolicyTests()
        try await httpTests()
        print("DSH offline protocol tests passed")
    }

    /// A dropped socket must not spend a token exchange on every retry.
    static func reconnectPolicyTests() {
        var policy = DSHReconnectPolicy()
        precondition(policy.shouldReuseCredential(hasCookie: true),
                     "The first reconnect after a drop may reuse the cookie")
        precondition(!policy.shouldReuseCredential(hasCookie: false),
                     "Without a cookie there is nothing to reuse")
        policy.credentialRejected()
        precondition(!policy.shouldReuseCredential(hasCookie: true),
                     "A rejected credential must not be offered again")
        policy.connected()
        precondition(policy.shouldReuseCredential(hasCookie: true),
                     "A successful connection restores reuse")

        precondition(DSHClientError.unauthorized.poisonsCredential)
        precondition(DSHClientError.invalidAddress.poisonsCredential)
        precondition(DSHClientError.remote("AUTH_INVALID", "").poisonsCredential)
        precondition(DSHClientError.remote("TOKEN_EXPIRED", "").poisonsCredential)
        precondition(!DSHClientError.remote("rate_limited", "").poisonsCredential,
                     "A throttled Host keeps its credential")
        precondition(!DSHClientError.remote("session/writer-held", "Busy").poisonsCredential,
                     "A busy Host keeps its credential")
        precondition(!DSHClientError.historyGap.poisonsCredential,
                     "A history gap is repaired by reading again")
    }

    static func event(_ seq: Int, _ type: String, _ data: [String: Any], surface: Any? = nil) -> [String: Any] {
        var value: [String: Any] = ["type": type, "seq": seq, "time": 123, "data": data]
        if let surface { value["surfaceOp"] = surface }
        return ["type": "event", "event": value]
    }

    static func opening(_ records: [[String: Any]], cursor: Int, more: Bool = false,
                        stream: [String: Any] = [:]) -> [String: Any] {
        ["type": "snapshot", "header": ["id": "test-session", "version": 4, "agentPreset": "standard"],
         "cursor": cursor, "records": records, "hasMore": more, "assistantStream": stream,
         "projections": ["asOfSeq": cursor, "values": ["title": "Fixture"]]]
    }

    static func snapshot(_ reducer: DSHChatReducer) -> DSHChatSnapshot {
        reducer.snapshot(state: .connected, interactions: [])
    }

    static func journalTests() throws {
        var reducer = DSHChatReducer(sessionID: "test-session")
        let user = event(10, "user/message", ["id": "u1", "source": ["kind": "user"],
                                                   "content": [["type": "text", "text": "Hello"]]], surface: "append")
        let hidden = event(11, "user/message", ["id": "system", "source": ["kind": "runtime-context"],
                                                       "content": [["type": "text", "text": "PRIVATE CONTEXT"]]])
        try reducer.apply(opening([user, hidden, event(12, "turn/start", ["turn": 1])], cursor: 12, more: true))
        precondition(snapshot(reducer).entries.map(\.text) == ["Hello"])
        precondition(snapshot(reducer).isRunning && snapshot(reducer).hasMore)
        precondition(snapshot(reducer).agentPreset == "standard")
        reducer.setProjection(key: "modelSelection", value: ["next": ["provider": "remote", "model": "new"]], at: 13)
        reducer.setProjectionValues(["title": "Stale"], at: 11)
        precondition(snapshot(reducer).modelSelection?.model == "new", "Late control baselines cannot erase newer projections")
        reducer.setProjection(key: "modelSelection", value: ["next": NSNull(), "lastUsed": ["provider": "remote", "model": "last"]], at: 13)
        precondition(snapshot(reducer).modelSelection?.model == "last", "JSON null next falls back to the last used model")

        try reducer.apply(["type": "assistant-stream", "frame": ["type": "start", "attemptId": "a1", "revision": 1,
                                                                            "turn": 1, "step": 1, "startedAfterSeq": 12]])
        let delta: [String: Any] = ["type": "assistant-stream", "frame": ["type": "chunk", "attemptId": "a1",
            "revision": 2, "index": 0, "time": 124, "chunk": ["type": "text-delta", "index": 0, "text": "Hi"]]]
        try reducer.apply(delta)
        try reducer.apply(delta)
        precondition(snapshot(reducer).entries.last?.text == "Hi", "Duplicate stream indices cannot double text")
        let live = snapshot(reducer).entries.last!
        precondition(live.turn == 1 && live.step == 1 && live.isStreaming)
        var gap = delta
        var frame = DSHWire.object(gap["frame"])
        frame["index"] = 2
        frame["revision"] = 3
        gap["frame"] = frame
        try expectFailure { try reducer.apply(gap) }

        let assistant = event(13, "assistant/message", ["turn": 1, "step": 1,
            "message": ["id": "a-message", "role": "assistant", "content": [["type": "text", "text": "Hi"]]]], surface: "append")
        try reducer.apply(assistant)
        try reducer.apply(assistant)
        precondition(snapshot(reducer).entries.count == 2, "Durable settlement replaces its streaming counterpart")
        let settled = snapshot(reducer).entries.last!
        precondition(settled.id == live.id && settled.parts.map(\.id) == live.parts.map(\.id),
                     "Observed live settlement keeps message and content-block identities")
        precondition(!settled.isStreaming && settled.sourceMessageID == "a-message")
        try reducer.apply(event(14, "turn/end", ["turn": 1]))
        precondition(!snapshot(reducer).isRunning)
        try expectFailure { try reducer.apply(event(16, "turn/start", ["turn": 2])) }

        try reducer.apply(opening([user, assistant, event(14, "turn/end", ["turn": 1])], cursor: 14))
        precondition(snapshot(reducer).entries.count == 2 && !snapshot(reducer).isRunning,
                     "Reconnect replaces the baseline rather than appending duplicate history")
        let replacement = event(15, "assistant/message", ["message": ["id": "replacement", "content": [
            ["type": "text", "text": "Corrected"]]]], surface: ["op": "replace", "startSeq": 13, "endSeq": 13])
        try reducer.apply(replacement)
        precondition(snapshot(reducer).entries.map(\.text) == ["Hello", "Corrected"])

        var streaming = DSHChatReducer(sessionID: "test-session")
        try streaming.apply(opening([event(0, "turn/start", ["turn": 1])], cursor: 0, stream: ["revision": 9,
            "activeAttempt": ["attemptId": "reconnected", "turn": 1, "step": 1, "startedAfterSeq": 0,
                "nextIndex": 3, "stream": [["type": "text-chunks", "index": 0, "time0": 1,
                                            "dt": [1, 1], "texts": ["Al", "rea", "dy"]]]]]))
        precondition(snapshot(streaming).entries.last?.text == "Already")
        try streaming.apply(["type": "assistant-stream", "frame": ["type": "chunk", "attemptId": "reconnected",
            "revision": 10, "index": 3, "time": 125, "chunk": ["type": "text-delta", "index": 0, "text": " here"]]])
        precondition(snapshot(streaming).entries.last?.text == "Already here")

        let attempt = event(1, "assistant/attempt", ["turn": 1, "step": 1, "stream": [
            ["type": "text-chunks", "index": 0, "texts": ["Interrupted text"], "dt": [], "time0": 1]]])
        try streaming.apply(attempt)
        try streaming.apply(event(2, "turn/end", ["turn": 1]))
        precondition(snapshot(streaming).entries.last?.text == "Interrupted text")
        try reducer.prepend(["records": [event(9, "user/message", ["id": "older", "source": ["kind": "user"],
                "content": [["type": "text", "text": "Older"]]])], "hasMore": false])
        precondition(snapshot(reducer).entries.first?.text == "Older")
        precondition(!snapshot(reducer).hasMore)
        try expectFailure { try reducer.apply(opening([], cursor: 0).merging(["header": ["id": "wrong", "version": 4]]) { _, b in b }) }

        var tools = DSHChatReducer(sessionID: "test-session")
        try tools.apply(opening([event(0, "assistant/message", ["turn": 1, "step": 1, "message": ["id": "tools", "content": [
            ["type": "tool-call", "id": "t1", "name": "read", "arguments": "a"],
            ["type": "tool-call", "id": "t2", "name": "write", "arguments": "b"]]]]),
            event(1, "tool/result", ["role": "tool", "id": "output", "toolCallId": "t1", "content": [["type": "text", "text": "done"]]]),
            event(2, "turn/end", ["turn": 1])], cursor: 2))
        let calls = snapshot(tools).entries.first!.tools
        precondition(calls.count == 2 && calls[0].status == "completed" && calls[0].output == "done")
        precondition(calls[1].status == "unknown", "Missing historical results cannot imply completion or cancellation")
        precondition(snapshot(tools).entries.count == 1, "Attached tool output is not repeated as another chat message")
    }

    static func orderedContentTests() throws {
        var reducer = DSHChatReducer(sessionID: "test-session")
        let content: [[String: Any]] = [
            ["type": "text", "text": "Before"],
            ["type": "tool-call", "id": "call", "name": "read", "arguments": "path=a"],
            ["type": "text", "text": "After"],
            ["type": "reasoning", "text": "A later thought"]
        ]
        let message = event(10, "assistant/message", ["turn": 4, "step": 1,
            "message": ["id": "reused-message-id", "content": content]])
        let output = event(11, "tool/result", ["turn": 4, "step": 1, "message": [
            "id": "result", "toolCallId": "call", "content": [["type": "text", "text": "Found"]]]])
        let continuation = event(12, "assistant/message", ["turn": 4, "step": 2,
            "message": ["id": "reused-message-id", "content": [
                ["type": "text", "text": "Next step"],
                ["type": "tool-call", "id": "reused-call-id", "name": "search", "arguments": "first"],
                ["type": "text", "text": "Between duplicate tool IDs"],
                ["type": "tool-call", "id": "reused-call-id", "name": "search", "arguments": "second"],
                ["type": "text", "text": "Last paragraph"]]]])
        let user = event(13, "user/message", ["id": "next-user", "source": ["kind": "user"],
            "content": [["type": "text", "text": "Next turn"]]])
        let nextTurn = event(14, "assistant/message", ["turn": 5, "step": 1,
            "message": ["id": "next-assistant", "content": [["type": "text", "text": "Separate reply"]]]])
        // Start in the middle of turn 4: the grouping identity comes from the entry,
        // even though this page does not include its turn/start or first assistant step.
        try reducer.apply(opening([continuation, user, nextTurn, event(15, "turn/end", ["turn": 5])],
                                  cursor: 15, more: true))
        let beforePage = snapshot(reducer).entries
        precondition(beforePage[0].turn == 4 && beforePage[2].turn == 5 && beforePage[1].turn == nil)
        let continuationID = beforePage[0].id
        let continuationPartIDs = beforePage[0].parts.map(\.id)
        try reducer.prepend(["records": [event(8, "turn/start", ["turn": 4]),
            event(9, "user/message", ["id": "first-user", "source": ["kind": "user"], "content": []]),
            message, output, continuation], "hasMore": false])
        let entries = snapshot(reducer).entries
        let first = entries.first { $0.step == 1 && $0.turn == 4 }!
        let second = entries.first { $0.step == 2 && $0.turn == 4 }!
        precondition(second.id == continuationID && second.parts.map(\.id) == continuationPartIDs,
                     "Pagination and overlapping records preserve existing entry and part identities")
        precondition(first.sourceMessageID == second.sourceMessageID && first.id != second.id,
                     "Repeated server message IDs cannot overwrite distinct journal content")
        precondition(Set(entries.map(\.id)).count == entries.count)
        precondition(first.text == "BeforeAfter" && first.reasoning == "A later thought" && first.tools.count == 1,
                     "Legacy aggregate fields remain compatible")
        guard case .text("Before") = first.parts[0].kind,
              case .tool(let tool) = first.parts[1].kind,
              case .text("After") = first.parts[2].kind,
              case .reasoning("A later thought") = first.parts[3].kind else {
            preconditionFailure("Text, tool and reasoning parts must retain their source order")
        }
        precondition(tool.output == "Found" && tool.status == "completed",
                     "Tool settlement updates both the aggregate tool and its ordered part")
        precondition(first.tools[0].output == tool.output)
        precondition(second.parts.count == 5 && second.tools.count == 2)
        precondition(second.text == "Next stepBetween duplicate tool IDsLast paragraph")
        precondition(Set(second.parts.map(\.id)).count == second.parts.count,
                     "Repeated call IDs have distinct display identities without dropping surrounding text")

        var retry = DSHChatReducer(sessionID: "test-session")
        try retry.apply(opening([event(0, "assistant/attempt", ["turn": 1, "step": 1, "stream": [
            ["type": "text-chunks", "index": 0, "texts": ["Earlier attempt"]]]])], cursor: 0,
            stream: ["revision": 3, "activeAttempt": ["attemptId": "retry", "turn": 1, "step": 1,
                "startedAfterSeq": 0, "nextIndex": 1, "stream": [
                    ["type": "text-chunks", "index": 2, "texts": ["Live retry"]]]]]))
        let retryEntries = snapshot(retry).entries
        precondition(retryEntries.count == 2 && retryEntries.last?.isStreaming == true,
                     "An earlier settled attempt in the same step cannot hide the current live retry")
        let livePartID = retryEntries.last!.parts[0].id
        try retry.apply(["type": "assistant-stream", "frame": ["type": "chunk", "attemptId": "retry",
            "revision": 4, "index": 1, "chunk": ["type": "reasoning-delta", "index": 0, "text": "Earlier slot"]]])
        precondition(snapshot(retry).entries.last?.parts.last?.id == livePartID,
                     "A live part identity uses the stream block index, not its changing array position")

        var orphan = DSHChatReducer(sessionID: "test-session")
        let orphanResult = event(1, "tool/result", ["id": "orphan", "content": []])
        try orphan.apply(opening([event(0, "turn/start", ["turn": 6]), orphanResult], cursor: 1))
        precondition(snapshot(orphan).entries.first?.turn == 6)
        try orphan.apply(opening([orphanResult], cursor: 1))
        precondition(snapshot(orphan).entries.first?.turn == nil,
                     "A partial page cannot invent the missing turn of an orphan tool result")
    }

    static func fileReadOutputTests() {
        func envelope(_ content: String, path: String = "/项目/README.md", newline: String = "\n") -> String {
            ["<path>\(path)</path>", "<type>file</type>", "<content>", content, "</content>"].joined(separator: newline)
        }
        let markdown = DSHFileReadOutput.parse(envelope("1: # 标题\n2: \n3: - 项目\n4:   保留缩进\n(End of file - total 4 lines)"))!
        precondition(markdown.path == "/项目/README.md")
        precondition(markdown.content == "# 标题\n\n- 项目\n  保留缩进")
        precondition(markdown.notices == "(End of file - total 4 lines)", "EOF metadata is not file Markdown")
        let immediate = DSHFileReadOutput.parse("<path>/README.md</path>\n<type>file</type>\n<content>1: # Immediate\n2: Body\n</content>")!
        precondition(immediate.content == "# Immediate\nBody" && immediate.notices == nil,
                     "The first numbered line may immediately follow the opening content tag")

        let offset = DSHFileReadOutput.parse(envelope("40: ```xml\r\n41: <content>literal</content>\r\n42: ```\r\n43: 9: actual content\r\n44: ", newline: "\r\n"))!
        precondition(offset.content == "```xml\n<content>literal</content>\n```\n9: actual content\n",
                     "Remove one envelope line number, preserving Unicode, blank lines and embedded closing tags")
        precondition(offset.notices == nil)
        let notices = DSHFileReadOutput.parse(envelope("100: Partial text\n\n... output truncated ...\nUse offset=101 to continue."))!
        precondition(notices.content == "Partial text")
        precondition(notices.notices == "\n... output truncated ...\nUse offset=101 to continue.")
        let empty = DSHFileReadOutput.parse(envelope(""))!
        precondition(empty.content.isEmpty && empty.notices == nil)

        for raw in ["1: # literal\n2: untouched", "<content>literal</content>",
                    envelope("# Unnumbered file"), envelope("1: One\nUnknown line\n2: Two"),
                    envelope("1: One\n3: Missing line"), envelope("1:no separator"),
                    envelope("１: fullwidth number"), envelope("1: literal").replacingOccurrences(of: "<type>file</type>", with: "<type>directory</type>"),
                    envelope("1: literal") + "\nUnexpected suffix",
                    "<path>/README.md</path>\n<type>file</type>\n<content>\n1: incomplete"] {
            precondition(DSHFileReadOutput.parse(raw) == nil, "Unknown or incomplete formats must fall back to untouched literal output")
        }
    }

    static func wireTests() throws {
        let open = DSHWire.open(streamID: "events", endpoint: "$events", arguments: [:])
        precondition(open.keys.sorted() == ["endpoint", "payload", "streamId", "type"])
        precondition(DSHWire.object(DSHWire.object(open["payload"])["args"]).isEmpty)
        precondition(DSHWire.archivedSessionIDs(in: ["type": "baseline",
            "value": ["archivedSessionIds": ["a", "b"], "pinnedSessionIds": ["p"]]]) == ["a", "b"])
        precondition(DSHWire.archivedSessionIDs(in: ["type": "replace", "value": ["archivedSessionIds": []]]) == [])
        precondition(DSHWire.archivedSessionIDs(in: ["type": "archived", "archivedSessionIds": ["c"]]) == ["c"])
        precondition(DSHWire.archivedSessionIDs(in: ["type": "pinned", "pinnedSessionIds": ["p"]]) == nil)
        let response = try DSHWire.data(["type": "server-response", "rpcId": "expected", "result": ["ok": true, "value": ["accepted": true]]])
        let accepted = try DSHWire.response(response, requestID: "expected")
        precondition(DSHWire.object(accepted)["accepted"] as? Bool == true)
        try expectFailure { _ = try DSHWire.response(response, requestID: "other") }
        let failure = try DSHWire.data(["type": "server-response", "rpcId": "expected", "result": ["ok": false,
            "error": ["code": "session/writer-held", "message": "Busy"]]])
        try expectFailure { _ = try DSHWire.response(failure, requestID: "expected") }
    }

    @MainActor
    static func httpTests() async throws {
        let address = URL(string: "http://100.100.100.100:3080")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DSHFixtureProtocol.self]
        var calls: [String] = []
        var savedCookie: String?
        var createRequests: [[String: Any]] = []
        DSHFixtureProtocol.respond = { request in
            calls.append(request.url!.path)
            if request.url!.path == "/connect" {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                precondition(query.first { $0.name == "interactions" }?.value == "answer")
                precondition(query.first { $0.name == "token" }?.value == "fixture-secret")
                return (302, ["Set-Cookie": "fixture=signed; Path=/; HttpOnly", "Location": "./api/remote.mux"], Data())
            }
            precondition(request.value(forHTTPHeaderField: "Cookie") == "fixture=signed")
            let bytes = try requestBody(request)
            let envelope = try DSHWire.decode(bytes)
            let method = envelope["method"] as! String
            let args = DSHWire.object(DSHWire.object(envelope["payload"])["args"])
            let result: Any
            switch method {
            case "session/canOpenWorkspacePath":
                precondition(args.isEmpty)
                result = true
            case "session/list":
                precondition(args.keys.sorted() == ["_request"])
                result = ["items": [
                    ["sessionId": "s", "updatedAt": 123000, "running": false, "blank": false,
                     "agentAvailable": true, "cwd": "/work/app", "projections": ["values": ["title": "Example"]]],
                    ["sessionId": "float", "updatedAt": 124000.0, "running": false, "cwd": "/tmp/float",
                     "projections": ["values": ["title": "Float"]]],
                    ["sessionId": "sub", "updatedAt": 125000, "origin": "subagent", "cwd": "/tmp/sub",
                     "projections": ["values": ["title": "Sub"]]],
                    ["sessionId": "bad", "running": false, "projections": ["values": ["title": "No date"]]]
                ]]
            case "session/create":
                createRequests.append(DSHWire.object(args["request"]))
                result = ["sessionId": "new-\(createRequests.count)"]
            case "agentPresets/list":
                precondition(args.isEmpty)
                result = ["presets": [
                    ["id": "standard", "order": 1, "isDefault": true],
                    ["id": "oneagents-acp-grok-build", "order": 2, "isDefault": false, "name": "ACP · Grok", "description": "grok"]
                ]]
            case "session/prompt":
                let prompt = DSHWire.object(args["request"])
                precondition(prompt["requestId"] as? String == "stable-request")
                precondition(prompt["mode"] as? String == "queue")
                precondition(DSHWire.text(prompt["content"]) == "Hello")
                throw URLError(.networkConnectionLost)
            case "session/cancel": result = ["accepted": true]
            default: preconditionFailure("Unexpected mutation \(method)")
            }
            return (200, [:], try DSHWire.data(["type": "server-response", "rpcId": envelope["rpcId"]!,
                                               "result": ["ok": true, "value": result]]))
        }
        let client = DSHClient(baseURL: address, token: "fixture-secret", cookieLoader: { _ in nil },
                               cookieSaver: { value, _ in savedCookie = value }, configuration: configuration)
        try await client.connect()
        precondition(savedCookie == "fixture=signed")
        let cached = DSHClient(baseURL: address, token: "", cookieLoader: { _ in savedCookie },
                               cookieSaver: { _, _ in preconditionFailure("Valid cookie must not reauthenticate") },
                               configuration: configuration)
        try await cached.connect()
        precondition(calls.last == "/api/session/canOpenWorkspacePath", "Cookie probes cannot scan conversation history")
        precondition(DSHWire.milliseconds(123000) == 123000 && DSHWire.milliseconds(123000.0) == 123000)
        precondition(DSHWire.milliseconds(true) == nil)
        let list = try await client.listSessions()
        precondition(list.map(\.id) == ["s", "float"])
        precondition(list[0].title == "Example" && list[0].cwd == "/work/app")
        precondition(list[0].updatedAt.timeIntervalSince1970 == 123)
        precondition(list[1].updatedAt.timeIntervalSince1970 == 124 && list[1].cwd == "/tmp/float")
        let created = try await client.createSession(cwd: "/project", agentPreset: "standard")
        precondition(created == "new-1")
        let defaults = try await client.createSession()
        precondition(defaults == "new-2")
        precondition(createRequests.count == 2)
        precondition(createRequests[0]["cwd"] as? String == "/project" && createRequests[0]["agentPreset"] as? String == "standard")
        precondition(createRequests[1]["cwd"] == nil && createRequests[1]["agentPreset"] == nil)
        let presets = try await client.listAgentPresets()
        precondition(presets.map(\.id) == ["standard", "oneagents-acp-grok-build"])
        precondition(presets[0].isDefault && presets[0].displayName == "standard" && presets[1].displayName == "ACP · Grok" && presets[1].isACP)
        do { try await client.send(text: "Hello", sessionID: "s", requestID: "stable-request"); preconditionFailure("Expected network failure") }
        catch is URLError {}
        precondition(calls.filter { $0 == "/api/session/prompt" }.count == 1, "Uncertain admission must never resubmit")
        try await client.cancel(sessionID: "s")
        let before = calls.count
        client.disconnect()
        precondition(calls.count == before, "Leaving a page cannot cancel the remote turn")
        do { try await client.respondToApproval(interactionID: "stale", allow: true); preconditionFailure("stale approval accepted") }
        catch DSHClientError.staleInteraction {}
    }

    static func requestBody(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { throw DSHClientError.invalidResponse }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? DSHClientError.invalidResponse }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    static func expectFailure(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        preconditionFailure("Expected a protocol rejection")
    }
}
