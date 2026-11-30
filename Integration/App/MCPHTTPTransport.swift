import Foundation

// MARK: - Transport Configuration

public struct MCPHTTPTransportConfiguration: Sendable, Equatable {
    public let serverName: String
    public let rawURL: String
    public let rawHeaders: [String: String]
    public let hasOAuth: Bool
    public let defaultTimeout: TimeInterval
    public let clientInfo: MCPClientInfo

    public init(
        serverName: String,
        rawURL: String,
        rawHeaders: [String: String] = [:],
        hasOAuth: Bool = false,
        defaultTimeout: TimeInterval = 60,
        clientInfo: MCPClientInfo = .default
    ) {
        self.serverName = serverName
        self.rawURL = rawURL
        self.rawHeaders = rawHeaders
        self.hasOAuth = hasOAuth
        self.defaultTimeout = max(1, min(defaultTimeout, 300))
        self.clientInfo = clientInfo
    }
}

// MARK: - SSE Frame Parser

/// Incremental parser for `text/event-stream` (Server-Sent Events) lines.
struct MCPSSEEvent: Equatable, Sendable {
    let event: String
    let data: String
}

struct MCPSSEParser: Sendable {
    private var currentEvent: String = ""
    private var dataLines: [String] = []

    /// Feeds one line (without trailing `\r`/`\n`). Returns a completed event when a blank line terminates a frame.
    mutating func feedLine(_ rawLine: String) -> MCPSSEEvent? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            return flush()
        }
        if line.hasPrefix(":") {
            // Comment / keep-alive heartbeat.
            return nil
        }
        if let colonIndex = line.firstIndex(of: ":") {
            let field = String(line[..<colonIndex])
            var valueStart = line.index(after: colonIndex)
            if valueStart < line.endIndex, line[valueStart] == " " {
                valueStart = line.index(after: valueStart)
            }
            let value = String(line[valueStart...])
            switch field {
            case "event":
                currentEvent = value
            case "data":
                dataLines.append(value)
            default:
                break
            }
        } else if line == "data" {
            dataLines.append("")
        }
        return nil
    }

    /// Flushes any buffered event (on blank line or EOF).
    mutating func flush() -> MCPSSEEvent? {
        guard !dataLines.isEmpty || !currentEvent.isEmpty else { return nil }
        let eventName = currentEvent.isEmpty ? "message" : currentEvent
        let payload = dataLines.joined(separator: "\n")
        currentEvent = ""
        dataLines.removeAll(keepingCapacity: true)
        guard !payload.isEmpty else { return nil }
        return MCPSSEEvent(event: eventName, data: payload)
    }
}

// MARK: - Pure-Swift MCP HTTP / Streamable HTTP (+ Legacy HTTP+SSE) Transport

