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

extension SkillScriptTests {
    func testSharedToolsMustBeDocumentedAndInsideProject() throws {
        let fm = FileManager.default
        let root = try fixture()
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("skills/demo")
        let tools = root.appendingPathComponent("tools/demo")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        for name in ["main.py", "unused.py"] {
            try Data().write(to: tools.appendingPathComponent(name))
        }
        try fm.createSymbolicLink(at: tools.appendingPathComponent("alias.py"),
                                  withDestinationURL: tools.appendingPathComponent("unused.py"))
        let inventory = SkillScript.inventory(local: dir, source: dir, guide:
            "python3 ../../tools/demo/main.py --help\ntools/demo/alias.py tools/../scripts/echo.sh tools/missing.py")
        XCTAssertEqual(inventory.names, ["tools/demo/main.py"])
        XCTAssertEqual(inventory.roots["tools/demo/main.py"]?.path, root.path)
        XCTAssertEqual(Set(inventory.missing), ["tools/demo/alias.py", "tools/missing.py"])
        XCTAssertThrowsError(try SkillScript(inventory: inventory, arguments: ["script":"tools/demo/unused.py", "args":[String]()]))
    }
}

extension SkillScriptTests {
    @MainActor
    func testSmokeApprovalRejectsSubstitutionWithoutLeakingArguments() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = "scripts/echo.sh"
        let file = root.appendingPathComponent(script)
        let source = try String(contentsOf: file, encoding: .utf8)
        let exact = try SkillScript(root: root, arguments: ["script":script, "args":["DB42"]])
        XCTAssertTrue(AgentEvaluation.smokeIssues(exact, expected: file, source: source).isEmpty)
        XCTAssertEqual(AgentEvaluation.smokeIssues(exact, expected: root, source: "other"), ["path","content"])
        let bad = try SkillScript(root: root, arguments: ["script":script, "args":[script, "PRIVATE"]])
        XCTAssertEqual(AgentEvaluation.smokeIssues(bad, expected: file, source: source),
                       ["argv-count=2","script-in-args","missing-literal-code"])
    }
}

extension SkillScriptTests {
    func testGeneratedInputPreviewExecutionAndCleanup() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("scripts/echo.sh")
        let probe = #"""
        printf '%s' "$1" > inspected-path
        cat "$1"
        """#
        try probe.write(to: script, atomically: true, encoding: .utf8)
        let text = "<p>Đơn hàng $HOME</p>"
        let fields: [String:Any] = ["script":"scripts/echo.sh", "args":["@input"], "inputFormat":"html", "inputText":text]
        let plan = try SkillScript(root: root, arguments: fields)
        XCTAssertTrue(plan.preview.contains(text))
        XCTAssertTrue(plan.preview.contains("input.html"))
        let record = root.appendingPathComponent("inspected-path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
        let output = try await plan.run()
        XCTAssertTrue(output.contains(text))
        let path = try String(contentsOf: record, encoding: .utf8)
        XCTAssertTrue(path.hasSuffix("/input.html"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        for key in ["inputText","inputFormat","args"] {
            var bad = fields
            bad.removeValue(forKey: key)
            XCTAssertThrowsError(try SkillScript(root: root, arguments: bad))
        }
        for ext in ["../html", "sh", "/tmp/demo.html"] {
            var bad = fields
            bad["inputFormat"] = ext
            XCTAssertThrowsError(try SkillScript(root: root, arguments: bad))
        }
        var duplicate = fields
        duplicate["args"] = ["@input", "@input"]
        XCTAssertThrowsError(try SkillScript(root: root, arguments: duplicate))
    }
}

extension SkillScriptTests {
    @MainActor
    func testStringifiedScriptPreviewAndSafeDiagnostics() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var catalog = LocalCatalog()
        catalog.skillIndex = AgentSkills(cards: [
            .init(id:"local/demo", intent:.otherTool, description:"demo", guide:"demo", scriptRoot:root)
        ])
        var previews = 0
        let arguments = #"{"script":"scripts/echo.sh","args":["@input"],"inputText":"PRIVATE","inputFormat":"html"}"#
        _ = try await catalog.run("demo", history:[], client:OllamaClient(), guide:"", intent:"local/demo",
            trace:nil, infer:{ _ in
                let call = ["function":["name":"run_skill_script","arguments":arguments]]
                return try JSONSerialization.data(withJSONObject: ["done":true,"message":["tool_calls":[call]]] as [String:Any])
            }, previewCalls:{ items in
                previews += 1
                XCTAssertEqual(items.first?.0, SkillScript.tool)
            }, approveScript:{ _ in XCTFail(); return false }, record:{ _ in XCTFail() },
            done:{ XCTFail() }, balances:{ XCTFail(); return "" })
        XCTAssertEqual(previews, 1)
        XCTAssertThrowsError(try SkillScript.Input.parse(["inputText":"PRIVATE","inputFormat":"html"], args:[])) { error in
            let reason = AgentEvaluation.reason(error)
            XCTAssertTrue(reason.contains("@input"))
            XCTAssertFalse(reason.contains("PRIVATE"))
        }
        XCTAssertEqual(AgentEvaluation.reason(OllamaClient.Failure.truncated), "ollama.truncated")
        XCTAssertTrue(AgentEvaluation.reason(SkillScript.Failure.missingInterpreter("node")).contains("node"))
    }
}
