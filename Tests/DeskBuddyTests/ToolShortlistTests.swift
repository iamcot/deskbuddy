import XCTest
@testable import DeskBuddy

final class ToolShortlistTests: XCTestCase {
    private func fixture() throws -> LocalCatalog {
        let names = ["read_teams_today"] + (1...9).map { "test_\($0)" }
        let tools = try MCPManager.catalog("deskbuddy") { _ in
            ["tools":names.map { ["name":$0, "inputSchema":["type":"object"]] as [String:Any] }]
        }
        var catalog = LocalCatalog()
        try catalog.add(MCPManager.bundled, tools: tools)
        return catalog
    }

    @MainActor
    func testRankingCacheAndValidation() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = try fixture()
        var count = 0
        for _ in 0..<2 {
            let selected = try await catalog.shortlist(intent: "teams", client: OllamaClient(), defaults: defaults) { _ in
                count += 1
                return Data(#"{"done":true,"message":{"content":"{\"ids\":[\"read_teams_today\",\"test_1\"]}"}}"#.utf8)
            }
            XCTAssertEqual(selected, ["read_teams_today","test_1"])
        }
        XCTAssertEqual(count, 1)
        for ids in [[], ["test_1","test_1"], ["missing"], Array(catalog.entries.keys.prefix(9))] {
            XCTAssertNil(LocalCatalog.resolve(ids, names: catalog.entries.keys.sorted()))
        }
    }

