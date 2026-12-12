import XCTest
@testable import DeskBuddy

final class OllamaClientTests: XCTestCase {
    func testLocalRequest() throws {
        let request = try OllamaClient().request("Chào")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/chat")
        XCTAssertEqual(request.httpMethod, "POST")
        let data = try XCTUnwrap(request.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(body["model"] as? String, "qwen3:14b")
        XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["content"], "Chào")
        XCTAssertEqual((body["options"] as? [String: Any])?["num_ctx"] as? Int, 8192)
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
}
