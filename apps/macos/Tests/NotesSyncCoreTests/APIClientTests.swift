import XCTest
@testable import NotesSyncCore

/// URLProtocol stub: tests register a handler; requests never touch the network.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply { var status: Int; var body: String; var error: URLError? }
    typealias Handler = @Sendable (URLRequest, Data) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _handler: Handler?
    nonisolated(unsafe) private static var _log: [(String, String, Data)] = []

    static func install(_ h: @escaping Handler) {
        lock.withLock { _handler = h; _log = [] }
    }
    static var log: [(method: String, url: String, body: Data)] {
        lock.withLock { _log.map { (method: $0.0, url: $0.1, body: $0.2) } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        let handler = Self.lock.withLock { () -> Handler? in
            Self._log.append((request.httpMethod ?? "GET", request.url?.absoluteString ?? "", body))
            return Self._handler
        }
        guard let handler else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        let reply = handler(request, body)
        if let e = reply.error {
            client?.urlProtocol(self, didFailWithError: e)
            return
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class APIClientTests: XCTestCase {
    let base = URL(string: "http://server.test:8800")!

    func makeClient(_ tokens: TokenStore) -> APIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return APIClient(baseURL: base, tokens: tokens, session: URLSession(configuration: cfg))
    }

    static func authJSON(access: String, refresh: String) -> String {
        """
        {"user":{"id":"u1","username":"alice","created_at":"2026-12-01T16:20:00Z"},
         "access_token":"\(access)","refresh_token":"\(refresh)","expires_in":3600}
        """
    }

    func testLoginStoresTokensAndSendsSnakeCase() async throws {
        StubURLProtocol.install { req, body in
            XCTAssertEqual(req.url?.path, "/api/v1/auth/login")
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
            let obj = try? JSONSerialization.jsonObject(with: body) as? [String: String]
            XCTAssertEqual(obj?["username"], "alice")
            XCTAssertEqual(obj?["device_name"], "MacBook")
            return .init(status: 200, body: Self.authJSON(access: "A1", refresh: "R1"), error: nil)
        }
        let tokens = InMemoryTokenStore()
        let client = makeClient(tokens)
        let r = try await client.login(username: "alice", password: "pw-pw-pw-pw", deviceName: "MacBook")
        XCTAssertEqual(r.user.username, "alice")
        XCTAssertEqual(tokens.load(), AuthTokens(access: "A1", refresh: "R1"))
    }

    func testBearerHeaderAndTypedErrorBody() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "AAA", refresh: "RRR"))
        StubURLProtocol.install { req, _ in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer AAA")
            return .init(status: 503, body: #"{"error":{"code":"ai_unavailable","message":"Ollama is down."}}"#, error: nil)
        }
        let client = makeClient(tokens)
        do {
            _ = try await client.ask(question: "hi", pageId: nil)
            XCTFail("should throw")
        } catch let e as APIError {
            XCTAssertEqual(e, .server(status: 503, code: "ai_unavailable", message: "Ollama is down."))
            XCTAssertTrue(e.isAIUnavailable)
            XCTAssertEqual(e.errorDescription, "Ollama is down.")
        }
    }

    func testExpiredTokenIsRefreshedOnceAndRetried() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "old", refresh: "R1"))
        StubURLProtocol.install { req, body in
            let path = req.url?.path ?? ""
            if path == "/api/v1/auth/refresh" {
                XCTAssertEqual((try? JSONSerialization.jsonObject(with: body) as? [String: String])?["refresh_token"], "R1")
                return .init(status: 200, body: Self.authJSON(access: "new", refresh: "R2"), error: nil)
            }
            if req.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                return .init(status: 401, body: #"{"error":{"code":"token_expired","message":"expired"}}"#, error: nil)
            }
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer new")
            return .init(status: 200, body: #"{"pages":[],"cursor":7,"has_more":false}"#, error: nil)
        }
        let client = makeClient(tokens)
        let r = try await client.pull(since: 7, limit: 500)
        XCTAssertEqual(r.cursor, 7)
        XCTAssertEqual(tokens.load(), AuthTokens(access: "new", refresh: "R2"), "the rotated refresh token is saved")
        let log = StubURLProtocol.log
        XCTAssertEqual(log.map(\.url), [
            "http://server.test:8800/api/v1/sync/pull?since=7&limit=500",
            "http://server.test:8800/api/v1/auth/refresh",
            "http://server.test:8800/api/v1/sync/pull?since=7&limit=500",
        ])
    }

    func testConcurrentExpiredRequestsShareOneRefresh() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "old", refresh: "R1"))
        let refreshes = Box(0)
        StubURLProtocol.install { req, _ in
            if req.url?.path == "/api/v1/auth/refresh" {
                refreshes.value += 1
                Thread.sleep(forTimeInterval: 0.05)
                return .init(status: 200, body: Self.authJSON(access: "new", refresh: "R2"), error: nil)
            }
            if req.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                return .init(status: 401, body: #"{"error":{"code":"token_expired","message":"expired"}}"#, error: nil)
            }
            return .init(status: 200, body: #"{"user":{"id":"u1","username":"a"}}"#, error: nil)
        }
        let client = makeClient(tokens)
        async let a = client.me()
        async let b = client.me()
        async let c = client.me()
        _ = try await (a, b, c)
        XCTAssertEqual(refreshes.value, 1)
    }

    func testRefreshRejectedMeansLoginAgain() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "old", refresh: "R1"))
        let lost = Box(false)
        StubURLProtocol.install { req, _ in
            if req.url?.path == "/api/v1/auth/refresh" {
                return .init(status: 401, body: #"{"error":{"code":"unauthorized","message":"bad refresh"}}"#, error: nil)
            }
            return .init(status: 401, body: #"{"error":{"code":"token_expired","message":"expired"}}"#, error: nil)
        }
        let client = makeClient(tokens)
        await client.setSessionLostHandler { lost.value = true }
        do {
            _ = try await client.me()
            XCTFail("should throw")
        } catch let e as APIError {
            XCTAssertEqual(e, .sessionExpired)
            XCTAssertTrue(e.needsLogin)
        }
        XCTAssertNil(tokens.load())
        XCTAssertTrue(lost.value)
    }

    func testRefreshIsAttemptedOnlyOncePerRequest() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "old", refresh: "R1"))
        StubURLProtocol.install { req, _ in
            if req.url?.path == "/api/v1/auth/refresh" {
                return .init(status: 200, body: Self.authJSON(access: "still-bad", refresh: "R2"), error: nil)
            }
            return .init(status: 401, body: #"{"error":{"code":"token_expired","message":"expired"}}"#, error: nil)
        }
        let client = makeClient(tokens)
        do { _ = try await client.me(); XCTFail() } catch let e as APIError {
            XCTAssertEqual(e.code, "token_expired")
        }
        XCTAssertEqual(StubURLProtocol.log.count, 3)  // request, refresh, retry: no loop
    }

    func testLogoutSendsBearerAndRefreshTokenAndToleratesFailure() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "AAA", refresh: "RRR"))
        StubURLProtocol.install { req, body in
            XCTAssertEqual(req.url?.path, "/api/v1/auth/logout")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer AAA")
            XCTAssertEqual((try? JSONSerialization.jsonObject(with: body) as? [String: String])?["refresh_token"], "RRR")
            return .init(status: 204, body: "", error: nil)
        }
        let client = makeClient(tokens)
        await client.logout()
        XCTAssertNil(tokens.load())
        XCTAssertEqual(StubURLProtocol.log.count, 1)

        // A failing server must not matter.
        tokens.save(AuthTokens(access: "AAA", refresh: "RRR"))
        StubURLProtocol.install { _, _ in .init(status: 500, body: "boom", error: nil) }
        await client.logout()
        XCTAssertNil(tokens.load())
        tokens.save(AuthTokens(access: "AAA", refresh: "RRR"))
        StubURLProtocol.install { _, _ in .init(status: 0, body: "", error: URLError(.notConnectedToInternet)) }
        await client.logout()
        XCTAssertNil(tokens.load())
    }

    func testLogoutWithExpiredAccessTokenRefreshesFirst() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "old", refresh: "R1"))
        StubURLProtocol.install { req, body in
            let path = req.url?.path ?? ""
            if path == "/api/v1/auth/refresh" { return .init(status: 200, body: Self.authJSON(access: "new", refresh: "R2"), error: nil) }
            if req.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                return .init(status: 401, body: #"{"error":{"code":"token_expired","message":"expired"}}"#, error: nil)
            }
            XCTAssertEqual((try? JSONSerialization.jsonObject(with: body) as? [String: String])?["refresh_token"], "R2")
            return .init(status: 204, body: "", error: nil)
        }
        await makeClient(tokens).logout()
        XCTAssertEqual(StubURLProtocol.log.map(\.url.self).filter { $0.hasSuffix("auth/logout") }.count, 2)
        XCTAssertNil(tokens.load())
    }

    func testUnknownFieldsAreIgnored() throws {
        let h = try JSONCoders.decoder().decode(HealthResponse.self, from: Data(#"{"status":"ok","version":"0.1.0","db":true,"ollama":true,"index_pending":3,"future":{"a":1}}"#.utf8))
        XCTAssertEqual(h.status, "ok")
        let p = try JSONCoders.decoder().decode(PullResponse.self, from: Data(#"{"pages":[{"id":"A","created_at":"2026-12-01T00:00:00Z","brand_new_field":[1,2]}],"cursor":1,"has_more":false,"extra":true}"#.utf8))
        XCTAssertEqual(p.pages.first?.id, "a")
    }

    func testOfflineErrorsAreTyped() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "a", refresh: "r"))
        StubURLProtocol.install { _, _ in .init(status: 0, body: "", error: URLError(.notConnectedToInternet)) }
        let client = makeClient(tokens)
        do { _ = try await client.pull(since: 0, limit: 10); XCTFail() } catch let e as APIError {
            XCTAssertTrue(e.isOffline)
        }
    }

    func testNotLoggedInWithoutTokens() async throws {
        let client = makeClient(InMemoryTokenStore())
        do { _ = try await client.me(); XCTFail() } catch let e as APIError {
            XCTAssertEqual(e, .notLoggedIn)
        }
    }

    func testAIAndSearchRequests() async throws {
        let tokens = InMemoryTokenStore(AuthTokens(access: "a", refresh: "r"))
        StubURLProtocol.install { req, body in
            switch req.url?.path ?? "" {
            case "/api/v1/ai/ask":
                let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                XCTAssertEqual(o?["question"] as? String, "what?")
                XCTAssertEqual(o?["page_id"] as? String, "p1")
                return .init(status: 200, body: #"{"answer":"A [1]","sources":[{"page_id":"p1","title":"T","heading_path":["H"],"snippet":"s"}],"model":"m"}"#, error: nil)
            case "/api/v1/ai/transform":
                let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                XCTAssertEqual(o?["action"] as? String, "fix_grammar")
                XCTAssertEqual(o?["instruction"] as? String, nil)
                return .init(status: 200, body: #"{"result":"Fixed.","model":"m"}"#, error: nil)
            case "/api/v1/search":
                XCTAssertEqual(URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value, "a b&c")
                return .init(status: 200, body: #"{"results":[{"page_id":"p1","title":"T","snippet":"x"}],"mode":"keyword"}"#, error: nil)
            case "/api/v1/pages/p1/related":
                return .init(status: 200, body: #"{"results":[{"page_id":"p2","title":"R"}]}"#, error: nil)
            case "/api/v1/tokens":
                if req.httpMethod == "POST" {
                    return .init(status: 201, body: #"{"id":"t1","name":"Claude","token":"nsk_abc","created_at":"2026-12-01T16:20:00Z"}"#, error: nil)
                }
                return .init(status: 200, body: #"{"tokens":[{"id":"t1","name":"Claude","created_at":"2026-12-01T16:20:00Z","last_used_at":null}]}"#, error: nil)
            case "/api/v1/tokens/t1":
                return .init(status: 204, body: "", error: nil)
            default:
                return .init(status: 404, body: #"{"error":{"code":"not_found","message":"no"}}"#, error: nil)
            }
        }
        let c = makeClient(tokens)
        let ask = try await c.ask(question: "what?", pageId: "p1")
        XCTAssertEqual(ask.sources.first?.headingPath, ["H"])
        let transformed = try await c.transform(action: .fixGrammar, text: "teh")
        XCTAssertEqual(transformed.result, "Fixed.")
        let found = try await c.search("a b&c")
        XCTAssertEqual(found.results.first?.pageId, "p1")
        let related = try await c.related(pageId: "p1")
        XCTAssertEqual(related.first?.title, "R")
        let created = try await c.createToken(name: "Claude")
        XCTAssertEqual(created.token, "nsk_abc")
        let listed = try await c.listTokens()
        XCTAssertEqual(listed.count, 1)
        try await c.deleteToken(id: "t1")
    }
}
