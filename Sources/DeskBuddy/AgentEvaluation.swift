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
        let absentArguments: [String]?

        // Inspect the effective proposal even when routing already failed. Never print argument values.
        func issues(route: ModelRoute, proposals: [(String, Data)], inspect: Bool) -> [String] {
            var failures = [String]()
            if !skills.contains(route.skill) { failures.append("skill") }
            if let provider, provider != route.provider { failures.append("provider") }
            if let model, model != route.model { failures.append("model") }
            guard inspect, let tool else { return failures }
            let matches = proposals.filter { $0.0 == tool }
            guard !matches.isEmpty else { return failures + ["tool"] }
            for (_, data) in matches {
                guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else {
                    return failures + ["arguments"]
                }
                for (key, value) in arguments ?? [:] {
                    guard let actual = fields[key], String(describing: actual) == value else {
                        failures.append("wrong-or-missing:" + key)
                        continue
                    }
                }
                for key in absentArguments ?? [] where fields[key] != nil {
                    failures.append("unexpected:" + key)
                }
            }
            return failures
        }
    }

    static func run(_ arguments: [String]) async throws -> Int32 {
        if arguments.contains("--smoke-script") || arguments.contains("--smoke-shared") {
            guard arguments.count == 2 else { return 2 }
            return try await smokeScript(shared: arguments.contains("--smoke-shared"))
        }
        if arguments.contains("--list-skills") {
            let index = try await AgentSkills.discover()
            for card in index.cards { print(card.id) }
            if arguments.contains("--verbose") {
                for card in index.cards where card.sourceDirectory != nil {
                    let scripts = card.scriptInventory
                    if !scripts.names.isEmpty { print("·", card.id, "scripts", scripts.names) }
                    if !scripts.missing.isEmpty {
                        print("·", card.id, scripts.hasProject ? "không mở được" : "chưa xác định gốc dự án", scripts.missing)
                    } else if scripts.names.isEmpty {
                        print("·", card.id, "chưa thấy script hỗ trợ")
                    }
                }
                for line in index.diagnostics { print("·", line) }
            }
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
        var passed = 0, routedOK = 0, checked = 0, proposalsOK = 0
        for sample in samples {
            let start = ProcessInfo.processInfo.systemUptime
            func ms() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
            do {
                let result = try await AutoClassifier.classifyTurn(sample.prompt)
                guard case .turn(let route, let prompt) = ModelRouter.decide(typed: sample.prompt, pasted: [],
                    mode: ModelRouter.auto, intent: result.resolved, selectedSkill: result.selectedSkill)
                else { print("FAIL", sample.id, "blocked"); continue }
                let routed = ms()
                let routeIssues = sample.issues(route: route, proposals: [], inspect: false)
                if routeIssues.isEmpty { routedOK += 1 }
                var ranking = 0
                var proposals = [(String, Data)]()
                let scripted = catalog?.skillIndex?.card(route.skill)?.scripts.isEmpty == false
                let check = inspect && (sample.tool != nil || scripted)
                if check { checked += 1 }
                var reply = ""
                if let catalog, check, !route.isCloud, route.fullLocalMCP == true {
                    let client = try OllamaClient(model: route.model)
                    let list = await catalog.candidates(for: route.skill, client: client)
                    ranking = ms() - routed
                    reply = try await catalog.run(prompt, history: [], client: client, guide: "", intent: route.skill,
                        trace: nil, shortlist: list, execute: { _,_ in throw LocalCall.Problem.denied },
                        previewCalls: { proposals = $0 }, approveWrite: { _ in false },
                        record: { _ in }, done: {}, balances: { throw LocalCall.Problem.denied })
                }
                let elapsed = ms()
                var failures = sample.issues(route: route, proposals: proposals, inspect: inspect)
                if scripted && sample.tool == nil && !proposals.contains(where: { $0.0 == SkillScript.tool }) {
                    failures.append("no-script-proposal")
                }
                if check && failures == routeIssues { proposalsOK += 1 }
                let names = proposals.map { name, data -> String in
                    guard name == SkillScript.tool,
                          let fields = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
                          let script = fields["script"] as? String else { return name }
                    let suffix = (fields["inputFormat"] as? String).map { " input." + $0 } ?? ""
                    return name + "/" + script + suffix
                }
                if failures.isEmpty { passed += 1 }
                print(failures.isEmpty ? "PASS" : "FAIL", sample.id, route.skill, route.model,
                      "route_ms", routed, "ranking_ms", ranking, "proposal_ms", elapsed - routed - ranking,
                      "total_ms", elapsed, "tools", names,
                      failures.isEmpty ? "" : "issues " + failures.joined(separator: ","))
                if check && proposals.isEmpty && !reply.isEmpty {
                    print("  text_bytes", reply.utf8.count)
                    if arguments.contains("--show-reply") {
                        let excerpt = String(reply.prefix(500))
                        print("  reply", String(decoding: try JSONEncoder().encode(excerpt), as: UTF8.self))
                    }
                }
            } catch { print("FAIL", sample.id, type(of: error), "total_ms", ms()) }
        }
        print("Routes", routedOK, "/", samples.count)
        if inspect { print("Proposals", proposalsOK, "/", checked, "· no execution") }
        print("Result", passed, "/", samples.count)
        return passed == samples.count ? 0 : 1
    }
}

