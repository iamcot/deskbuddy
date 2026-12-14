import XCTest
@testable import DeskBuddy

final class OllamaLifetimeTests: XCTestCase {
    func testDefaultsAndLocalPreloadTriggers() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(OllamaLifetime.current(defaults), .balanced)
        defaults.set("invalid", forKey: OllamaLifetime.key)
        XCTAssertEqual(OllamaLifetime.current(defaults), .balanced)
        for profile in OllamaLifetime.allCases {
            defaults.set(profile.rawValue, forKey: OllamaLifetime.key)
            XCTAssertEqual(OllamaLifetime.current(defaults), profile)
            for opening in [false, true] {
                XCTAssertNil(profile.warmTarget(mode: "sonnet", openingChat: opening))
                let warm = profile == .ready || (profile == .balanced && opening)
                for mode in [BrainSession.localAlias, ModelRouter.auto, ModelRouter.only] {
                    XCTAssertEqual(profile.warmTarget(mode: mode, openingChat: opening), warm ? BrainSession.localAlias : nil)
                }
                XCTAssertEqual(profile.warmTarget(mode: BrainSession.thinkingAlias, openingChat: opening),
                               warm ? BrainSession.thinkingAlias : nil)
            }
        }
    }

    func testRequestsUseTheSameIdleTime() throws {
        for (profile, duration) in [(OllamaLifetime.economy, "5m"), (.balanced, "15m"), (.ready, "30m")] {
            let client = try OllamaClient(lifetime: profile)
            let warm = try client.warmUpPayload()
            let chat = try XCTUnwrap(client.request("Hello").httpBody)
            let stream = try XCTUnwrap(client.request("Hello", streaming: true).httpBody)
            for payload in [warm, chat, stream] {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
                XCTAssertEqual(body["keep_alive"] as? String, duration)
                XCTAssertEqual((body["options"] as? [String:Any])?["num_ctx"] as? Int, 32768)
            }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: warm) as? [String:Any])
            XCTAssertEqual((body["messages"] as? [Any])?.count, 0)
        }
    }

    func testSkipOtherModelsAndRemoteEndpoints() throws {
        XCTAssertTrue(try OllamaClient.hasNoLoadedModels(Data(#"{"models":[]}"#.utf8)))
        XCTAssertFalse(try OllamaClient.hasNoLoadedModels(Data(#"{"models":[{"name":"coder"}]}"#.utf8)))
        XCTAssertThrowsError(try OllamaClient.hasNoLoadedModels(Data("{}".utf8)))
        let remote = try OllamaClient(endpoint: "https://example.org", allowRemote: true)
        XCTAssertThrowsError(try remote.warmUpPayload())
        let data = try XCTUnwrap(remote.request("Hello").httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
        XCTAssertNil(body["keep_alive"])
    }
}
