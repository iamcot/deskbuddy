import XCTest
@testable import DeskBuddy

final class FollowUpTests: XCTestCase {
    private func pair(_ question: String, _ answer: String, skill: String = "general",
                      scope: ModelRoute.ContextScope = .fresh) -> [ChatMessage] {
        let route = ModelRoute(model: "local", provider: "Ollama", skill: skill, reason: "", contextScope: scope)
        var q = ChatMessage(role: .user, text: question)
        var a = ChatMessage(role: .assistant, text: answer)
        q.route = route
        a.route = route
        return [q, a]
    }

    func testTopicBoundaryAndClassifierPrivacy() throws {
        let messages = pair("old", "old answer") +
            pair("Lịch thứ hai?", "private", skill: LocalSkill.calendar.rawValue) +
            pair("Thứ ba?", "second", skill: LocalSkill.calendar.rawValue, scope: .followUp)
        let reference = try XCTUnwrap(LocalContext.reference(messages))
        XCTAssertEqual(reference.question, "Lịch thứ hai?\nThứ ba?")
        XCTAssertEqual(reference.topic, "calendar")
        let follow = LocalContext.history(messages, prompt: "Thứ tư?", scope: .followUp)
        XCTAssertEqual(follow.compactMap { $0["content"] }, ["Lịch thứ hai?", "private", "Thứ ba?", "second"])
        XCTAssertTrue(LocalContext.history(messages, prompt: "new", scope: .fresh).isEmpty)
        XCTAssertTrue(LocalContext.history(messages, prompt: "new", scope: .isolated).isEmpty)
    }

    func testNoCrossingFailedPrivateOrCloudTurns() {
        for index in 0..<4 {
            var last = pair("private", "sensitive", scope: .followUp)
            switch index {
            case 0: last[1].failed = true
            case 1: last[0].route?.contextScope = .isolated
            case 2: last[1].streaming = true
            default: last[0].route = ModelRoute(model: "opus", provider: "Claude CLI", skill: "research", reason: "")
            }
            let messages = pair("old", "answer") + last
            XCTAssertNil(LocalContext.reference(messages))
            XCTAssertTrue(LocalContext.history(messages, prompt: "?", scope: .followUp).isEmpty)
        }
    }

    func testBudgetAndPairCap() throws {
        let messages = (1...5).flatMap { pair("q\($0)", "a", scope: .followUp) }
        let recent = LocalContext.history(messages, prompt: "?", scope: .followUp)
        XCTAssertEqual(recent.count, 6)
        XCTAssertEqual(recent.first?["content"], "q3")
        let large = pair("Q", String(repeating: "ổ", count: 3000))
        let clipped = LocalContext.history(large, prompt: "?", budget: 512, scope: .followUp)
        let text = try XCTUnwrap(clipped.last?["content"])
        XCTAssertTrue(text.contains("Trích đoạn"))
        XCTAssertFalse(text.contains("�"))
        XCTAssertLessThanOrEqual(text.utf8.count + 130, 512)
    }

    func testLiveFollowUps() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"] == BrainSession.localAlias
        else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL") }
        let samples: [(String, String, String, AutoClassifier.Intent, Bool)] = [
            ("calendar", "Thứ hai có lịch họp nào?", "Còn thứ ba thì sao?", .calendar, true),
            ("tasks", "Liệt kê việc đang mở", "Thế còn những việc đã hoàn thành?", .tasks, true),
            ("teams", "Tóm tắt tin nhắn Teams hôm qua", "Viết lại ngắn hơn đi", .general, true),
            ("teams", "Tóm tắt tin nhắn Teams hôm qua", "Còn tin nhắn hôm nay?", .teams, true),
            ("calendar", "Lịch họp ngày mai?", "Giải thích cách hoạt động của cầu vồng", .general, false)
        ]
        for (topic, previous, text, intent, follow) in samples {
            let result = try await AutoClassifier.classifyTurn(text, previous: previous, priorTopic: topic)
            XCTAssertEqual(result.resolved, intent, text)
            XCTAssertEqual(result.followUp, follow, text)
        }
    }
}
