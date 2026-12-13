import XCTest
@testable import DeskBuddy

final class OllamaClientTests: XCTestCase {
    func testLocalRequest() throws {
        let request = try OllamaClient(lifetime: .ready).request("Chào")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/chat")
        XCTAssertEqual(request.httpMethod, "POST")
        let data = try XCTUnwrap(request.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(body["model"] as? String, "qwen3:30b-instruct")
        XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["content"], "Chào")
        XCTAssertNil(body["think"])
        XCTAssertEqual(body["keep_alive"] as? String, "30m")
        XCTAssertEqual((body["options"] as? [String: Any])?["num_ctx"] as? Int, 32768)
    }

    func testQwenInstructUsesNativePrompt() throws {
        for tag in ["qwen3:30b-instruct", "qwen3:30b-instruct-2507-q4_K_M"] {
            let client = try OllamaClient(model: tag)
            XCTAssertFalse(client.needsQwenFilter)
            let data = try XCTUnwrap(client.request("Chào", streaming: true).httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(body["think"])
            XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["content"], "Chào")
        }
        XCTAssertTrue(try OllamaClient(model: "qwen3:30b").needsQwenFilter)
    }

    func testEndpointPolicy() throws {
        for endpoint in ["http://localhost.example", "https://example.org", "http://localhost@host",
                         "file:///tmp/x", "http://localhost/path", "http://localhost?secret=x"] {
            XCTAssertThrowsError(try OllamaClient(endpoint: endpoint))
        }
        XCTAssertThrowsError(try OllamaClient(endpoint: "http://imac.local", allowRemote: true))
        let remote = try OllamaClient(endpoint: "https://imac.local:443", allowRemote: true)
        XCTAssertEqual(try remote.request("test").url?.host, "imac.local")
        XCTAssertThrowsError(try OllamaClient(context: 0))
        XCTAssertThrowsError(try OllamaClient(timeout: -1))
    }

    func testReply() throws {
        let json = #"{"message":{"content":"Xin chào"},"done":true,"eval_count":20,"eval_duration":2000000000}"#
        let reply = try OllamaClient.parse(Data(json.utf8), status: 200)
        XCTAssertEqual(reply.message.content, "Xin chào")
        XCTAssertEqual(reply.tokensPerSecond, 10)
    }

    func testFailures() {
        let cases: [(Int, String, OllamaClient.Failure)] = [
            (404, "", .notFound), (503, "", .http(503)), (302, "", .http(302)),
            (200, "{", .malformed),
            (200, #"{"message":{"content":" "},"done":true}"#, .malformed),
            (200, #"{"message":{"content":"x"},"done":false}"#, .truncated),
            (200, #"{"message":{"content":"x"},"done":true,"done_reason":"length"}"#, .truncated)
        ]
        for (status, json, expected) in cases {
            XCTAssertThrowsError(try OllamaClient.parse(Data(json.utf8), status: status)) {
                XCTAssertEqual($0 as? OllamaClient.Failure, expected)
            }
        }
    }

    func testQwenCompatibility() throws {
        XCTAssertEqual(try OllamaClient(model: "qwen3:30b").userPrompt("x"), "x\n/no_think")
        XCTAssertEqual(try OllamaClient(model: "other").userPrompt("x"), "x")
        XCTAssertEqual(try OllamaClient.finalAnswer("<think>x</think>\nLan"), "Lan")
        XCTAssertThrowsError(try OllamaClient.finalAnswer("<think>x"))
        let data = Data(#"{"message":{"content":"x</think>\nLan"},"done":true,"eval_count":40,"eval_duration":500000000,"load_duration":1000000000}"#.utf8)
        let result = try OllamaClient.parse(data, status: 200, filterQwen: true)
        XCTAssertEqual(result.message.content, "Lan")
        XCTAssertEqual(result.tokensPerSecond, 80)
        XCTAssertEqual(result.load_duration, 1e9)
    }

    func testQwenFrames() throws {
        var parser = OllamaStream(bufferPrefix: true)
        XCTAssertEqual(try parser.accept(#"{"message":{"content":"x</thi"},"done":false}"#), "")
        XCTAssertEqual(try parser.accept(#"{"message":{"content":"nk>Lan"},"done":false}"#), "Lan")
        XCTAssertEqual(try parser.accept(#"{"message":{"content":" gửi"},"done":true}"#), " gửi")
        var plain = OllamaStream(bufferPrefix: true)
        XCTAssertEqual(try plain.accept(#"{"message":{"content":"Thứ Sáu"},"done":false}"#), "")
        XCTAssertEqual(try plain.accept(#"{"message":{"content":""},"done":true}"#), "Thứ Sáu")
    }
}
