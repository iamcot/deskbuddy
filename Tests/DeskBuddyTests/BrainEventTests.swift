import XCTest
@testable import DeskBuddy

/// Test decode BrainEvent từ các dòng stdout thật của `claude -p` (2.1.332),
/// quan sát trong lúc phát triển Phase 1.5.
final class BrainEventTests: XCTestCase {

    private func decode(_ s: String) -> BrainEvent? {
        try? JSONDecoder().decode(BrainEvent.self, from: s.data(using: .utf8)!)
    }

    func testDecodeInit() {
        let line = #"{"type":"system","subtype":"init","session_id":"abc","tools":["Read","SendMessage","ListAgents"],"messaging_socket_path":"/tmp/cc-socks/1.sock"}"#
        let ev = decode(line)
        XCTAssertEqual(ev?.type, "system")
        XCTAssertEqual(ev?.subtype, "init")
        XCTAssertEqual(ev?.sessionId, "abc")
        XCTAssertEqual(ev?.tools?.contains("SendMessage"), true)
        XCTAssertEqual(ev?.messagingSocketPath, "/tmp/cc-socks/1.sock")
    }

    func testDecodeAssistantText() {
        let line = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Xin chào"}]},"session_id":"abc"}"#
        let ev = decode(line)
        XCTAssertEqual(ev?.type, "assistant")
        XCTAssertEqual(ev?.message?.content.first?.type, "text")
        XCTAssertEqual(ev?.message?.content.first?.text, "Xin chào")
    }

    func testDecodeAssistantToolUse() {
        let line = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","tool_use_id":"t1","name":"SendMessage","input":{"to":"web-app","message":"chạy test"}}]}}"#
        let ev = decode(line)
        let block = ev?.message?.content.first
        XCTAssertEqual(block?.type, "tool_use")
        XCTAssertEqual(block?.name, "SendMessage")
        XCTAssertEqual(block?.input?.string("to"), "web-app")
    }

    func testDecodeToolResultStringContent() {
        let line = #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"loading schema","is_error":false}]}}"#
        let ev = decode(line)
        let block = ev?.message?.content.first
        XCTAssertEqual(block?.type, "tool_result")
        XCTAssertEqual(block?.toolUseId, "t1")
        XCTAssertEqual(block?.toolResultText, "loading schema")
        XCTAssertEqual(block?.isError, false)
    }

    func testDecodeToolResultArrayContent() {
        let line = #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t2","type":"tool_result","content":[{"type":"text","text":"dòng 1"},{"type":"text","text":"dòng 2"}]}]}}"#
        let ev = decode(line)
        XCTAssertEqual(ev?.message?.content.first?.toolResultText, "dòng 1\ndòng 2")
    }

    func testDecodeStreamDelta() {
        let line = #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#
        let ev = decode(line)
        XCTAssertEqual(ev?.type, "stream_event")
        XCTAssertEqual(ev?.event?.textDelta, "Hel")
    }

    func testDecodeResult() {
        let line = #"{"type":"result","subtype":"success","result":"Xong rồi","total_cost_usd":0.32,"num_turns":3}"#
        let ev = decode(line)
        XCTAssertEqual(ev?.type, "result")
        XCTAssertEqual(ev?.result, "Xong rồi")
        XCTAssertEqual(ev?.totalCostUsd, 0.32)
        XCTAssertEqual(ev?.numTurns, 3)
    }

    func testUnknownTypeDecodesWithoutCrash() {
        XCTAssertEqual(decode(#"{"type":"command_lifecycle"}"#)?.type, "command_lifecycle")
    }

    // MARK: - argSummary

    func testArgSummaryPrefersTo() {
        let input = try? JSONDecoder().decode(JSONValue.self, from: #"{"to":"api-server","message":"hi"}"#.data(using: .utf8)!)
        XCTAssertEqual(BrainSession.argSummary(name: "SendMessage", input: input), "api-server")
    }

    func testArgSummaryEmptyForNilInput() {
        XCTAssertEqual(BrainSession.argSummary(name: "ListAgents", input: nil), "")
    }

    // MARK: - detail (nội dung Write / diff Edit)

    private func json(_ s: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: s.data(using: .utf8)!)
    }

    func testWriteDetailIsCode() {
        let input = json(#"{"file_path":"a.swift","content":"let x = 1\nlet y = 2"}"#)
        guard case .code(let c)? = BrainSession.detail(name: "Write", input: input) else {
            return XCTFail("Write phải cho .code")
        }
        XCTAssertEqual(c, "let x = 1\nlet y = 2")
    }

    func testEditDetailIsDiff() {
        let input = json(#"{"file_path":"a.swift","old_string":"foo","new_string":"bar"}"#)
        guard case .diff(let d)? = BrainSession.detail(name: "Edit", input: input) else {
            return XCTFail("Edit phải cho .diff")
        }
        XCTAssertTrue(d.contains("-foo"))
        XCTAssertTrue(d.contains("+bar"))
    }

    func testOtherToolsHaveNoDetail() {
        let input = json(#"{"to":"web-app"}"#)
        XCTAssertNil(BrainSession.detail(name: "SendMessage", input: input))
        XCTAssertNil(BrainSession.detail(name: "Read", input: json(#"{"file_path":"x"}"#)))
    }
}
