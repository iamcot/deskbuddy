import Foundation

/// Uses the application router. Stop at the first validated proposal, before approval or execution.
@MainActor
enum AgentEvaluation {
    struct Sample: Decodable {
        let id: String
        let prompt: String
        let skills: [String]
        let provider: String?
        let model: String?
        let tool: String?
        let arguments: [String:String]?
    }

    static func run(_ arguments: [String]) async throws -> Int32 {
        if arguments.contains("--list-skills") {
            let index = try await AgentSkills.discover()
            for card in index.cards { print(card.id) }
            return 0
        }
        guard let path = arguments.first else { return 2 }
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard !samples.isEmpty else { return 2 }
        let inspect = arguments.contains("--tools")
        var catalog: LocalCatalog?
        if inspect {
            let binary = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("DeskBuddyMCP")
            let server = MCPManager.Server(name: Extensions.reservedServer, executable: binary, arguments: [], environment: [:])
            catalog = try await LocalCatalog.load(evaluationServer: server)
            print("MCP · \(catalog?.entries.count ?? 0) tools · unavailable \(catalog?.unavailable.count ?? 0)")
        }
        var passed = 0
        for sample in samples {
            let start = ProcessInfo.processInfo.systemUptime
            func ms() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
            do {
                let result = try await AutoClassifier.classifyTurn(sample.prompt)
                guard case .turn(let route, let prompt) = ModelRouter.decide(typed: sample.prompt, pasted: [],
                    mode: ModelRouter.auto, intent: result.resolved, selectedSkill: result.selectedSkill)
                else { print("FAIL", sample.id, "blocked"); continue }
                let routed = ms()
                var proposals = [(String, Data)]()
                if let catalog, sample.tool != nil, !route.isCloud, route.fullLocalMCP == true {
                    let client = try OllamaClient(model: route.model)
                    let list = await catalog.candidates(for: route.skill, client: client)
                    _ = try await catalog.run(prompt, history: [], client: client, guide: "", intent: route.skill,
                        trace: nil, shortlist: list, execute: { _,_ in throw LocalCall.Problem.denied },
                        previewCalls: { proposals = $0 }, approveWrite: { _ in false },
                        record: { _ in }, done: {}, balances: { throw LocalCall.Problem.denied })
                }
                var ok = sample.skills.contains(route.skill) &&
                    (sample.provider == nil || sample.provider == route.provider) &&
                    (sample.model == nil || sample.model == route.model)
                if inspect, let expected = sample.tool {
                    ok = ok && proposals.contains { name, data in
                        guard name == expected,
                              let fields = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return false }
                        return (sample.arguments ?? [:]).allSatisfy { key, value in
                            guard let actual = fields[key] else { return false }
                            return String(describing: actual) == value
                        }
                    }
                }
                if ok { passed += 1 }
                print(ok ? "PASS" : "FAIL", sample.id, route.skill, route.model,
                      "route_ms", routed, "total_ms", ms(), "tools", proposals.map { $0.0 })
            } catch { print("FAIL", sample.id, type(of: error), "total_ms", ms()) }
        }
        print("Result", passed, "/", samples.count, inspect ? "route + proposals" : "route only")
        return passed == samples.count ? 0 : 1
    }
}
