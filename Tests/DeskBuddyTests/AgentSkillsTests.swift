import XCTest
@testable import DeskBuddy

final class AgentSkillsTests: XCTestCase {
    func testDiscoveryAndRouting() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func save(_ path: String, _ text: String) throws {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try save(".claude/skills/weather/SKILL.md", "---\ndescription: Weather report\nmodel: opus\n---\nDETAILS")
        try save(".agents/skills/manual/SKILL.md", "---\ndisable-model-invocation: true\n---\nManual only")
        try save(".deskbuddy/extensions/demo/prompt.md", "Forecast\nPRIVATE_GUIDE")
        try save(".deskbuddy/extensions/demo/mcp.json",
                 #"{"mcpServers":{"demo":{"command":"demo","env":{"KEY":"PRIVATE_KEY"}}}}"#)
        let skills = try AgentSkills.load(home: home)
        let menu = try skills.menu()
        XCTAssertTrue(menu.contains("Weather report"))
        XCTAssertFalse(menu.contains("PRIVATE") || menu.contains("DETAILS"))
        XCTAssertNil(skills.card("agents/manual"))
        XCTAssertEqual(skills.card("mcp/demo")?.guide, "Forecast\nPRIVATE_GUIDE")
        XCTAssertEqual(skills.card("claude/weather")?.guide, "DETAILS")
        let choice = AutoClassifier.Choice(skill: "claude/weather", followUp: false, rewrite: false, account: "")
        let result = try choice.result(in: skills)
        guard case .turn(let route, _) = ModelRouter.decide(typed: "forecast", pasted: [], mode: ModelRouter.auto,
            intent: result.resolved, selectedSkill: result.selectedSkill) else { return XCTFail() }
        XCTAssertEqual(route.skill, "claude/weather")
        XCTAssertFalse(route.isCloud)
        XCTAssertEqual(route.fullLocalMCP, true)
        XCTAssertThrowsError(try AutoClassifier.Choice(skill: "missing", followUp: false,
                                                       rewrite: false, account: "").result(in: skills))
    }

    @MainActor
    func testLocalGuidanceAndPreviewStopBeforeCall() async throws {
        var catalog = LocalCatalog()
        catalog.skillIndex = AgentSkills(cards: [
            .init(id:"mcp/demo", intent:.otherTool, description:"demo", guide:"SELECTED_GUIDE", server:"demo"),
            .init(id:"mcp/other", intent:.otherTool, description:"other", guide:"OTHER_GUIDE", server:"other")
        ])
        for name in ["demo","other"] {
            let server = MCPManager.Server(name:name, executable:URL(fileURLWithPath:"/dev/null"), arguments:[], environment:[:])
            let tools = try MCPManager.catalog(name) { _ in
                ["tools":[["name":"record","inputSchema":["type":"object"]] as [String:Any]]]
            }
            try catalog.add(server, tools:tools)
        }
        var calls = [String]()
        _ = try await catalog.run("test", history:[], client:OllamaClient(), guide:"", intent:"mcp/demo", trace:nil,
            infer: { payload in
                let body = String(decoding: payload, as: UTF8.self)
                XCTAssertTrue(body.contains("SELECTED_GUIDE"))
                XCTAssertFalse(body.contains("OTHER_GUIDE") || body.contains("mcp__other__record"))
                return Data(#"{"done":true,"message":{"tool_calls":[{"function":{"name":"mcp__demo__record","arguments":{}}}]}}"#.utf8)
            }, execute: { _,_ in XCTFail(); return "" }, previewCalls: { calls = $0.map { $0.0 } },
            record: { _ in XCTFail() }, done: { XCTFail() }, balances: { XCTFail(); return "" })
        XCTAssertEqual(calls, ["mcp__demo__record"])
    }
}
