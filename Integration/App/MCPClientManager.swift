import Foundation

// MARK: - Server Descriptor (Decoupled from UIKit / MCPStore for Host Tests)

/// Lightweight, Sendable server configuration snapshot consumed by `MCPClientManager`.
public struct MCPServerDescriptor: Sendable, Equatable {
    public let id: String
    public let url: String?
    public let headers: [String: String]?
    public let hasOAuth: Bool
    public let isSTDIO: Bool
    public let enabled: Bool

    public var isHTTP: Bool {
        !(url?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && !isSTDIO
    }

    public init(
        id: String,
        url: String?,
        headers: [String: String]? = nil,
        hasOAuth: Bool = false,
        isSTDIO: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.url = url
        self.headers = headers
        self.hasOAuth = hasOAuth
        self.isSTDIO = isSTDIO
        self.enabled = enabled
    }
}

// MARK: - MCPClientManager

/// Actor managing per-server `MCPHTTPTransport` sessions and tool caches for pure-Swift MCP execution.
public actor MCPClientManager {
    public typealias ServerProvider = @Sendable (_ serverName: String) async -> MCPServerDescriptor?
    public typealias EnvProvider = @Sendable () async -> [String: String]
    public typealias TokenProvider = @Sendable (_ serverName: String, _ forceRefresh: Bool) async throws -> String?

    public static let shared = MCPClientManager()

    private struct CachedSession {
        let descriptor: MCPServerDescriptor
        let transport: MCPHTTPTransport
        var cachedTools: [MCPToolSchema]?
    }

    private let serverProvider: ServerProvider
    private let envProvider: EnvProvider
    private let tokenProvider: TokenProvider?
    private let urlSession: URLSession
    private let defaultTimeout: TimeInterval

    private var sessions: [String: CachedSession] = [:]

    /// Testable designated initializer with explicit dependency injection.
    public init(
        serverProvider: @escaping ServerProvider,
        envProvider: @escaping EnvProvider = { [:] },
        tokenProvider: TokenProvider? = nil,
        urlSession: URLSession = .shared,
        defaultTimeout: TimeInterval = 60
    ) {
        self.serverProvider = serverProvider
        self.envProvider = envProvider
        self.tokenProvider = tokenProvider
        self.urlSession = urlSession
        self.defaultTimeout = defaultTimeout
    }

    /// Default shared initializer: wired to `MCPStore`, `EnvVarStore`, and `MCPOAuthController`
    /// in app builds (`VOICE_AGENT_FUSION`), and safe no-op defaults in standalone host builds.
    private init() {
        #if VOICE_AGENT_FUSION
        self.serverProvider = { name in
            await MainActor.run {
                guard let config = MCPStore.shared.servers.first(where: { $0.id == name }) else {
                    return nil
                }
                return MCPServerDescriptor(
                    id: config.id,
                    url: config.url,
                    headers: config.headers,
                    hasOAuth: config.oauth != nil,
                    isSTDIO: config.isSTDIO,
                    enabled: config.enabled
                )
            }
        }
        self.envProvider = {
            let store = await MainActor.run { EnvVarStore.shared }
            return store.allAsDict()
        }
        self.tokenProvider = { serverName, forceRefresh in
            let oauth: MCPOAuthConfig? = await MainActor.run {
                MCPStore.shared.servers.first(where: { $0.id == serverName })?.oauth
            }
            guard let oauth else { return nil }
            return try await MCPOAuthController.validAccessToken(
                for: serverName,
                oauth: oauth,
                forceRefresh: forceRefresh
            )
        }
        #else
        self.serverProvider = { _ in nil }
        self.envProvider = { [:] }
        self.tokenProvider = nil
        #endif
        self.urlSession = .shared
        self.defaultTimeout = 60
    }

    // MARK: - Public API

    /// Lists tools exposed by `server`. When `refresh == true`, disconnects any existing session
    /// (sending `DELETE` for stateful Streamable HTTP), performs a fresh handshake, and updates the cache.
    public func listTools(
        server: String,
        refresh: Bool = false,
        timeout: TimeInterval? = nil
    ) async throws -> [MCPToolSchema] {
        let descriptor = try await requireHTTPServer(named: server)

        if refresh {
            await invalidate(server: server)
        } else if let existing = sessions[server],
                  existing.descriptor == descriptor,
                  let cached = existing.cachedTools {
            return cached
        }

        let transport = try await transportFor(descriptor: descriptor)
        let tools = try await transport.listTools(timeout: timeout ?? defaultTimeout)
        if var entry = sessions[server], entry.descriptor == descriptor {
            entry.cachedTools = tools
            sessions[server] = entry
        }
        return tools
    }

    /// Invokes a tool on `server` using its cached or newly initialized HTTP/SSE transport.
    public func callTool(
        server: String,
        tool: String,
        arguments: [String: MCPJSONValue] = [:],
        timeout: TimeInterval? = nil
    ) async throws -> MCPToolCallOutcome {
        let descriptor = try await requireHTTPServer(named: server)
        let transport = try await transportFor(descriptor: descriptor)
        return try await transport.callTool(
            name: tool,
            arguments: arguments,
            timeout: timeout ?? max(defaultTimeout, 120)
        )
    }

    /// Invalidates cached tools and gracefully tears down the active transport session for `server`.
    public func invalidate(server: String) async {
        guard let removed = sessions.removeValue(forKey: server) else { return }
        await removed.transport.disconnect()
    }

    /// Invalidates and disconnects all active MCP server sessions.
    public func invalidateAll() async {
        let all = sessions
        sessions.removeAll()
        for (_, entry) in all {
            await entry.transport.disconnect()
        }
    }

    // MARK: - Internals

    private func requireHTTPServer(named server: String) async throws -> MCPServerDescriptor {
        guard let descriptor = await serverProvider(server) else {
            throw MCPClientError.serverNotFound(server)
        }
        if descriptor.isSTDIO || !descriptor.isHTTP {
            throw MCPClientError.unsupportedTransport(
                "MCP server '\(server)' uses local STDIO transport, which is not supported on iOS. "
                + "Only HTTP/HTTPS MCP servers can run directly on this device; use a DSH desktop remote session for STDIO MCP servers."
            )
        }
        return descriptor
    }

    private func transportFor(descriptor: MCPServerDescriptor) async throws -> MCPHTTPTransport {
        if let existing = sessions[descriptor.id] {
            if existing.descriptor == descriptor {
                return existing.transport
            }
            // Config changed (URL / headers / OAuth): tear down stale session cleanly.
            sessions.removeValue(forKey: descriptor.id)
            await existing.transport.disconnect()
        }

        let serverName = descriptor.id
        let cfg = MCPHTTPTransportConfiguration(
            serverName: serverName,
            rawURL: descriptor.url ?? "",
            rawHeaders: descriptor.headers ?? [:],
            hasOAuth: descriptor.hasOAuth,
            defaultTimeout: defaultTimeout
        )

        let boundTokenProvider: MCPHTTPTransport.TokenProvider?
        if let tokenProvider, descriptor.hasOAuth {
            boundTokenProvider = { forceRefresh in
                try await tokenProvider(serverName, forceRefresh)
            }
        } else {
            boundTokenProvider = nil
        }

        let transport = MCPHTTPTransport(
            configuration: cfg,
            urlSession: urlSession,
            envProvider: envProvider,
            tokenProvider: boundTokenProvider
        )
        sessions[descriptor.id] = CachedSession(descriptor: descriptor, transport: transport, cachedTools: nil)
        return transport
    }
}