/// Pure `URLSession` transport implementing:
/// 1. MCP Streamable HTTP (2025-03-26 / 2025-06-18): JSON-RPC over POST with `Mcp-Session-Id`,
///    supporting both `application/json` and streaming `text/event-stream` responses, plus `DELETE` teardown.
/// 2. Legacy HTTP+SSE MCP fallback: if POST returns 404/405/501 (or an SSE-only endpoint), opens a `GET`
///    `text/event-stream`, awaits `event: endpoint`, sends JSON-RPC POSTs there, and correlates replies by `id`.
/// 3. Resilience: strict http/https URL validation, `$$VARNAME` resolution, structured cancellation & timeout,
///    and single-retry OAuth Bearer refresh on HTTP 401.
public actor MCPHTTPTransport {
    public typealias EnvProvider = @Sendable () async -> [String: String]
    public typealias TokenProvider = @Sendable (_ forceRefresh: Bool) async throws -> String?

    private enum ActiveMode {
        case streamableHTTP
        case legacySSE
    }

    public let configuration: MCPHTTPTransportConfiguration

    private let urlSession: URLSession
    private let envProvider: EnvProvider
    private let tokenProvider: TokenProvider?

    private var mode: ActiveMode = .streamableHTTP
    private var sessionId: String?
    private var isInitialized: Bool = false
    private var capabilities: MCPServerCapabilities?
    private var nextRequestId: Int = 0

    // Legacy HTTP+SSE state
    private var legacyEndpointURL: URL?
    private var legacySSETask: Task<Void, Never>?
    private var legacyEndpointWaiter: CheckedContinuation<URL, Error>?
    private var legacyPendingResponses: [Int: CheckedContinuation<MCPJSONRPCResponse, Error>] = [:]
    private var legacyStreamFailure: Error?

    public init(
        configuration: MCPHTTPTransportConfiguration,
        urlSession: URLSession = .shared,
        envProvider: @escaping EnvProvider = { [:] },
        tokenProvider: TokenProvider? = nil
    ) {
        self.configuration = configuration
        self.urlSession = urlSession
        self.envProvider = envProvider
        self.tokenProvider = tokenProvider
    }

    deinit {
        legacySSETask?.cancel()
    }

    public func currentSessionId() -> String? {
        sessionId
    }

    public func serverCapabilities() -> MCPServerCapabilities? {
        capabilities
    }

    // MARK: - High-Level MCP Operations

    @discardableResult
    public func initialize(timeout: TimeInterval? = nil) async throws -> MCPServerCapabilities {
        let effectiveTimeout = clampTimeout(timeout)
        let params: MCPJSONValue = .object([
            "protocolVersion": .string("2025-06-18"),
            "capabilities": .object([:]),
            "clientInfo": .object([
                "name": .string(configuration.clientInfo.name),
                "version": .string(configuration.clientInfo.version),
            ]),
        ])

        let result: MCPJSONValue?
        if mode == .legacySSE {
            result = try await sendLegacyRequest(method: "initialize", params: params, timeout: effectiveTimeout)
        } else {
            do {
                result = try await sendStreamableRequest(
                    method: "initialize",
                    params: params,
                    timeout: effectiveTimeout,
                    allowLegacyFallback: true
                )
            } catch LegacyFallbackSignal.useLegacySSE {
                mode = .legacySSE
                result = try await sendLegacyRequest(method: "initialize", params: params, timeout: effectiveTimeout)
            }
        }

        // Send required `notifications/initialized` notification (best-effort, matching MCP spec + http.py).
        do {
            try await sendNotification(method: "notifications/initialized", params: nil, timeout: min(effectiveTimeout, 15))
        } catch {
            // Non-fatal: some servers omit handling notifications/initialized or return 204/202.
        }

        let caps = MCPServerCapabilities(from: result)
        self.capabilities = caps
        self.isInitialized = true
        return caps
    }

    public func listTools(timeout: TimeInterval? = nil) async throws -> [MCPToolSchema] {
        let effectiveTimeout = clampTimeout(timeout)
        return try await runWithSessionReconnect(timeout: effectiveTimeout) {
            var allTools: [MCPToolSchema] = []
            var cursor: String? = nil
            var pageCount = 0
            let maxPages = 20

            repeat {
                try Task.checkCancellation()
                pageCount += 1
                let params: MCPJSONValue? = cursor.map { .object(["cursor": .string($0)]) }
                let result = try await self.sendRequest(method: "tools/list", params: params, timeout: effectiveTimeout)
                let (tools, next) = MCPToolSchema.parseList(from: result)
                allTools.append(contentsOf: tools)
                if let next, !next.isEmpty, next != cursor, pageCount < maxPages {
                    cursor = next
                } else {
                    cursor = nil
                }
            } while cursor != nil

            return allTools
        }
    }

    public func callTool(
        name: String,
        arguments: [String: MCPJSONValue] = [:],
        timeout: TimeInterval? = nil
    ) async throws -> MCPToolCallOutcome {
        let effectiveTimeout = clampTimeout(timeout)
        let params: MCPJSONValue = .object([
            "name": .string(name),
            "arguments": .object(arguments),
        ])
        return try await runWithSessionReconnect(timeout: effectiveTimeout) {
            let result = try await self.sendRequest(method: "tools/call", params: params, timeout: effectiveTimeout)
            return MCPToolCallOutcome.parse(from: result)
        }
    }

    /// Gracefully terminates the active session (`DELETE` for stateful Streamable HTTP, stream cancel for Legacy SSE).
    public func disconnect() async {
        let activeSessionId = sessionId
        let activeMode = mode

        // Reset local state first so concurrent callers never reuse a closing session.
        sessionId = nil
        isInitialized = false
        capabilities = nil
        mode = .streamableHTTP
        teardownLegacySSE(with: MCPClientError.cancelled)

        if activeMode == .streamableHTTP, let sid = activeSessionId, !sid.isEmpty {
            await sendBestEffortSessionDelete(sessionId: sid)
        }
    }

    // MARK: - Session Reconnect Helper

    private func ensureInitialized(timeout: TimeInterval) async throws {
        if !isInitialized {
            _ = try await initialize(timeout: timeout)
        }
    }

    private func runWithSessionReconnect<T: Sendable>(
        timeout: TimeInterval,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await ensureInitialized(timeout: timeout)
        do {
            return try await operation()
        } catch let error as MCPClientError where error.isSessionStateError {
            // Drop stale session and re-handshake once.
            sessionId = nil
            isInitialized = false
            teardownLegacySSE(with: MCPClientError.cancelled)
            mode = .streamableHTTP
            _ = try await initialize(timeout: timeout)
            return try await operation()
        }
    }

    // MARK: - Unified Request / Notification Dispatch

    private func allocateRequestId() -> Int {
        nextRequestId += 1
        return nextRequestId
    }

    private func sendRequest(
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval
    ) async throws -> MCPJSONValue? {
        switch mode {
        case .streamableHTTP:
            return try await sendStreamableRequest(
                method: method,
                params: params,
                timeout: timeout,
                allowLegacyFallback: false
            )
        case .legacySSE:
            return try await sendLegacyRequest(method: method, params: params, timeout: timeout)
        }
    }

    private func sendNotification(
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval
    ) async throws {
        switch mode {
        case .streamableHTTP:
            try await sendStreamableNotification(method: method, params: params, timeout: timeout)
        case .legacySSE:
            try await sendLegacyNotification(method: method, params: params, timeout: timeout)
        }
    }

    // MARK: - URL & Headers Resolution

    private func resolveEndpointURL() async throws -> (url: URL, env: [String: String]) {
        let env = await envProvider()
        let expanded = MCPEnvPlaceholderResolver.resolve(configuration.rawURL, env: env)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: expanded),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            throw MCPClientError.invalidURL(expanded)
        }
        return (url, env)
    }

    private func buildRequest(
        url: URL,
        method: String,
        accept: String,
        contentType: String?,
        body: Data?,
        env: [String: String],
        sessionIdOverride: String? = nil,
        forceTokenRefresh: Bool = false,
        timeout: TimeInterval
    ) async throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body

        let resolvedHeaders = MCPEnvPlaceholderResolver.resolveHeaders(configuration.rawHeaders, env: env)
        let shouldStripAuth = configuration.hasOAuth || tokenProvider != nil
        for (key, value) in resolvedHeaders {
            let lower = key.lowercased()
            if lower == "accept" || lower == "content-type" || lower == "mcp-session-id" {
                continue
            }
            if shouldStripAuth && lower == "authorization" {
                continue
            }
            request.setValue(value, forHTTPHeaderField: key)
        }

        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        if let sid = sessionIdOverride ?? sessionId, !sid.isEmpty {
            request.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
        }

        if let tokenProvider {
            let token: String?
            do {
                token = try await tokenProvider(forceTokenRefresh)
            } catch let mcpErr as MCPClientError {
                throw mcpErr
            } catch {
                throw MCPClientError.authRequired(
                    server: configuration.serverName,
                    detail: error.localizedDescription
                )
            }
            if let token, !token.isEmpty {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            } else if configuration.hasOAuth {
                throw MCPClientError.authRequired(
                    server: configuration.serverName,
                    detail: "Server '\(configuration.serverName)' uses OAuth but has no stored access token"
                )
            }
        } else if configuration.hasOAuth {
            throw MCPClientError.authRequired(
                server: configuration.serverName,
                detail: "Server '\(configuration.serverName)' uses OAuth but no token provider is configured"
            )
        }

        return request
    }

    // MARK: - Streamable HTTP Implementation

    private enum LegacyFallbackSignal: Error {
        case useLegacySSE
    }

    private func sendStreamableRequest(
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval,
        allowLegacyFallback: Bool,
        oauthRetried: Bool = false
    ) async throws -> MCPJSONValue? {
        try Task.checkCancellation()
        let (url, env) = try await resolveEndpointURL()
        let requestId = allocateRequestId()
        let payload = MCPJSONRPCRequest(id: requestId, method: method, params: params)
        let body = try JSONEncoder().encode(payload)

        let request = try await buildRequest(
            url: url,
            method: "POST",
            accept: "application/json, text/event-stream",
            contentType: "application/json",
            body: body,
            env: env,
            forceTokenRefresh: oauthRetried,
            timeout: timeout
        )

        let response = try await executeWithTimeout(seconds: timeout) { [urlSession] in
            try await self.performStreamablePOST(
                urlSession: urlSession,
                request: request,
                expectedRequestId: requestId
            )
        }

        if let sid = response.sessionId, !sid.isEmpty {
            self.sessionId = sid
        }

        // Single-retry OAuth refresh on HTTP 401.
        if response.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil), !oauthRetried {
            return try await sendStreamableRequest(
                method: method,
                params: params,
                timeout: timeout,
                allowLegacyFallback: allowLegacyFallback,
                oauthRetried: true
            )
        }
        if response.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil) {
            throw MCPClientError.authRequired(
                server: configuration.serverName,
                detail: "HTTP 401 Unauthorized after token refresh"
            )
        }

        // Legacy HTTP+SSE fallback detection on initialize (404 / 405 / 501).
        if allowLegacyFallback && (response.statusCode == 404 || response.statusCode == 405 || response.statusCode == 501) {
            throw LegacyFallbackSignal.useLegacySSE
        }

        guard (200...299).contains(response.statusCode) else {
            throw MCPClientError.httpError(statusCode: response.statusCode, body: response.errorBody)
        }

        guard let rpc = response.rpcResponse else {
            throw MCPClientError.parseError("Empty response for JSON-RPC request '\(method)'")
        }
        if let err = rpc.error {
            throw MCPClientError.rpcError(
                code: err.code,
                message: err.message,
                data: err.data?.jsonString(prettyPrinted: false)
            )
        }
        return rpc.result
    }

    private func sendStreamableNotification(
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval,
        oauthRetried: Bool = false
    ) async throws {
        try Task.checkCancellation()
        let (url, env) = try await resolveEndpointURL()
        let payload = MCPJSONRPCNotification(method: method, params: params)
        let body = try JSONEncoder().encode(payload)

        let request = try await buildRequest(
            url: url,
            method: "POST",
            accept: "application/json, text/event-stream",
            contentType: "application/json",
            body: body,
            env: env,
            forceTokenRefresh: oauthRetried,
            timeout: timeout
        )

        let (data, rawResp) = try await executeWithTimeout(seconds: timeout) { [urlSession] in
            try await urlSession.data(for: request)
        }
        guard let http = rawResp as? HTTPURLResponse else {
            throw MCPClientError.transport("Non-HTTP response")
        }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            self.sessionId = sid
        }
        if http.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil), !oauthRetried {
            try await sendStreamableNotification(
                method: method,
                params: params,
                timeout: timeout,
                oauthRetried: true
            )
            return
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw MCPClientError.httpError(statusCode: http.statusCode, body: text)
        }
    }

    private func sendBestEffortSessionDelete(sessionId sid: String) async {
        do {
            let (url, env) = try await resolveEndpointURL()
            let request = try await buildRequest(
                url: url,
                method: "DELETE",
                accept: "application/json",
                contentType: nil,
                body: nil,
                env: env,
                sessionIdOverride: sid,
                forceTokenRefresh: false,
                timeout: 5
            )
            _ = try await executeWithTimeout(seconds: 5) { [urlSession] in
                try await urlSession.data(for: request)
            }
        } catch {
            // Session DELETE is best-effort per MCP Streamable HTTP spec.
        }
    }

    private struct StreamablePOSTOutcome: Sendable {
        let statusCode: Int
        let sessionId: String?
        let rpcResponse: MCPJSONRPCResponse?
        let errorBody: String
    }

    private nonisolated func performStreamablePOST(
        urlSession: URLSession,
        request: URLRequest,
        expectedRequestId: Int
    ) async throws -> StreamablePOSTOutcome {
        let (asyncBytes, rawResp) = try await urlSession.bytes(for: request)
        guard let http = rawResp as? HTTPURLResponse else {
            throw MCPClientError.transport("Non-HTTP response")
        }
        let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id")
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()

        if !(200...299).contains(http.statusCode) {
            let errData = try await collectData(from: asyncBytes, maxBytes: 16 * 1024)
            let errBody = String(data: errData, encoding: .utf8) ?? ""
            return StreamablePOSTOutcome(statusCode: http.statusCode, sessionId: sid, rpcResponse: nil, errorBody: errBody)
        }

        if contentType.contains("text/event-stream") {
            let rpc = try await readJSONRPCResponseFromSSE(bytes: asyncBytes, expectedRequestId: expectedRequestId)
            return StreamablePOSTOutcome(statusCode: http.statusCode, sessionId: sid, rpcResponse: rpc, errorBody: "")
        }

        let bodyData = try await collectData(from: asyncBytes, maxBytes: 16 * 1024 * 1024)
        guard !bodyData.isEmpty else {
            return StreamablePOSTOutcome(statusCode: http.statusCode, sessionId: sid, rpcResponse: nil, errorBody: "")
        }
        do {
            let rpc = try JSONDecoder().decode(MCPJSONRPCResponse.self, from: bodyData)
            return StreamablePOSTOutcome(statusCode: http.statusCode, sessionId: sid, rpcResponse: rpc, errorBody: "")
        } catch {
            let preview = String(data: bodyData.prefix(200), encoding: .utf8) ?? "<binary>"
            throw MCPClientError.parseError("Invalid JSON-RPC payload: \(error.localizedDescription) [\(preview)]")
        }
    }

    private nonisolated func readJSONRPCResponseFromSSE(
        bytes: URLSession.AsyncBytes,
        expectedRequestId: Int
    ) async throws -> MCPJSONRPCResponse {
        var parser = MCPSSEParser()
        var fallbackResponse: MCPJSONRPCResponse?
        let decoder = JSONDecoder()

        // NOTE: Do NOT use `bytes.lines` — Foundation's AsyncLineSequence skips empty lines,
        // which are the mandatory frame delimiters in text/event-stream (SSE).
        var lineBuffer: [UInt8] = []
        lineBuffer.reserveCapacity(256)

        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A { // '\n'
                if lineBuffer.last == 0x0D { // strip '\r' from CRLF
                    lineBuffer.removeLast()
                }
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                if let event = parser.feedLine(line) {
                    if let parsed = decodeRPCFromSSEPayload(event.data, decoder: decoder) {
                        if parsed.requestIDInt == expectedRequestId {
                            return parsed
                        }
                        fallbackResponse = parsed
                    }
                }
            } else {
                lineBuffer.append(byte)
            }
        }
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
            let trailing = String(decoding: lineBuffer, as: UTF8.self)
            if let event = parser.feedLine(trailing),
               let parsed = decodeRPCFromSSEPayload(event.data, decoder: decoder) {
                if parsed.requestIDInt == expectedRequestId {
                    return parsed
                }
                fallbackResponse = parsed
            }
        }
        if let finalEvent = parser.flush(),
           let parsed = decodeRPCFromSSEPayload(finalEvent.data, decoder: decoder) {
            if parsed.requestIDInt == expectedRequestId {
                return parsed
            }
            fallbackResponse = parsed
        }
        if let fallbackResponse {
            return fallbackResponse
        }
        throw MCPClientError.parseError("No JSON-RPC response payload found in SSE stream")
    }

    private nonisolated func decodeRPCFromSSEPayload(_ payload: String, decoder: JSONDecoder) -> MCPJSONRPCResponse? {
        guard let data = payload.data(using: .utf8) else { return nil }
        guard let rpc = try? decoder.decode(MCPJSONRPCResponse.self, from: data) else { return nil }
        // Ignore pure server notifications that carry neither result nor error nor id.
        if rpc.id == nil && rpc.result == nil && rpc.error == nil {
            return nil
        }
        return rpc
    }

    // MARK: - Legacy HTTP+SSE Implementation

    private func ensureLegacySSEConnected(timeout: TimeInterval) async throws -> URL {
        if let endpoint = legacyEndpointURL, legacySSETask != nil, legacyStreamFailure == nil {
            return endpoint
        }

        teardownLegacySSE(with: MCPClientError.cancelled)
        legacyStreamFailure = nil

        let (sseURL, env) = try await resolveEndpointURL()

        return try await executeWithTimeout(seconds: timeout) {
            try await self.openLegacySSEAndAwaitEndpoint(sseURL: sseURL, env: env, timeout: timeout)
        }
    }

    private func openLegacySSEAndAwaitEndpoint(
        sseURL: URL,
        env: [String: String],
        timeout: TimeInterval
    ) async throws -> URL {
        // Perform the initial handshake (supporting 401 refresh once) before spawning the background reader.
        let (streamBytes, baseURL) = try await openLegacySSEBytes(sseURL: sseURL, env: env, timeout: timeout, oauthRetried: false)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                self.legacyEndpointWaiter = cont
                self.legacySSETask = Task { [weak self] in
                    await self?.runLegacySSEReader(bytes: streamBytes, baseURL: baseURL)
                }
            }
        } onCancel: {
            Task { await self.cancelLegacyEndpointWaiter() }
        }
    }

    private func cancelLegacyEndpointWaiter() {
        if let waiter = legacyEndpointWaiter {
            legacyEndpointWaiter = nil
            waiter.resume(throwing: MCPClientError.cancelled)
        }
        teardownLegacySSE(with: MCPClientError.cancelled)
    }

    private func openLegacySSEBytes(
        sseURL: URL,
        env: [String: String],
        timeout: TimeInterval,
        oauthRetried: Bool
    ) async throws -> (URLSession.AsyncBytes, URL) {
        let request = try await buildRequest(
            url: sseURL,
            method: "GET",
            accept: "text/event-stream",
            contentType: nil,
            body: nil,
            env: env,
            forceTokenRefresh: oauthRetried,
            timeout: max(timeout, 300)
        )
        let (bytes, rawResp) = try await urlSession.bytes(for: request)
        guard let http = rawResp as? HTTPURLResponse else {
            throw MCPClientError.transport("Non-HTTP response on SSE endpoint")
        }
        if http.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil), !oauthRetried {
            return try await openLegacySSEBytes(sseURL: sseURL, env: env, timeout: timeout, oauthRetried: true)
        }
        if http.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil) {
            throw MCPClientError.authRequired(
                server: configuration.serverName,
                detail: "HTTP 401 Unauthorized on SSE stream"
            )
        }
        guard (200...299).contains(http.statusCode) else {
            let errData = try await collectData(from: bytes, maxBytes: 8 * 1024)
            let errText = String(data: errData, encoding: .utf8) ?? ""
            throw MCPClientError.httpError(statusCode: http.statusCode, body: errText)
        }
        return (bytes, http.url ?? sseURL)
    }

    private func runLegacySSEReader(bytes: URLSession.AsyncBytes, baseURL: URL) async {
        var parser = MCPSSEParser()
        let decoder = JSONDecoder()
        var lineBuffer: [UInt8] = []
        lineBuffer.reserveCapacity(256)
        do {
            for try await byte in bytes {
                if Task.isCancelled { break }
                if byte == 0x0A { // '\n'
                    if lineBuffer.last == 0x0D {
                        lineBuffer.removeLast()
                    }
                    let line = String(decoding: lineBuffer, as: UTF8.self)
                    lineBuffer.removeAll(keepingCapacity: true)
                    if let event = parser.feedLine(line) {
                        handleLegacySSEEvent(event, baseURL: baseURL, decoder: decoder)
                    }
                } else {
                    lineBuffer.append(byte)
                }
            }
            if !lineBuffer.isEmpty {
                if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
                let trailing = String(decoding: lineBuffer, as: UTF8.self)
                if let event = parser.feedLine(trailing) {
                    handleLegacySSEEvent(event, baseURL: baseURL, decoder: decoder)
                }
            }
            if let finalEvent = parser.flush() {
                handleLegacySSEEvent(finalEvent, baseURL: baseURL, decoder: decoder)
            }
            // Stream closed cleanly by server; fail any still-waiting callers.
            let closedErr = MCPClientError.transport("Legacy SSE stream closed unexpectedly")
            failLegacyWaiters(with: closedErr)
        } catch is CancellationError {
            failLegacyWaiters(with: MCPClientError.cancelled)
        } catch {
            let err = mapTransportError(error)
            failLegacyWaiters(with: err)
        }
    }

    private func handleLegacySSEEvent(_ event: MCPSSEEvent, baseURL: URL, decoder: JSONDecoder) {
        if event.event == "endpoint" {
            let rawEndpoint = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
            if let resolved = URL(string: rawEndpoint, relativeTo: baseURL)?.absoluteURL,
               let scheme = resolved.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               !(resolved.host ?? "").isEmpty {
                legacyEndpointURL = resolved
                if let waiter = legacyEndpointWaiter {
                    legacyEndpointWaiter = nil
                    waiter.resume(returning: resolved)
                }
            } else {
                let err = MCPClientError.invalidURL(rawEndpoint)
                if let waiter = legacyEndpointWaiter {
                    legacyEndpointWaiter = nil
                    waiter.resume(throwing: err)
                }
            }
            return
        }

        if let rpc = decodeRPCFromSSEPayload(event.data, decoder: decoder),
           let id = rpc.requestIDInt,
           let cont = legacyPendingResponses.removeValue(forKey: id) {
            cont.resume(returning: rpc)
        }
    }

    private func failLegacyWaiters(with error: Error) {
        legacyStreamFailure = error
        legacyEndpointURL = nil
        if let waiter = legacyEndpointWaiter {
            legacyEndpointWaiter = nil
            waiter.resume(throwing: error)
        }
        let pending = legacyPendingResponses
        legacyPendingResponses.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
    }

    private func teardownLegacySSE(with error: Error) {
        legacySSETask?.cancel()
        legacySSETask = nil
        failLegacyWaiters(with: error)
    }

    private func sendLegacyRequest(
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval,
        oauthRetried: Bool = false
    ) async throws -> MCPJSONValue? {
        try Task.checkCancellation()
        let endpointURL = try await ensureLegacySSEConnected(timeout: timeout)
        let env = await envProvider()
        let requestId = allocateRequestId()
        let payload = MCPJSONRPCRequest(id: requestId, method: method, params: params)
        let body = try JSONEncoder().encode(payload)

        let request = try await buildRequest(
            url: endpointURL,
            method: "POST",
            accept: "application/json, text/event-stream",
            contentType: "application/json",
            body: body,
            env: env,
            forceTokenRefresh: oauthRetried,
            timeout: timeout
        )

        let rpc: MCPJSONRPCResponse = try await executeWithTimeout(seconds: timeout) {
            try await self.performLegacyRequest(
                request: request,
                requestId: requestId,
                method: method,
                params: params,
                timeout: timeout,
                oauthRetried: oauthRetried
            )
        }

        if let err = rpc.error {
            throw MCPClientError.rpcError(
                code: err.code,
                message: err.message,
                data: err.data?.jsonString(prettyPrinted: false)
            )
        }
        return rpc.result
    }

    private func performLegacyRequest(
        request: URLRequest,
        requestId: Int,
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval,
        oauthRetried: Bool
    ) async throws -> MCPJSONRPCResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<MCPJSONRPCResponse, Error>) in
                self.registerLegacyPending(id: requestId, continuation: cont)
                Task {
                    await self.dispatchLegacyPOST(
                        request: request,
                        requestId: requestId,
                        method: method,
                        params: params,
                        timeout: timeout,
                        oauthRetried: oauthRetried
                    )
                }
            }
        } onCancel: {
            Task { await self.cancelLegacyPending(id: requestId) }
        }
    }

    private func registerLegacyPending(id: Int, continuation: CheckedContinuation<MCPJSONRPCResponse, Error>) {
        if let failure = legacyStreamFailure {
            continuation.resume(throwing: failure)
            return
        }
        legacyPendingResponses[id] = continuation
    }

    private func cancelLegacyPending(id: Int) {
        if let cont = legacyPendingResponses.removeValue(forKey: id) {
            cont.resume(throwing: MCPClientError.cancelled)
        }
    }

    private func dispatchLegacyPOST(
        request: URLRequest,
        requestId: Int,
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval,
        oauthRetried: Bool
    ) async {
        do {
            let (data, rawResp) = try await urlSession.data(for: request)
            guard let http = rawResp as? HTTPURLResponse else {
                if let cont = legacyPendingResponses.removeValue(forKey: requestId) {
                    cont.resume(throwing: MCPClientError.transport("Non-HTTP response on legacy POST"))
                }
                return
            }

            if http.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil), !oauthRetried {
                // Refresh token and retry POST once using the same requestId/continuation.
                do {
                    let endpointURL = try await ensureLegacySSEConnected(timeout: timeout)
                    let env = await envProvider()
                    let retryReq = try await buildRequest(
                        url: endpointURL,
                        method: "POST",
                        accept: "application/json, text/event-stream",
                        contentType: "application/json",
                        body: request.httpBody,
                        env: env,
                        forceTokenRefresh: true,
                        timeout: timeout
                    )
                    await dispatchLegacyPOST(
                        request: retryReq,
                        requestId: requestId,
                        method: method,
                        params: params,
                        timeout: timeout,
                        oauthRetried: true
                    )
                } catch {
                    if let cont = legacyPendingResponses.removeValue(forKey: requestId) {
                        cont.resume(throwing: error)
                    }
                }
                return
            }

            if http.statusCode == 401, (configuration.hasOAuth || tokenProvider != nil) {
                if let cont = legacyPendingResponses.removeValue(forKey: requestId) {
                    cont.resume(throwing: MCPClientError.authRequired(
                        server: configuration.serverName,
                        detail: "HTTP 401 Unauthorized after token refresh"
                    ))
                }
                return
            }

            guard (200...299).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? ""
                if let cont = legacyPendingResponses.removeValue(forKey: requestId) {
                    cont.resume(throwing: MCPClientError.httpError(statusCode: http.statusCode, body: text))
                }
                return
            }

            // If the server replied synchronously with a JSON-RPC payload on POST (instead of 202 + SSE),
            // deliver it directly; otherwise wait for the matching SSE event.
            if !data.isEmpty,
               let directRPC = try? JSONDecoder().decode(MCPJSONRPCResponse.self, from: data),
               (directRPC.requestIDInt == requestId || directRPC.result != nil || directRPC.error != nil),
               let cont = legacyPendingResponses.removeValue(forKey: requestId) {
                cont.resume(returning: directRPC)
            }
        } catch {
            if let cont = legacyPendingResponses.removeValue(forKey: requestId) {
                cont.resume(throwing: mapTransportError(error))
            }
        }
    }

    private func sendLegacyNotification(
        method: String,
        params: MCPJSONValue?,
        timeout: TimeInterval
    ) async throws {
        let endpointURL = try await ensureLegacySSEConnected(timeout: timeout)
        let env = await envProvider()
        let payload = MCPJSONRPCNotification(method: method, params: params)
        let body = try JSONEncoder().encode(payload)
        let request = try await buildRequest(
            url: endpointURL,
            method: "POST",
            accept: "application/json, text/event-stream",
            contentType: "application/json",
            body: body,
            env: env,
            timeout: timeout
        )
        _ = try await executeWithTimeout(seconds: timeout) { [urlSession] in
            try await urlSession.data(for: request)
        }
    }

    // MARK: - Timeout, Cancellation & Byte Helpers

    private func clampTimeout(_ timeout: TimeInterval?) -> TimeInterval {
        let raw = timeout ?? configuration.defaultTimeout
        return max(0.05, min(raw, 300))
    }

    private nonisolated func collectData(from bytes: URLSession.AsyncBytes, maxBytes: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count < maxBytes {
                data.append(byte)
            } else {
                break
            }
        }
        return data
    }

    private nonisolated func mapTransportError(_ error: Error) -> MCPClientError {
        if let mcpErr = error as? MCPClientError {
            return mcpErr
        }
        if error is CancellationError {
            return .cancelled
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorCancelled {
                return .cancelled
            }
            if nsError.code == NSURLErrorTimedOut {
                return .timeout(seconds: configuration.defaultTimeout)
            }
        }
        return .transport(error.localizedDescription)
    }

    private func executeWithTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        do {
            return try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask {
                    try await operation()
                }
                group.addTask {
                    let nanos = UInt64(max(1, seconds * 1_000_000_000))
                    try await Task.sleep(nanoseconds: nanos)
                    throw MCPClientError.timeout(seconds: seconds)
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else {
                    throw MCPClientError.cancelled
                }
                return first
            }
        } catch let signal as LegacyFallbackSignal {
            throw signal
        } catch {
            if Task.isCancelled {
                throw MCPClientError.cancelled
            }
            throw mapTransportError(error)
        }
    }
}
