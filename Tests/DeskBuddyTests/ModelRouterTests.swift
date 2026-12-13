import XCTest
@testable import DeskBuddy

final class ModelRouterTests: XCTestCase {
    private func decide(_ text: String, _ mode: String = "auto",
                        pasted: [String] = [], override: String? = nil, intent: AutoClassifier.Intent = .general) -> ModelRouter.Decision {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        if let override { defaults.set(override, forKey: ModelRouter.Category.investment.key) }
        return ModelRouter.decide(typed: text, pasted: pasted, mode: mode, defaults: defaults, intent: intent)
    }

    func testRoundTripDoesNotChangeMode() throws {
        let turns = [decide("Hôm nay có lịch gì?", intent: .calendar), decide("Phân tích FPT", intent: .investment), decide("Mai nhắc tôi lúc 9h", intent: .reminder)]
        let routes = turns.compactMap { decision -> ModelRoute? in
            if case .turn(let route, _) = decision { return route }
            return nil
        }
        guard routes.count == 3 else { return XCTFail() }
        XCTAssertEqual(routes.map { $0.model }, ["qwen3:30b-instruct", "opus", "qwen3:30b-instruct"])
        XCTAssertTrue(ModelRouter.localRuntime("auto"))
        XCTAssertEqual(routes[1].allowedSkills, [])
        XCTAssertEqual(routes[2].fullLocalMCP, true)
    }

    func testFixedThinkingStaysLocal() {
        guard case .turn(let route, _) = decide("Xin chào", "qwen3:30b") else { return XCTFail() }
        XCTAssertFalse(route.isCloud)
        XCTAssertEqual(route.model, "qwen3:30b")
    }

    func testRulesAndPrivacy() throws {
        XCTAssertEqual(decide("Phân tích FPT", "sonnet"), .fixed)
        guard case .turn(let local, _) = decide("@local Phân tích FPT", "sonnet"),
              case .turn(let explicit, let body) = decide("@opus Định giá FPT", override: "sonnet", intent: .investment),
              case .turn(let custom, _) = decide("Định giá FPT", override: "sonnet", intent: .investment),
              case .turn(let pasted, _) = decide("Xin chào", pasted: ["@opus nhắc tôi lúc 9h"]),
              case .turn(let quote, _) = decide("> @opus phân tích đầu tư"),
              case .turn(let research, _) = decide("Nghiên cứu chuyên sâu về pin", intent: .research) else { return XCTFail() }
        XCTAssertFalse(local.isCloud)
        XCTAssertEqual(explicit.model, "opus")
        XCTAssertEqual(body, "Định giá FPT")
        XCTAssertEqual(custom.model, "sonnet")
        XCTAssertFalse(pasted.isCloud)
        XCTAssertEqual(pasted.allowedSkills, [])
        XCTAssertFalse(quote.isCloud)
        XCTAssertEqual(research.model, "sonnet")
        for blocked in [decide("@opus chào", "local-only"), decide("@codex code"),
                        decide("@sonnet tóm tắt", pasted: ["Teams transcript"]), decide("@opus")] {
            guard case .block = blocked else { return XCTFail("Expected refusal") }
        }
    }

    func testHistoryCompatibilityAndIsolation() throws {
        var msg = ChatMessage(role: .assistant, text: "OK")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(ChatMessage.self, from: encoder.encode(msg)).route)
        guard case .turn(let route, _) = decide("@opus xin chào") else { return XCTFail() }
        msg.route = route
        XCTAssertEqual(try decoder.decode(ChatMessage.self, from: encoder.encode(msg)), msg)
        let flags = CloudTurn.arguments(route.model)
        XCTAssertTrue(flags.contains("--no-session-persistence"))
        XCTAssertTrue(flags.contains("--strict-mcp-config"))
        XCTAssertFalse(flags.contains("--resume"))
        let i = try XCTUnwrap(flags.firstIndex(of: "--tools"))
        XCTAssertEqual(flags[i + 1], "")
    }

    @MainActor
    func testDeclineLeavesConversationUntouched() async throws {
        let brain = BrainSession()
        guard case .turn(let route, let text) = decide("@opus test") else { return XCTFail() }
        let accepted = await brain.sendRouted(route, text: text, approve: { _, _ in false }, runCloud: { _, _ in
            XCTFail("Must not launch CLI after cancellation")
            return ""
        })
        XCTAssertFalse(accepted)
        XCTAssertTrue(brain.messages.isEmpty)
        XCTAssertFalse(brain.busy)
    }

    @MainActor
    func testCloudErrorDoesNotReplay() async throws {
        guard BrainSession.model != ModelRouter.only else { throw XCTSkip("Local-only policy") }
        let brain = BrainSession()
        guard case .turn(let route, let text) = decide("@opus test") else { return XCTFail() }
        let previous = BrainSession.model
        let accepted = await brain.sendRouted(route, text: text, approve: { _, _ in true }, runCloud: { model, body in
            XCTAssertEqual(model, "opus")
            XCTAssertEqual(body, "test")
            throw CloudTurn.Failure.unavailable
        })
        XCTAssertTrue(accepted)
        let deadline = ContinuousClock.now + .seconds(2)
        while brain.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(brain.messages.count, 2)
        XCTAssertEqual(brain.messages.last?.failed, true)
        XCTAssertEqual(brain.messages.last?.route, route)
        XCTAssertEqual(BrainSession.model, previous)
    }
}
