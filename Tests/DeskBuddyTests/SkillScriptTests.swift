import XCTest
@testable import DeskBuddy

final class SkillScriptTests: XCTestCase {
    private func fixture() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try "printf '%s' \"$1\"".write(to: root.appendingPathComponent("scripts/echo.sh"),
                                      atomically: true, encoding: .utf8)
        return root.resolvingSymlinksInPath()
    }

    func testBoundScriptAndLiteralArguments() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let doc = root.appendingPathComponent("scripts/echo.sh")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.sh"), withDestinationURL: doc)
        XCTAssertEqual(SkillScript.names(in: root), ["scripts/echo.sh"])
        for bad in ["alias.sh", "../echo.sh", "/bin/bash", "scripts/../scripts/echo.sh"] {
            XCTAssertThrowsError(try SkillScript(root: root, arguments: ["script":bad, "args":[String]()]))
        }
        let value = "one argument ; $HOME"
        let plan = try SkillScript(root: root, arguments: ["script":"scripts/echo.sh", "args":[value]])
        let output = try await plan.run()
        XCTAssertTrue(output.contains(value))
        try "exit 0".write(to: doc, atomically: true, encoding: .utf8)
        do {
            _ = try await plan.run()
            XCTFail("Changed script launched")
        } catch SkillScript.Failure.changed {}
    }

    @MainActor
    func testPreviewAndDeclineDoNotRun() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var catalog = LocalCatalog()
        catalog.skillIndex = AgentSkills(cards: [
            .init(id:"local/demo", intent:.otherTool, description:"demo", guide:"demo", scriptRoot:root)
        ])
        var previews = 0, approvals = 0
        for preview in [true, false] {
            var inspect: (@MainActor ([(String, Data)]) -> Void)?
            if preview {
                inspect = { items in
                    XCTAssertEqual(items.map { $0.0 }, ["run_skill_script"])
                    previews += 1
                }
            }
            _ = try await catalog.run("demo", history:[], client:OllamaClient(), guide:"", intent:"local/demo",
                trace:nil, infer:{ payload in
                    XCTAssertTrue(String(decoding: payload, as: UTF8.self).contains("run_skill_script"))
                    return Data(#"{"done":true,"message":{"tool_calls":[{"function":{"name":"run_skill_script","arguments":{"script":"scripts/echo.sh","args":["demo"]}}}]}}"#.utf8)
                }, previewCalls:inspect, approveScript:{ _ in approvals += 1; return false },
                record:{ _ in XCTFail() }, done:{ XCTFail() }, balances:{ XCTFail(); return "" })
        }
        XCTAssertEqual(previews, 1)
        XCTAssertEqual(approvals, 1)
    }
}