    @MainActor
    func testTextReplyDoesNotReplayEntireCatalog() async throws {
        let catalog = try fixture()
        let trace = LocalTurnTrace(model: "qwen3:30b-instruct", skills: [], historyCount: 18)
        trace.route("otherTool")
        var sizes = [Int]()
        let answer = try await catalog.run("test", history: [], client: OllamaClient(), guide: "",
            intent: "otherTool", trace: trace, shortlist: ["test_1"], infer: { payload in
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
                sizes.append((body["tools"] as? [Any])?.count ?? 0)
                return Data(#"{"done":true,"message":{"content":"OK"}}"#.utf8)
            }, execute: { _, _ in XCTFail(); return "" },
            record: { _ in XCTFail() }, done: {}, balances: { XCTFail(); return "" })
        XCTAssertEqual(answer, "OK")
        XCTAssertEqual(sizes, [1])
        XCTAssertTrue(trace.report.contains("otherTool"))
        XCTAssertFalse(trace.report.contains("Mở rộng"))
    }

    @MainActor
    func testExpansionBeforeExecution() async throws {
        let catalog = try fixture()
        var sizes = [Int]()
        var executed = [String]()
        let answer = try await catalog.run("test", history: [], client: OllamaClient(), guide: "",
            intent: "teams", trace: nil, shortlist: ["test_1"], infer: { payload in
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
                sizes.append((body["tools"] as? [Any])?.count ?? 0)
                switch sizes.count {
                case 1: return Data(#"{"done":true,"message":{"content":"REQUEST_FULL_CATALOG"}}"#.utf8)
                case 2: return Data(#"{"done":true,"message":{"tool_calls":[{"function":{"name":"read_teams_today","arguments":{}}}]}}"#.utf8)
                default: return Data(#"{"done":true,"message":{"content":"OK"}}"#.utf8)
                }
            }, execute: { entry, _ in executed.append(entry.alias); return "{}" },
            record: { _ in }, done: {}, balances: { XCTFail(); return "" })
        XCTAssertEqual(answer, "OK")
        XCTAssertEqual(executed, ["read_teams_today"])
        XCTAssertEqual(sizes, [1,10,10])
    }

    @MainActor
    func testSelectionBenchmark() async throws {
        guard let path = ProcessInfo.processInfo.environment["DESKBUDDY_BENCH_MCP"] else {
            throw XCTSkip("Set DESKBUDDY_BENCH_MCP to DeskBuddyMCP executable")
        }
        let bundled = MCPManager.Server(name: Extensions.reservedServer, executable: URL(fileURLWithPath: path),
                                        arguments: [], environment: [:])
        var servers = [bundled]
        if let myfin = try? MCPManager.configured("myfin") { servers.append(myfin) }
        var catalog = LocalCatalog()
        for server in servers {
            let tools = try await MCPManager.discover(server)
            try catalog.add(server, tools: tools)
            print(server.name, "tools/list", tools.count)
        }
        let client = try OllamaClient()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        enum Stop: Error { case measured }
        for (intent, question) in [("teams","ê xem chat hôm thứ 6 có gì cần quan tâm không"),
                                   ("market","thế thị trường tuần rồi cần để ý gì")] {
            if intent == "market" && servers.count < 2 { continue }
            let start = ContinuousClock.now
            let subset = try await catalog.shortlist(intent: intent, client: client, defaults: defaults)
            print(intent, "ranking", start.duration(to: .now), subset.count, "/", catalog.entries.count)
            print(intent, "shortlist", subset)
            let snapshot = "mcp__myfin__get_market_snapshot"
            let required = intent == "teams" ? "read_teams_today" : snapshot
            let accepted = intent == "teams" ? [required] : [snapshot, "mcp__myfin__get_signal_performance"]
            XCTAssertTrue(subset.contains(required), "Ranking omitted " + required)
            XCTAssertLessThan(subset.count, catalog.entries.count)
            for compact in [false,true,true,false] {
                do {
                    _ = try await catalog.run(question, history: [], client: client, guide: "", intent: intent,
                        trace: nil, shortlist: compact ? subset : nil, infer: { payload in
                            let started = ContinuousClock.now
                            let reply = try await client.agentResponse(payload)
                            let elapsed = started.duration(to: .now)
                            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String:Any])
                            let message = object["message"] as? [String:Any]
                            let calls = message?["tool_calls"] as? [[String:Any]]
                            let proposals = (calls ?? []).compactMap { ($0["function"] as? [String:Any])?["name"] as? String }
                            print(intent, compact ? "short" : "full", payload.count, "bytes", elapsed, proposals)
                            XCTAssertFalse(proposals.isEmpty)
                            XCTAssertEqual(proposals.count, calls?.count ?? 0)
                            XCTAssertEqual(proposals.count, Set(proposals).count)
                            XCTAssertTrue(Set(proposals).isSubset(of: Set(accepted)), "Unexpected source for " + intent)
                            if compact { XCTAssertTrue(Set(proposals).isSubset(of: Set(subset))) }
                            throw Stop.measured
                        }, execute: { _,_ in XCTFail(); return "" }, record: { _ in XCTFail() },
                        done: {}, balances: { XCTFail(); return "" })
                    XCTFail("Expected measurement")
                } catch Stop.measured {}
            }
        }
    }
}

extension ToolShortlistTests {
    /// Real Qwen, synthetic results only. Never start a server or read a portfolio.
    @MainActor
    func testMarketFollowup() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_BENCH_MCP"] != nil else {
            throw XCTSkip("Opt in with DESKBUDDY_BENCH_MCP")
        }
        let server = MCPManager.Server(name: "myfin", executable: URL(fileURLWithPath: "/dev/null"),
                                       arguments: [], environment: [:])
        var catalog = LocalCatalog()
        let tools = try MCPManager.catalog("myfin") { _ in
            let schema: [String:Any] = ["type":"object","properties":[String:String]()]
            return ["tools":[
                ["name":"get_market_snapshot","description":"Latest market breadth and index close","inputSchema":schema] as [String:Any],
                ["name":"get_signal_performance","description":"Performance of trading signals during the prior week","inputSchema":schema] as [String:Any]
            ]]
        }
        try catalog.add(server, tools: tools)
        var sources = Set<String>()
        _ = try await catalog.run("Tóm tắt thị trường và hiệu quả tín hiệu tuần trước.", history: [],
            client: OllamaClient(), guide: "", intent: "market", trace: nil, execute: { entry, _ in
                sources.insert(entry.id.name)
                return entry.id.name == "get_market_snapshot"
                    ? #"{"index":1234,"breadth":0.35,"period":"last session of previous week"}"#
                    : #"{"signal_return":0.02,"period":"previous week"}"#
            }, record: { _ in }, done: {}, balances: { XCTFail(); return "" })
        XCTAssertEqual(sources, Set(["get_market_snapshot","get_signal_performance"]))
    }
}

