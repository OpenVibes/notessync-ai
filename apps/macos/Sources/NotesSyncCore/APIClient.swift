import Foundation

/// The two calls the sync engine needs (lets tests substitute a fake server).
public protocol SyncAPI: Sendable {
    func push(deviceId: String, changes: [PushChange]) async throws -> PushResponse
    func pull(since: Int, limit: Int) async throws -> PullResponse
}

/// REST client for CONTRACT §4-§6: async/await, snake_case JSON, one automatic token refresh.
public actor APIClient: SyncAPI {
    public private(set) var baseURL: URL
    private let tokens: TokenStore
    private let session: URLSession
    private var refreshTask: Task<Void, Error>?
    private var sessionLostHandler: (@Sendable () -> Void)?
    private let encoder = JSONCoders.encoder()
    private let decoder = JSONCoders.decoder()

    public init(baseURL: URL, tokens: TokenStore, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.tokens = tokens
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.waitsForConnectivity = false
            cfg.timeoutIntervalForRequest = 25
            self.session = URLSession(configuration: cfg)
        }
    }

    /// "192.0.2.10" -> http://192.0.2.10:8800; "http://host:8800/" -> http://host:8800;
    /// "https://notes.example.com" is kept as is. Returns nil when it cannot be a server URL.
    public static func normalizeServerURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let hadScheme = s.contains("://")
        if !hadScheme { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard var comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = comps.host, !host.isEmpty else { return nil }
        if !hadScheme, comps.port == nil { comps.port = 8800 }
        if comps.path == "/api/v1" || comps.path == "/api" { comps.path = "" }
        return comps.url
    }

    public func setBaseURL(_ url: URL) { baseURL = url }
    public func setSessionLostHandler(_ handler: (@Sendable () -> Void)?) { sessionLostHandler = handler }

    public var isLoggedIn: Bool { tokens.load() != nil }

    // MARK: Auth

    public func register(username: String, password: String, deviceName: String) async throws -> AuthResponse {
        try await authenticate("auth/register", username: username, password: password, deviceName: deviceName)
    }

    public func login(username: String, password: String, deviceName: String) async throws -> AuthResponse {
        try await authenticate("auth/login", username: username, password: password, deviceName: deviceName)
    }

    private struct Credentials: Encodable { var username: String; var password: String; var deviceName: String }
    private struct RefreshBody: Encodable { var refreshToken: String }

    private func authenticate(_ path: String, username: String, password: String, deviceName: String) async throws -> AuthResponse {
        let body = try encoder.encode(Credentials(username: username, password: password, deviceName: deviceName))
        let data = try await perform("POST", path, body: body, auth: false)
        let r = try decode(AuthResponse.self, data)
        tokens.save(AuthTokens(access: r.accessToken, refresh: r.refreshToken))
        return r
    }

    /// Needs the access token in the header and the refresh token in the body (CONTRACT §5.2 notes).
    /// Any failure counts as success: the caller wipes the local session either way.
    public func logout() async {
        defer { tokens.clear() }
        for attempt in 0..<2 {
            guard let t = tokens.load(), let body = try? encoder.encode(RefreshBody(refreshToken: t.refresh)) else { return }
            do {
                // No automatic refresh here: it would rotate the very refresh token this request carries.
                _ = try await perform("POST", "auth/logout", body: body, auth: true, timeout: 6, allowRefresh: false)
                return
            } catch let e as APIError where attempt == 0 && e.code == "token_expired" {
                try? await refreshTokens()  // then retry once with the new pair
            } catch {
                return
            }
        }
    }

    public func me() async throws -> User {
        struct R: Decodable { var user: User }
        return try await get("me", as: R.self).user
    }

    public func health(timeout: TimeInterval = 8) async throws -> HealthResponse {
        let data = try await perform("GET", "health", auth: false, timeout: timeout)
        return try decode(HealthResponse.self, data)
    }

    // MARK: Tokens (AI access)

    public func listTokens() async throws -> [APIToken] {
        struct R: Decodable { var tokens: [APIToken] }
        return try await get("tokens", as: R.self).tokens
    }

    public func createToken(name: String) async throws -> CreatedAPIToken {
        struct Body: Encodable { var name: String }
        let data = try await perform("POST", "tokens", body: try encoder.encode(Body(name: name)))
        return try decode(CreatedAPIToken.self, data)
    }

    public func deleteToken(id: String) async throws {
        _ = try await perform("DELETE", "tokens/\(id)")
    }

    // MARK: Sync

    public func push(deviceId: String, changes: [PushChange]) async throws -> PushResponse {
        let body = try encoder.encode(PushRequest(deviceId: deviceId, changes: changes))
        let data = try await perform("POST", "sync/push", body: body, timeout: 60)
        return try decode(PushResponse.self, data)
    }

    public func pull(since: Int, limit: Int = 500) async throws -> PullResponse {
        try await get("sync/pull", query: [URLQueryItem(name: "since", value: String(since)),
                                           URLQueryItem(name: "limit", value: String(limit))], as: PullResponse.self, timeout: 60)
    }

    // MARK: Search & AI

    public func search(_ q: String, mode: String = "hybrid", limit: Int = 20, includeTrash: Bool = false) async throws -> SearchResponse {
        try await get("search", query: [
            URLQueryItem(name: "q", value: q), URLQueryItem(name: "mode", value: mode),
            URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "include_trash", value: includeTrash ? "true" : "false"),
        ], as: SearchResponse.self, timeout: 12)
    }

    public func ask(question: String, pageId: String?, limit: Int = 8) async throws -> AskResponse {
        struct Body: Encodable { var question: String; var pageId: String?; var limit: Int
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(question, forKey: .question)
                try c.encode(pageId, forKey: .pageId)
                try c.encode(limit, forKey: .limit)
            }
            enum CodingKeys: String, CodingKey { case question, pageId, limit }
        }
        let data = try await perform("POST", "ai/ask", body: try encoder.encode(Body(question: question, pageId: pageId, limit: limit)), timeout: 240)
        return try decode(AskResponse.self, data)
    }

    public func transform(action: TransformAction, text: String, instruction: String? = nil, pageId: String? = nil) async throws -> TransformResponse {
        struct Body: Encodable {
            var action: String; var text: String; var instruction: String?; var pageId: String?
            enum CodingKeys: String, CodingKey { case action, text, instruction, pageId }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(action, forKey: .action)
                try c.encode(text, forKey: .text)
                try c.encodeIfPresent(instruction, forKey: .instruction)
                try c.encode(pageId, forKey: .pageId)
            }
        }
        let body = Body(action: action.rawValue, text: text, instruction: (instruction?.isEmpty ?? true) ? nil : instruction, pageId: pageId)
        let data = try await perform("POST", "ai/transform", body: try encoder.encode(body), timeout: 300)
        return try decode(TransformResponse.self, data)
    }

    public func related(pageId: String, limit: Int = 5) async throws -> [SearchResult] {
        struct R: Decodable { var results: [SearchResult] }
        return try await get("pages/\(pageId)/related", query: [URLQueryItem(name: "limit", value: String(limit))], as: R.self, timeout: 20).results
    }

    public func aiStatus() async throws -> AIStatus {
        try await get("ai/status", as: AIStatus.self, timeout: 10)
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type, timeout: TimeInterval = 25) async throws -> T {
        let data = try await perform("GET", path, query: query, timeout: timeout)
        return try decode(type, data)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try decoder.decode(type, from: data) } catch {
            let detail: String
            if let d = error as? DecodingError {
                switch d {
                case let .keyNotFound(k, _): detail = "missing \(k.stringValue)"
                case let .typeMismatch(_, c), let .valueNotFound(_, c), let .dataCorrupted(c): detail = c.codingPath.map(\.stringValue).joined(separator: ".")
                @unknown default: detail = "decoding"
                }
            } else { detail = "decoding" }
            throw APIError.badResponse(detail)
        }
    }

    private func makeRequest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, auth: Bool, timeout: TimeInterval) throws -> URLRequest {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw APIError.badURL }
        comps.path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = comps.path.isEmpty ? "" : "/" + comps.path
        comps.path = prefix + "/api/v1/" + path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError.badURL }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if auth {
            guard let t = tokens.load() else { throw APIError.notLoggedIn }
            req.setValue("Bearer \(t.access)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func perform(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, auth: Bool = true, timeout: TimeInterval = 25, allowRefresh: Bool = true) async throws -> Data {
        var refreshed = false
        while true {
            let req = try makeRequest(method, path, query: query, body: body, auth: auth, timeout: timeout)
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: req)
            } catch let e as URLError {
                if e.code == .cancelled { throw CancellationError() }
                throw APIError.offline(APIClient.describe(e))
            }
            guard let http = response as? HTTPURLResponse else { throw APIError.badResponse("not HTTP") }
            if (200..<300).contains(http.statusCode) { return data }
            let error = APIClient.errorFrom(status: http.statusCode, data: data)
            if auth, allowRefresh, !refreshed, http.statusCode == 401, error.code == "token_expired" || error.code == "unauthorized" {
                refreshed = true
                try await refreshTokens()
                continue
            }
            throw error
        }
    }

    private func refreshTokens() async throws {
        if let running = refreshTask {
            try await running.value
            return
        }
        let task = Task { try await self.doRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func doRefresh() async throws {
        guard let current = tokens.load() else { throw APIError.notLoggedIn }
        do {
            let body = try encoder.encode(RefreshBody(refreshToken: current.refresh))
            let data = try await perform("POST", "auth/refresh", body: body, auth: false, timeout: 15)
            let r = try decode(AuthResponse.self, data)
            // The refresh token rotates: persist the new one before anything else.
            tokens.save(AuthTokens(access: r.accessToken, refresh: r.refreshToken))
        } catch let e as APIError {
            if case let .server(status, _, _) = e, status == 401 || status == 403 {
                tokens.clear()
                sessionLostHandler?()
                throw APIError.sessionExpired
            }
            throw e
        }
    }

    static func errorFrom(status: Int, data: Data) -> APIError {
        if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
            return .server(status: status, code: body.error.code, message: body.error.message)
        }
        // FastAPI's own validation errors: {"detail": ...}
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let detail = obj["detail"] {
            let msg = (detail as? String) ?? "The request was not valid."
            return .server(status: status, code: status == 401 ? "unauthorized" : (status == 422 ? "invalid_request" : "http_\(status)"), message: msg)
        }
        let text = String(decoding: data.prefix(200), as: UTF8.self)
        return .server(status: status, code: "http_\(status)", message: text.isEmpty ? "HTTP \(status)" : text)
    }

    static func describe(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet: return "No internet connection."
        case .timedOut: return "The server did not answer in time."
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: return "Cannot reach the server."
        case .networkConnectionLost: return "The connection was lost."
        case .appTransportSecurityRequiresSecureConnection: return "Cleartext HTTP is blocked (App Transport Security)."
        default: return e.localizedDescription
        }
    }
}
