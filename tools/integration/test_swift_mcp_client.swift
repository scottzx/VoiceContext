import Foundation

func expect(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition {
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
        exit(1)
    }
}

func fetchInspect(port: Int) async throws -> [String: Any] {
    let url = URL(string: "http://127.0.0.1:\(port)/_inspect")!
    let (data, _) = try await URLSession.shared.data(from: url)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw MCPClientError.parseError("invalid inspect payload")
    }
    return obj
}

@main
struct SwiftMCPClientTestRunner {
    static func main() async {
        guard CommandLine.arguments.count >= 2, let port = Int(CommandLine.arguments[1]) else {
            fputs("Usage: test_swift_mcp_client <mock_port>\n", stderr)
            exit(2)
        }
        let baseURL = "http://127.0.0.1:\(port)"

        do {
            // MARK: Test 1 — Streamable HTTP JSON (initialize, Mcp-Session-Id, notifications/initialized, paginated tools/list, tools/call)
            print("Test 1: Streamable HTTP JSON...")
            let jsonDesc = MCPServerDescriptor(id: "json-srv", url: "\(baseURL)/mcp-json")
            let manager = MCPClientManager(
                serverProvider: { name in
                    switch name {
                    case "json-srv": return jsonDesc
                    case "stdio-srv": return MCPServerDescriptor(id: "stdio-srv", url: nil, isSTDIO: true)
                    case "bad-url": return MCPServerDescriptor(id: "bad-url", url: "file:///etc/passwd")
                    default: return nil
                    }
                }
            )
            let tools = try await manager.listTools(server: "json-srv")
            expect(tools.count == 2, "Expected 2 paginated tools, got \(tools.count)")
            expect(tools[0].name == "echo", "Expected first tool 'echo', got '\(tools[0].name)'")
            expect(tools[1].name == "rich_blocks", "Expected second tool 'rich_blocks'")

            // Second call without refresh should hit cache (no extra tools/list RPC).
            let cachedTools = try await manager.listTools(server: "json-srv", refresh: false)
            expect(cachedTools == tools, "Expected cached tools to match")

            let echoOutcome = try await manager.callTool(
                server: "json-srv",
                tool: "echo",
                arguments: ["text": .string("hello swift")]
            )
            expect(!echoOutcome.isError, "Expected echo tool call not to be an error")
            expect(echoOutcome.renderedText() == "echo:hello swift", "Unexpected echo output: \(echoOutcome.renderedText())")

            let richOutcome = try await manager.callTool(server: "json-srv", tool: "rich_blocks")
            expect(richOutcome.content.count == 3, "Expected 3 content blocks")
            let renderedRich = richOutcome.renderedText()
            expect(renderedRich.contains("hello-block"), "Missing text block")
            expect(renderedRich.contains("[image: image/png"), "Missing image block summary")
            expect(renderedRich.contains("doc-body") && renderedRich.contains("mem://doc/1"), "Missing resource block")

            let inspect1 = try await fetchInspect(port: port)
            expect((inspect1["json_init_count"] as? Int) == 1, "Expected 1 initialize call")
            expect((inspect1["json_initialized_notifications"] as? Int) == 1, "Expected 1 notifications/initialized")
            expect((inspect1["json_list_calls"] as? Int) == 1, "Expected cached tools/list (only 1 server hit)")

            // MARK: Test 2 — Streamable HTTP with text/event-stream SSE response payload
            print("Test 2: Streamable HTTP SSE reply...")
            let sseTransport = MCPHTTPTransport(
                configuration: MCPHTTPTransportConfiguration(
                    serverName: "sse-reply",
                    rawURL: "\(baseURL)/mcp-sse-reply"
                )
            )
            let sseCaps = try await sseTransport.initialize()
            expect(sseCaps.serverName == "mock-sse-reply", "Expected serverName mock-sse-reply")
            expect(await sseTransport.currentSessionId() == "sess-sse-1", "Expected Mcp-Session-Id sess-sse-1")
            let sseTools = try await sseTransport.listTools()
            expect(sseTools.map(\.name) == ["stream_add"], "Expected stream_add tool")
            let sumOutcome = try await sseTransport.callTool(
                name: "stream_add",
                arguments: ["a": .int(19), "b": .int(23)]
            )
            expect(sumOutcome.renderedText() == "42", "Expected 42, got \(sumOutcome.renderedText())")
            await sseTransport.disconnect()

            // MARK: Test 3 — Legacy HTTP+SSE fallback (405 on POST -> GET SSE event: endpoint -> POST -> SSE reply)
            print("Test 3: Legacy HTTP+SSE fallback...")
            let legacyTransport = MCPHTTPTransport(
                configuration: MCPHTTPTransportConfiguration(
                    serverName: "legacy-srv",
                    rawURL: "\(baseURL)/legacy-sse"
                )
            )
            let legacyCaps = try await legacyTransport.initialize()
            expect(legacyCaps.serverName == "mock-legacy-sse", "Expected mock-legacy-sse serverName")
            let legacyTools = try await legacyTransport.listTools()
            expect(legacyTools.map(\.name) == ["legacy_ping"], "Expected legacy_ping tool")
            let legacyCall = try await legacyTransport.callTool(
                name: "legacy_ping",
                arguments: ["msg": .string("via-sse")]
            )
            expect(legacyCall.renderedText() == "legacy:via-sse", "Expected legacy:via-sse, got \(legacyCall.renderedText())")
            await legacyTransport.disconnect()

            let inspect3 = try await fetchInspect(port: port)
            expect((inspect3["legacy_init_count"] as? Int) == 1, "Expected 1 legacy initialize")
            expect((inspect3["legacy_initialized_notifications"] as? Int) == 1, "Expected 1 legacy initialized notification")

            // MARK: Test 4 — $$VARNAME placeholder expansion (pure unit + over HTTP)
            print("Test 4: $$VARNAME placeholder expansion...")
            let envMap = [
                "URL_TOKEN": "tok_999",
                "HEADER_SECRET": "sec_abc",
                "CHAIN": "$$HEADER_SECRET",
            ]
            // Pure resolver invariants:
            expect(MCPEnvPlaceholderResolver.resolve("$$URL_TOKEN", env: envMap) == "tok_999", "Basic $$VAR failed")
            expect(MCPEnvPlaceholderResolver.resolve("$${URL_TOKEN}/v1", env: envMap) == "tok_999/v1", "Braced $${VAR} failed")
            expect(MCPEnvPlaceholderResolver.resolve("$$CHAIN", env: envMap) == "$$HEADER_SECRET", "Must not recursively double-expand")
            expect(MCPEnvPlaceholderResolver.resolve("price=$100&tag=$literal&end=$$", env: envMap) == "price=$100&tag=$literal&end=$$", "Literal $ must remain untouched")
            expect(MCPEnvPlaceholderResolver.resolve("x=$$UNKNOWN_VAR!", env: envMap) == "x=!", "Unknown $$VAR should expand to empty string")

            let envTransport = MCPHTTPTransport(
                configuration: MCPHTTPTransportConfiguration(
                    serverName: "env-srv",
                    rawURL: "\(baseURL)/mcp-env/$$URL_TOKEN?cost=$100&missing=$$MISSING",
                    rawHeaders: [
                        "X-Secret": "Bearer $$HEADER_SECRET",
                        "X-Literal": "$literal-value",
                        "X-Braced": "prefix-$${URL_TOKEN}",
                    ]
                ),
                envProvider: { envMap }
            )
            _ = try await envTransport.listTools()
            let inspect4 = try await fetchInspect(port: port)
            expect((inspect4["env_last_path"] as? String) == "/mcp-env/tok_999?cost=$100&missing=", "Unexpected expanded URL path: \(String(describing: inspect4["env_last_path"]))")
            let hdrs = (inspect4["env_last_headers"] as? [String: String]) ?? [:]
            expect(hdrs["x-secret"] == "Bearer sec_abc", "Unexpected X-Secret header: \(String(describing: hdrs["x-secret"]))")
            expect(hdrs["x-literal"] == "$literal-value", "Unexpected X-Literal header: \(String(describing: hdrs["x-literal"]))")
            expect(hdrs["x-braced"] == "prefix-tok_999", "Unexpected X-Braced header: \(String(describing: hdrs["x-braced"]))")

            // MARK: Test 5 — OAuth Bearer injection + HTTP 401 auto-refresh retry once
            print("Test 5: OAuth Bearer + 401 auto-refresh...")
            actor TokenState {
                var refreshCalls = 0
                func get(forceRefresh: Bool) -> String {
                    if forceRefresh {
                        refreshCalls += 1
                        return "fresh-token"
                    }
                    return refreshCalls > 0 ? "fresh-token" : "expired-token"
                }
            }
            let tokenState = TokenState()
            let oauthTransport = MCPHTTPTransport(
                configuration: MCPHTTPTransportConfiguration(
                    serverName: "oauth-srv",
                    rawURL: "\(baseURL)/mcp-oauth",
                    hasOAuth: true
                ),
                tokenProvider: { forceRefresh in
                    await tokenState.get(forceRefresh: forceRefresh)
                }
            )
            let oauthTools = try await oauthTransport.listTools()
            expect(oauthTools.map(\.name) == ["secret_tool"], "Expected secret_tool after 401 refresh")
            expect(await tokenState.refreshCalls == 1, "Expected exactly 1 forced OAuth token refresh")

            // Verify persistent 401 surfaces authRequired with deeplink (no infinite retry loop).
            actor AlwaysBadToken {
                var calls = 0
                func get(forceRefresh: Bool) -> String {
                    calls += 1
                    return forceRefresh ? "still-bad" : "initial-bad"
                }
            }
            let badToken = AlwaysBadToken()
            let failOAuthTransport = MCPHTTPTransport(
                configuration: MCPHTTPTransportConfiguration(
                    serverName: "oauth fail",
                    rawURL: "\(baseURL)/mcp-oauth-always-401",
                    hasOAuth: true
                ),
                tokenProvider: { forceRefresh in
                    await badToken.get(forceRefresh: forceRefresh)
                }
            )
            var gotAuthRequired = false
            do {
                _ = try await failOAuthTransport.initialize()
            } catch let err as MCPClientError {
                if case .authRequired = err {
                    gotAuthRequired = true
                    let desc = err.localizedDescription
                    expect(desc.contains("minis://settings/mcp-servers/oauth%20fail"), "Expected Authorize deeplink in error: \(desc)")
                }
            }
            expect(gotAuthRequired, "Expected MCPClientError.authRequired on persistent 401")
            expect(await badToken.calls == 2, "Expected initial attempt + 1 retry only (2 calls total)")

            // MARK: Test 6 — DELETE session on refresh/invalidate + timeout + cancellation + STDIO/URL rejection + helper tests
            print("Test 6: DELETE teardown, timeout, cancellation, STDIO rejection, helpers...")
            // Force refresh on json-srv must DELETE sess-json-1 and start sess-json-2.
            _ = try await manager.listTools(server: "json-srv", refresh: true)
            await manager.invalidate(server: "json-srv")
            let inspect6 = try await fetchInspect(port: port)
            let deleted = (inspect6["deleted_sessions"] as? [String]) ?? []
            expect(deleted.contains("sess-json-1"), "Expected DELETE for sess-json-1 on refresh, got \(deleted)")
            expect(deleted.contains("sess-json-2"), "Expected DELETE for sess-json-2 on invalidate, got \(deleted)")
            expect(deleted.contains("sess-sse-1"), "Expected DELETE for sess-sse-1 on disconnect, got \(deleted)")

            // Timeout test against /mcp-slow (sleeps 2.5s; timeout = 0.25s).
            let slowTransport = MCPHTTPTransport(
                configuration: MCPHTTPTransportConfiguration(
                    serverName: "slow-srv",
                    rawURL: "\(baseURL)/mcp-slow",
                    defaultTimeout: 0.25
                )
            )
            var gotTimeout = false
            do {
                _ = try await slowTransport.initialize(timeout: 0.25)
            } catch let err as MCPClientError {
                if case .timeout = err { gotTimeout = true }
            }
            expect(gotTimeout, "Expected MCPClientError.timeout for slow endpoint")

            // Structured Task cancellation test against /mcp-slow.
            let cancelTask = Task {
                try await slowTransport.initialize(timeout: 10)
            }
            try await Task.sleep(nanoseconds: 150_000_000)
            cancelTask.cancel()
            var gotCancelled = false
            do {
                _ = try await cancelTask.value
            } catch let err as MCPClientError {
                if case .cancelled = err { gotCancelled = true }
            } catch is CancellationError {
                gotCancelled = true
            }
            expect(gotCancelled, "Expected cancellation error when task is cancelled")

            // STDIO rejection in MCPClientManager.
            var gotSTDIOError = false
            do {
                _ = try await manager.listTools(server: "stdio-srv")
            } catch let err as MCPClientError {
                if case .unsupportedTransport(let detail) = err {
                    gotSTDIOError = detail.contains("DSH") && detail.contains("STDIO")
                }
            }
            expect(gotSTDIOError, "Expected unsupportedTransport mentioning STDIO & DSH")

            // Invalid URL scheme rejection.
            var gotInvalidURL = false
            do {
                _ = try await manager.listTools(server: "bad-url")
            } catch let err as MCPClientError {
                if case .invalidURL = err { gotInvalidURL = true }
            }
            expect(gotInvalidURL, "Expected invalidURL for file:// scheme")

            // Agent tool argument parsing helpers.
            expect((try MCPAgentToolHelpers.parseToolArguments(nil)).isEmpty, "nil args should parse to empty")
            expect((try MCPAgentToolHelpers.parseToolArguments("  ")).isEmpty, "blank string args should parse to empty")
            let parsedFromJSON = try MCPAgentToolHelpers.parseToolArguments(#"{"q":"swift","limit":5,"ok":true}"#)
            expect(parsedFromJSON["q"] == .string("swift") && parsedFromJSON["limit"] == .int(5) && parsedFromJSON["ok"] == .bool(true), "JSON object string parse failed")
            let parsedFromDict = try MCPAgentToolHelpers.parseToolArguments(["k": "v"])
            expect(parsedFromDict["k"] == .string("v"), "Dictionary args parse failed")
            var badArgsRejected = false
            do {
                _ = try MCPAgentToolHelpers.parseToolArguments("[1,2,3]")
            } catch {
                badArgsRejected = true
            }
            expect(badArgsRejected, "Non-object JSON array must be rejected")

            print("ALL 6 SWIFT MCP CLIENT INTEGRATION TESTS PASSED!")
        } catch {
            fputs("UNEXPECTED ERROR: \(error)\n", stderr)
            exit(1)
        }
    }
}