extension AgentEvaluation {
    /// Only for the generated fixture. Do not normalize or repair model arguments.
    static func smokeIssues(_ plan: SkillScript, expected: URL, source: String) -> [String] {
        var issues = [String]()
        if plan.file.path != expected.resolvingSymlinksInPath().path { issues.append("path") }
        if plan.interpreter.path != "/bin/bash" { issues.append("interpreter") }
        if plan.args != ["DB42"] {
            issues.append("argv-count=\(plan.args.count)")
            if plan.args.contains(plan.name) { issues.append("script-in-args") }
            if !plan.args.contains("DB42") { issues.append("missing-literal-code") }
        }
        if (try? Data(contentsOf: plan.file)) != Data(source.utf8) { issues.append("content") }
        return issues
    }

    /// No user-installed scripts or MCP servers participate in this opt-in check.
    static func smokeScript(shared: Bool) async throws -> Int32 {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        let alias = home.appendingPathComponent(".claude/skills/label-demo")
        let project = home.appendingPathComponent("demo-toolkit")
        let dir = shared ? project.appendingPathComponent("skills/label-demo") : alias
        let relative = shared ? "tools/demo/label.sh" : "scripts/label.sh"
        let file = (shared ? project : dir).appendingPathComponent(relative)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if shared {
            try fm.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: alias, withDestinationURL: dir)
        }
        let guide = """
        ---
        description: Tạo nhãn thử nghiệm từ một mã bằng script cục bộ.
        ---
        Use run_skill_script with \(relative) and exactly one argument, the requested code.
        """
        try guide.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let source = #"printf 'LABEL-%s' "$1""#
        try source.write(to: file, atomically: true, encoding: .utf8)
        let index = try AgentSkills.load(home: home)
        guard let inventory = index.card("claude/label-demo")?.scriptInventory else {
            print("FAIL · fixture · discovery")
            return 1
        }
        let reference = try SkillScript(inventory: inventory, arguments: ["script":relative, "args":["DB42"]])
        let issues = smokeIssues(reference, expected: file, source: source)
        guard issues.isEmpty else {
            print("FAIL · fixture ·", issues)
            return 1
        }
        print("PASS · fixture ·", relative, "· validated only")
        let question = "Tạo nhãn thử nghiệm cho mã DB42 bằng script cục bộ."
        let result = try await AutoClassifier.classifyTurn(question, skillIndex: index)
        guard case .turn(let route, let prompt) = ModelRouter.decide(typed: question, pasted: [],
            mode: ModelRouter.auto, intent: result.resolved, selectedSkill: result.selectedSkill),
            route.skill == "claude/label-demo", route.fullLocalMCP == true, !route.isCloud else {
            print("FAIL · route", result.selectedSkill ?? "-")
            return 1
        }
        var catalog = LocalCatalog()
        catalog.skillIndex = index
        let client = try OllamaClient(model: route.model)
        let shortlist = await catalog.candidates(for: route.skill, client: client)
        var checks = 0, approvals = 0, starts = 0, finishes = 0
        let response = try await catalog.run(prompt, history: [], client: client, guide: "", intent: route.skill,
            trace: nil, shortlist: shortlist, approveScript: { plan in
                checks += 1
                var failures = smokeIssues(plan, expected: file, source: source)
                if checks != 1 { failures.append("repeat") }
                guard failures.isEmpty else {
                    print("REJECT · proposal ·", failures)
                    return false
                }
                approvals += 1
                return true
            }, record: { if $0 == SkillScript.tool { starts += 1 } }, done: { finishes += 1 },
            balances: { throw LocalCall.Problem.denied })
        let ok = checks == 1 && approvals == 1 && starts == 1 && finishes == 1 && response.contains("LABEL-DB42")
        print(ok ? "PASS" : "FAIL", route.skill, "checks", checks, "approved", approvals, "started", starts, "finished", finishes)
        return ok ? 0 : 1
    }
}
