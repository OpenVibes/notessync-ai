import XCTest
@testable import NotesSyncCore

final class TimestampAndModelTests: XCTestCase {
    func testParseAndFormat() {
        let t = Timestamp.parse("2026-12-01T16:20:00.123Z")!
        XCTAssertEqual(t.iso, "2026-12-01T16:20:00.123Z")
        XCTAssertEqual(t.date.timeIntervalSince1970, 1_796_142_000.123, accuracy: 0.0005)
        XCTAssertEqual(Timestamp.parse("2026-12-01T16:20:00Z")!.iso, "2026-12-01T16:20:00.000Z")
        XCTAssertEqual(Timestamp.parse("2026-12-01T16:20:00.5Z")!.iso, "2026-12-01T16:20:00.500Z")
        XCTAssertEqual(Timestamp.parse("2026-12-01T16:20:00.123456Z")!.iso, "2026-12-01T16:20:00.123Z")
        XCTAssertEqual(Timestamp.parse("2026-12-01T17:20:00.000+01:00")!.iso, "2026-12-01T16:20:00.000Z")
        XCTAssertNil(Timestamp.parse("garbage"))
        XCTAssertNil(Timestamp.parse("2026-13-01T00:00:00Z"))
    }

    func testEpochAndLeapDays() {
        XCTAssertEqual(Timestamp(millis: 0).iso, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(Timestamp.parse("2024-02-29T23:59:59.999Z")!.iso, "2024-02-29T23:59:59.999Z")
        XCTAssertEqual(Timestamp.parse("1969-12-31T23:59:59.999Z")!.millis, -1)
        for ms in stride(from: Int64(-5_000_000_000_000), to: 9_000_000_000_000, by: 123_456_789_011) {
            let t = Timestamp(millis: ms)
            XCTAssertEqual(Timestamp.parse(t.iso), t)
        }
    }

    func testPageDecodesContractExample() throws {
        let json = """
        {"id":"4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d","parent_id":null,"title":"Project ideas","icon":"💡",
         "content":"# Ideas\\n\\n- [ ] Ship v1\\n","sort_order":1024.0,"is_favorite":false,
         "created_at":"2026-12-01T16:20:00.123Z","updated_at":"2026-12-01T16:25:12.004Z","deleted_at":null,
         "purged":false,"rev":3,"seq":118}
        """
        let p = try JSONCoders.decoder().decode(Page.self, from: Data(json.utf8))
        XCTAssertEqual(p.title, "Project ideas")
        XCTAssertEqual(p.icon, "💡")
        XCTAssertEqual(p.sortOrder, 1024)
        XCTAssertEqual(p.rev, 3)
        XCTAssertEqual(p.seq, 118)
        XCTAssertNil(p.parentId)
        XCTAssertEqual(p.updatedAt.iso, "2026-12-01T16:25:12.004Z")
        // encode -> snake_case with explicit nulls
        let out = String(decoding: try JSONCoders.encoder().encode(p), as: UTF8.self)
        XCTAssertTrue(out.contains("\"parent_id\":null"))
        XCTAssertTrue(out.contains("\"is_favorite\":false"))
        XCTAssertTrue(out.contains("\"created_at\":\"2026-12-01T16:20:00.123Z\""))
    }

    func testPushChangeEncoding() throws {
        var lp = LocalPage(page: Page(id: "a", title: "T"), baseRev: 3, dirty: true)
        lp.page.parentId = nil
        let s = String(decoding: try JSONCoders.encoder().encode(PushRequest(deviceId: "dev", changes: [PushChange(lp)])), as: UTF8.self)
        XCTAssertTrue(s.contains("\"device_id\":\"dev\""))
        XCTAssertTrue(s.contains("\"base_rev\":3"))
        XCTAssertTrue(s.contains("\"parent_id\":null"))
        XCTAssertTrue(s.contains("\"icon\":null"))
        XCTAssertTrue(s.contains("\"deleted_at\":null"))
        XCTAssertTrue(s.contains("\"purged\":false"))
        XCTAssertFalse(s.contains("\"rev\""), "rev/seq are server-only")
    }

    func testPushResponseDecoding() throws {
        let json = """
        {"results":[{"id":"a","status":"conflict","page":{"id":"a","title":"x","created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-01T00:00:01Z","rev":4,"seq":9},
          "conflict_copy":{"id":"b","title":"x (conflict copy)","created_at":"2026-12-01T00:00:00Z","rev":1,"seq":10},"error":null},
          {"id":"c","status":"rejected","page":null,"conflict_copy":null,"error":"cycle"}],"cursor":10}
        """
        let r = try JSONCoders.decoder().decode(PushResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.results[0].status, .conflict)
        XCTAssertEqual(r.results[0].conflictCopy?.id, "b")
        XCTAssertTrue(r.results[0].conflictCopy?.isConflictCopy ?? false)
        XCTAssertEqual(r.results[1].error, "cycle")
        XCTAssertEqual(r.cursor, 10)
    }

    func testSearchAndAskDecoding() throws {
        let s = try JSONCoders.decoder().decode(SearchResponse.self, from: Data("""
            {"results":[{"page_id":"P","title":"T","icon":null,"heading_path":["A","B"],"snippet":"x <mark>y</mark>","score":0.03,"chunk_id":"c"}],"mode":"keyword"}
            """.utf8))
        XCTAssertEqual(s.results[0].headingPath, ["A", "B"])
        XCTAssertEqual(s.results[0].pageId, "p")
        let a = try JSONCoders.decoder().decode(AskResponse.self, from: Data("""
            {"answer":"Yes [1]","sources":[{"page_id":"P","title":"T","heading_path":[],"snippet":"s"}],"model":"qwen2.5:7b"}
            """.utf8))
        XCTAssertEqual(a.sources.count, 1)
        XCTAssertEqual(a.model, "qwen2.5:7b")
    }

    func testClaudeCodeCommandArguments() {
        XCTAssertEqual(ClaudeCodeCommand.mcpURL("http://192.0.2.10:8800/"), "http://192.0.2.10:8800/mcp")
        XCTAssertEqual(ClaudeCodeCommand.addArguments(serverURL: "http://h:8800", token: "nsk_abc"),
                       ["mcp", "add", "--scope", "user", "--transport", "http", "notessync", "http://h:8800/mcp", "--header", "Authorization: Bearer nsk_abc"])
        XCTAssertEqual(ClaudeCodeCommand.removeArguments, ["mcp", "remove", "--scope", "user", "notessync"])
        XCTAssertEqual(ClaudeCodeCommand.getArguments, ["mcp", "get", "notessync"])
        XCTAssertFalse(ClaudeCodeCommand.displayCommand(serverURL: "http://h:8800").contains("nsk_"))
        XCTAssertEqual(ClaudeCodeCommand.redact("Added with Bearer nsk_abc ok", token: "nsk_abc"), "Added with Bearer <token> ok")
        XCTAssertEqual(ClaudeCodeCommand.redact("unchanged", token: ""), "unchanged")
    }

    func testSyncErrorTextShowsDetailOrCode() {
        XCTAssertEqual(SyncErrorText.display("cycle: parent_id creates a cycle"), "Parent_id creates a cycle")
        XCTAssertEqual(SyncErrorText.display("too_large: content exceeds 1 MB"), "Content exceeds 1 MB")
        XCTAssertEqual(SyncErrorText.display("not_found"), "Not found")
        XCTAssertEqual(SyncErrorText.display("some_future_code"), "Some future code")
        XCTAssertEqual(SyncErrorText.display("invalid_base_rev: base_rev 9 is ahead of server rev 3"), "Base_rev 9 is ahead of server rev 3")
        XCTAssertEqual(SyncErrorText.display(""), "The server rejected this change.")
    }

    func testNormalizeServerURL() {
        XCTAssertEqual(APIClient.normalizeServerURL("http://192.0.2.10:8800/")?.absoluteString, "http://192.0.2.10:8800")
        XCTAssertEqual(APIClient.normalizeServerURL("192.0.2.10")?.absoluteString, "http://192.0.2.10:8800")
        XCTAssertEqual(APIClient.normalizeServerURL(" my-server:9000 ")?.absoluteString, "http://my-server:9000")
        XCTAssertEqual(APIClient.normalizeServerURL("https://notes.example.com")?.absoluteString, "https://notes.example.com")
        XCTAssertEqual(APIClient.normalizeServerURL("http://h:8800/api/v1")?.absoluteString, "http://h:8800")
        XCTAssertNil(APIClient.normalizeServerURL(""))
        XCTAssertNil(APIClient.normalizeServerURL("ftp://x"))
    }

    func testSortOrderHelpers() {
        XCTAssertEqual(SortOrder.between(1, 3), 2)
        XCTAssertEqual(SortOrder.between(nil, 1024), 0)
        XCTAssertEqual(SortOrder.between(2048, nil), 3072)
        XCTAssertEqual(SortOrder.between(nil, nil), 1024)
    }
}
