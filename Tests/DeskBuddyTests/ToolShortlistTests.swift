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
                return Data(#"{"done":true,"message":{"content":"{\"ids\":[0,1]}"}}"#.utf8)
            }
            XCTAssertEqual(selected, ["read_teams_today","test_1"])
        }
        XCTAssertEqual(count, 1)
        for ids in [[], [1,1], [-1], [10], Array(0...8)] {
            XCTAssertNil(LocalCatalog.resolve(ids, names: catalog.entries.keys.sorted()))
        }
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
                            let fn = calls?.first?["function"] as? [String:Any]
                            print(intent, compact ? "short" : "full", payload.count, "bytes", elapsed,
                                  "proposal", fn?["name"] as? String ?? "text")
                            throw Stop.measured
                        }, execute: { _,_ in XCTFail(); return "" }, record: { _ in XCTFail() },
                        done: {}, balances: { XCTFail(); return "" })
                    XCTFail("Expected measurement")
                } catch Stop.measured {}
            }
        }
    }
}