extension ToolShortlistTests {
    @MainActor
    func testBatchValidatesBeforeReadingAndKeepsBothResults() async throws {
        let server = MCPManager.Server(name: "myfin", executable: URL(fileURLWithPath: "/dev/null"),
                                       arguments: [], environment: [:])
        let names = ["get_market_snapshot", "get_signal_performance", "add_transaction"]
        let tools = try MCPManager.catalog("myfin") { _ in
            ["tools":names.map { ["name":$0, "inputSchema":["type":"object"]] as [String:Any] }]
        }
        var catalog = LocalCatalog()
        try catalog.add(server, tools: tools)
        for second in names {
            var executed = [String]()
            var sent = false
            do {
                let result = try await catalog.run("test", history: [], client: OllamaClient(), guide: "",
                    intent: "market", trace: nil, infer: { payload in
                        if !sent {
                            sent = true
                            let calls = [["function":["name":"mcp__myfin__get_market_snapshot","arguments":"{}"]],
                                         ["function":["name":"mcp__myfin__" + second,"arguments":"{}"]]]
                            return try JSONSerialization.data(withJSONObject: ["done":true,"message":["tool_calls":calls]] as [String:Any])
                        }
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
                        let messages = try XCTUnwrap(body["messages"] as? [[String:Any]])
                        XCTAssertEqual(messages.suffix(2).compactMap { $0["content"] as? String }, Array(names.prefix(2)))
                        return Data(#"{"done":true,"message":{"content":"OK"}}"#.utf8)
                    }, execute: { entry, _ in executed.append(entry.id.name); return entry.id.name },
                    record: { _ in }, done: {}, balances: { XCTFail(); return "" })
                XCTAssertEqual(second, names[1])
                XCTAssertEqual(executed, Array(names.prefix(2)))
                XCTAssertEqual(result, "OK")
            } catch LocalAgent.LoopFailure.repeated {
                XCTAssertEqual(second, names[0])
                XCTAssertTrue(executed.isEmpty)
            } catch LocalAgent.LoopFailure.mixedWrite {
                XCTAssertEqual(second, names[2])
                XCTAssertTrue(executed.isEmpty)
            }
        }
    }
}

extension ToolShortlistTests {
    @MainActor
    func testMarketRecoveryWithoutStaleAnswer() async throws {
        let server = MCPManager.Server(name: "myfin", executable: URL(fileURLWithPath: "/dev/null"),
                                       arguments: [], environment: [:])
        var catalog = LocalCatalog()
        let tools = try MCPManager.catalog("myfin") { _ in
            ["tools":["get_market_snapshot","add_transaction"].map {
                ["name":$0, "inputSchema":["type":"object"]] as [String:Any]
            }]
        }
        try catalog.add(server, tools: tools)
        for choice in ["get_market_snapshot", "add_transaction", "NONE"] {
            var executed = [String]()
            var count = 0
            let answer = try await catalog.run("Thị trường tuần trước thế nào?",
                history: [["role":"assistant","content":"STALE_ANSWER"]], client: OllamaClient(),
                guide: "", intent: "market", trace: nil, shortlist: ["mcp__myfin__get_market_snapshot"],
                infer: { payload in
                    count += 1
                    switch count {
                    case 1: return Data(#"{"done":true,"message":{"content":"unverified"}}"#.utf8)
                    case 2:
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
                        XCTAssertNotNil(body["format"])
                        XCTAssertNil(body["tools"])
                        let request = String(decoding: payload, as: UTF8.self)
                        XCTAssertFalse(request.contains("STALE_ANSWER"))
                        XCTAssertFalse(request.contains("add_transaction"))
                        let name = choice == "NONE" ? choice : "mcp__myfin__" + choice
                        let content = #"{"name":"\#(name)","arguments":{}}"#
                        return try JSONSerialization.data(withJSONObject: ["done":true,"message":["content":content]] as [String:Any])
                    default: return Data(#"{"done":true,"message":{"content":"OK"}}"#.utf8)
                    }
                }, execute: { entry, _ in executed.append(entry.id.name); return "{}" },
                record: { _ in }, done: {}, balances: { XCTFail(); return "" })
            if choice == "get_market_snapshot" {
                XCTAssertEqual(executed, [choice])
                XCTAssertEqual(answer, "OK")
                XCTAssertEqual(count, 3)
            } else {
                XCTAssertTrue(executed.isEmpty)
                XCTAssertEqual(count, 2)
                XCTAssertTrue(answer.contains("chưa chọn"))
            }
        }
    }
}

extension ToolShortlistTests {
    @MainActor
    func testMarketRecoveryLiveSelection() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"] == BrainSession.localAlias
        else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL for real local inference") }
        let server = MCPManager.Server(name: "myfin", executable: URL(fileURLWithPath: "/dev/null"),
                                       arguments: [], environment: [:])
        var catalog = LocalCatalog()
        let tools = try MCPManager.catalog("myfin") { _ in
            let schema: [String:Any] = ["type":"object","properties":[String:String]()]
            return ["tools":[
                ["name":"get_market_snapshot","description":"Index close, market trend and breadth","inputSchema":schema] as [String:Any],
                ["name":"get_symbol_analysis","description":"Individual stock analysis","inputSchema":schema] as [String:Any]
            ]]
        }
        try catalog.add(server, tools: tools)
        let client = try OllamaClient()
        var executed = [String]()
        var count = 0
        _ = try await catalog.run("Thị trường tuần trước thế nào?", history: [], client: client,
            guide: "", intent: "market", trace: nil, infer: { payload in
                count += 1
                if count == 2 { return try await client.agentResponse(payload) }
                return Data(#"{"done":true,"message":{"content":"text"}}"#.utf8)
            }, execute: { entry, _ in executed.append(entry.id.name); return "{}" },
            record: { _ in }, done: {}, balances: { XCTFail(); return "" })
        XCTAssertEqual(executed, ["get_market_snapshot"])
    }
}

extension ToolShortlistTests {
    @MainActor
    func testMeetingReviewFinishesAfterBothReads() async throws {
        let names = ["list_teams_calendar", "get_meeting_actions"]
        let tools = try MCPManager.catalog("deskbuddy") { _ in
            ["tools":names.map { ["name":$0, "inputSchema":["type":"object"]] as [String:Any] }]
        }
        var catalog = LocalCatalog()
        try catalog.add(MCPManager.bundled, tools: tools)
        var executed = [String]()
        let result = try await catalog.run("test", history: [], client: OllamaClient(), guide: "",
            intent: "meetingReview", trace: nil, infer: { _ in
                XCTAssertTrue(executed.isEmpty, "No second inference after both reads")
                let calls = names.map { ["function":["name":$0, "arguments":"{}"]] }
                return try JSONSerialization.data(withJSONObject: ["done":true,"message":["tool_calls":calls]] as [String:Any])
            }, execute: { entry, _ in
                executed.append(entry.id.name)
                if entry.id.name == "list_teams_calendar" {
                    return #"{"from":"2026-12-14","to":"2026-12-20","events":[{"date_iso":"2026-12-10","title":"Old","start":"14:30"},{"date_iso":"2026-12-15","title":"Real","start":"10:00"}]}"#
                }
                return #"[{"meeting_date":"2026-12-10","owner":"Lan","task":"Review","due_text":""}]"#
            }, record: { _ in }, done: {}, balances: { XCTFail(); return "" })
        XCTAssertFalse(result.contains("Old"))
        XCTAssertTrue(result.contains("2026-12-15 10:00 · Real"))
        XCTAssertTrue(result.contains("Lan · Review"))
        XCTAssertFalse(result.contains("hạn"))
        XCTAssertEqual(executed, names)
    }

    func testReviewWeeksAndMissingSources() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-13T07:00:00Z"))
        let weeks = MeetingReview.weeks(now, zone: try XCTUnwrap(TimeZone(identifier: "Asia/Ho_Chi_Minh")))
        XCTAssertTrue(weeks.contains("2026-12-14 to 2026-12-20"))
        XCTAssertTrue(weeks.contains("2026-12-07 to 2026-12-13"))
        var review = MeetingReview()
        review.add("get_saved_calendar", args: ["from":"2026-12-14","to":"2026-12-20"],
                   text: #"{"from":"2026-12-07","to":"2026-12-13","events":[]}"#)
        XCTAssertTrue(review.report.contains("Không xác minh"))
        XCTAssertTrue(review.report.contains("Chưa xác minh"))
    }
}
