import XCTest
@testable import DeskBuddy

final class MyFinWriteTests: XCTestCase {
    func testReceipts() throws {
        let samples: [(MyFinWrite, [String:Any], String)] = [
            (.transaction, ["amount":"45k"], #"{"transaction":{"id":42,"kind":"expense","amount":45000}}"#),
            (.account, ["name":"Test"], #"{"id":3}"#),
            (.budget, ["category":"Ăn","amount":50000], #"{"budget":{"category":"Ăn","amount":50000,"month":"*"}}"#),
            (.statement, ["path":"test.csv"], #"{"dry_run":true,"new":2}"#),
            (.statement, ["path":"test.csv","dry_run":false], #"{"dry_run":false,"new":2,"import_id":1}"#),
            (.recategorize, ["transaction_id":2,"category":"Test"], #"{"transaction":{"id":2,"category":"Test"}}"#),
            (.deleteRule, ["rule_id":3], #"{"deleted":3}"#),
            (.purchase, ["bucket":"swing","symbol":"ABC","qty":2,"price":10000], #"{"bucket":"swing","id":1}"#),
            (.watchlist, ["action":"add","symbol":"abc"], #"{"action":"add","watchlist":[{"symbol":"ABC"}]}"#),
            (.watchlist, ["action":"remove","symbol":"ABC"], #"{"action":"remove","watchlist":[]}"#)
        ]
        for (tool, args, json) in samples {
            let proposal = try tool.prepare(args)
            var result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String:Any])
            result["ok"] = true
            let text = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
            XCTAssertFalse(try tool.receipt(text, for: proposal).isEmpty)
            for bad in ["{}", #"{"ok":true}"#, #"{"ok":false}"#, #"{"ok":1}"#] {
                XCTAssertThrowsError(try tool.receipt(bad, for: proposal))
            }
        }
    }

    func testDefaultsAndBadArguments() throws {
        XCTAssertTrue(try MyFinWrite.statement.prepare(["path":"test.csv"]).previewOnly)
        let proposal = try MyFinWrite.recategorize.prepare(["category":"Cafe","transaction_id":2])
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: proposal.payload) as? [String:Any])
        XCTAssertEqual(fields["apply_similar"] as? Bool, false)
        XCTAssertEqual(fields["remember"] as? Bool, false)
        XCTAssertThrowsError(try MyFinWrite.recategorize.receipt(
            #"{"ok":true,"transaction":{"id":2,"category":"Other"}}"#, for: proposal))
        for value in [true, 0, -5, 1.5, "1.5k"] as [Any] {
            XCTAssertThrowsError(try MyFinWrite.transaction.prepare(["amount":value]))
        }
        XCTAssertThrowsError(try MyFinWrite.statement.prepare(["path":"test","dry_run":0]))
        XCTAssertThrowsError(try MyFinWrite.transaction.prepare(["kind":"transfer","amount":1000]))
        XCTAssertThrowsError(try MyFinWrite.watchlist.prepare(["action":"list"]))
        XCTAssertNil(MyFinWrite.operation(MCPToolID(server:"other", name:"add_transaction")))
        if case .block = AutoClassifier.decision(.myfinWrite, typed:"test", pasted:[], files:false, override:"opus") {}
        else { XCTFail("Personal ledger should stay local") }
    }

    @MainActor
    func testOneShotApprovalAndLostReceipt() async throws {
        let server = MCPManager.Server(name:"myfin", executable:URL(fileURLWithPath:"/dev/null"), arguments:[], environment:[:])
        let names = MyFinWrite.allCases.map(\.rawValue) + ["finance_overview"]
        let tools = try MCPManager.catalog("myfin") { _ in
            ["tools":names.map { ["name":$0, "inputSchema":["type":"object"]] as [String:Any] }]
        }
        var catalog = LocalCatalog()
        try catalog.add(server, tools:tools)
        enum Scenario: CaseIterable { case approved, denied, timeout, mismatch, rejected, text }
        for scenario in Scenario.allCases {
            var calls = 0, inferences = 0, approvals = 0, completed = 0
            var approved: Data?
            do {
                let answer = try await catalog.run("test", history:[], client:OllamaClient(), guide:"",
                    intent:"myfinWrite", trace:nil, shortlist:["mcp__myfin__finance_overview"], infer:{ payload in
                        inferences += 1
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with:payload) as? [String:Any])
                        XCTAssertEqual((body["tools"] as? [Any])?.count, 8)
                        if scenario == .text { return Data(#"{"done":true,"message":{"content":"success"}}"#.utf8) }
                        return Data(#"{"done":true,"message":{"tool_calls":[{"function":{"name":"mcp__myfin__add_transaction","arguments":{"amount":"45k"}}}]}}"#.utf8)
                    }, execute:{ entry, data in
                        calls += 1
                        XCTAssertEqual(entry.id.name, "add_transaction")
                        XCTAssertEqual(approved, data)
                        if scenario == .timeout { throw MCPManager.Failure.timeout }
                        if scenario == .rejected { return #"{"ok":false}"# }
                        if scenario == .mismatch { return #"{"ok":true,"transaction":{"id":42,"amount":45,"kind":"expense"}}"# }
                        return #"{"ok":true,"transaction":{"id":42,"amount":45000,"kind":"expense","note":"private"}}"#
                    }, approveWrite:{ proposal in
                        approvals += 1
                        approved = proposal.payload
                        return scenario != .denied
                    }, record:{ _ in }, done:{ completed += 1 }, balances:{ XCTFail(); return "" })
                XCTAssertTrue([Scenario.approved, .denied, .text].contains(scenario))
                XCTAssertEqual(answer.contains("#42"), scenario == .approved)
                XCTAssertFalse(answer.contains("private") || answer.contains("success"))
            } catch MyFinWrite.Failure.uncertain {
                XCTAssertTrue(scenario == .timeout || scenario == .mismatch)
            } catch MyFinWrite.Failure.rejected { XCTAssertEqual(scenario, .rejected) }
            XCTAssertEqual(inferences, 1)
            XCTAssertEqual(approvals, scenario == .text ? 0 : 1)
            XCTAssertEqual(calls, scenario == .denied || scenario == .text ? 0 : 1)
            XCTAssertEqual(completed, scenario == .approved ? 1 : 0)
        }
    }

    func testLiveClassificationOnly() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"] == BrainSession.localAlias
        else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL to the local classifier") }
        for text in ["Ghi giúp mình khoản chi cà phê 45k bằng tiền mặt.", "Thêm FPT vào watchlist MyFin."] {
            let intent = try await AutoClassifier.classify(text)
            XCTAssertEqual(intent, .myfinWrite, text)
        }
    }
}
