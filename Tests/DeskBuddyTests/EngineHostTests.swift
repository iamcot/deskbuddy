import XCTest
@testable import DeskBuddy

final class EngineHostTests: XCTestCase {
    func testStreamAcceptsEmptyFinalFrameAfterText() throws {
        var parser = OllamaStream()
        let first = #"{"message":{"content":"Chào bạn"},"done":false}"#
        let last = #"{"message":{"content":""},"done":true}"#
        XCTAssertEqual(try parser.accept(first), "Chào bạn")
        XCTAssertFalse(parser.done)
        XCTAssertEqual(try parser.accept(last), "")
        XCTAssertTrue(parser.done)
        XCTAssertThrowsError(try parser.accept(first))
    }

    func testStreamRejectsBrokenOrIncompleteFrames() {
        for line in ["{", #"{"error":"missing"}"#,
                     #"{"message":{"content":"x"},"done":true,"done_reason":"length"}"#,
                     #"{"message":{"content":""},"done":true}"#] {
            var parser = OllamaStream()
            XCTAssertThrowsError(try parser.accept(line))
        }
    }

    @MainActor
    func testSerialTurnsAndCancellation() async throws {
        let host = OllamaHost { text, receive in
            await receive(text)
        }
        var starts: [String] = []
        var output = ""
        var ends: [UUID] = []
        host.onEvent = { event in
            switch event {
            case .began(_, let text): starts.append(text)
            case .text(_, let delta): output += delta
            case .ended(let id, _): ends.append(id)
            }
        }
        host.start()
        host.send("skip")
        host.send("A")
        host.send("B")
        XCTAssertEqual(host.queued, 2)
        host.cancel()
        let deadline = ContinuousClock.now + .seconds(2)
        while ends.count < 3 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(starts, ["skip", "A", "B"])
        XCTAssertEqual(output, "AB")
        XCTAssertEqual(Set(ends).count, 3)
        host.send("drop")
        host.send("pending")
        host.stop()
        XCTAssertEqual(host.queued, 0)
        XCTAssertEqual(ends.count, 4)
        XCTAssertFalse(starts.contains("pending"))
    }

    @MainActor
    func testLateTextFromCancelledTurnIsDiscarded() async throws {
        let host = OllamaHost { _, receive in
            await receive("first")
            try? await Task.sleep(for: .milliseconds(300))
            await receive("late")
        }
        var output = ""
        host.onEvent = { event in
            if case .text(_, let text) = event { output += text }
        }
        host.start()
        host.send("test")
        let deadline = ContinuousClock.now + .seconds(2)
        while output.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        host.cancel()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(output, "first")
    }

    @MainActor
    func testClaudeFramesAcrossWrites() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/cat")
        let host = ClaudeHost(process: p)
        var seen: [String] = []
        host.onEvent = { seen.append($0.type) }
        try host.start()
        defer { host.stop() }
        host.send(#"{"type":"assistant"}"#)
        host.send(#"{"type":"result"}"#)
        let deadline = ContinuousClock.now + .seconds(2)
        while seen.count < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(seen, ["assistant", "result"])
    }
}
