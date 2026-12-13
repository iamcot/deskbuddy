import Foundation

/// Only bundled descriptors may select a privileged adapter. External documents are local guidance.
struct AgentSkills: Sendable {
    struct Card: Decodable, Sendable {
        let id: String
        let intent: AutoClassifier.Intent
        let description: String
        var guide: String? = nil
        var server: String? = nil
    }
    let cards: [Card]

    static func discover() async throws -> Self {
        try await Task.detached(priority: .userInitiated) { try Self.load() }.value
    }

    static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     defaults: UserDefaults = .standard) throws -> Self {
        guard let url = Bundle.module.url(forResource: "routes", withExtension: "json", subdirectory: "LocalSkills")
        else { throw SkillDefinition.Invalid.missing }
        var cards = try JSONDecoder().decode([Card].self, from: Data(contentsOf: url))
        cards = cards.compactMap { card in
            guard SkillDefinition.ids.contains(card.id) else { return card }
            guard let definition = try? SkillDefinition.load(card.id), definition.enabled(defaults) else { return nil }
            var item = card
            item.guide = definition.instructions
            return item
        }
        let root = home.appendingPathComponent(".deskbuddy/extensions")
        let servers = Extensions.mcp(root: root).servers
        func add(_ id: String, _ file: URL, server: String? = nil) {
            guard let document = Self.document(file), !cards.contains(where: { $0.id == id }) else { return }
            cards.append(Card(id: id, intent: .otherTool, description: document.description,
                              guide: document.body, server: server))
        }
        func scan(_ dir: URL, prefix: String) {
            for child in Extensions.directories(root: dir) where valid(child.lastPathComponent) {
                add(prefix + child.lastPathComponent, child.appendingPathComponent("SKILL.md"))
            }
        }
        scan(home.appendingPathComponent(".deskbuddy/skills"), prefix: "local/")
        scan(home.appendingPathComponent(".agents/skills"), prefix: "agents/")
        scan(home.appendingPathComponent(".claude/skills"), prefix: "claude/")
        for dir in Extensions.directories(root: root) where valid(dir.lastPathComponent) {
            let prefix = "extension/" + dir.lastPathComponent
            scan(dir.appendingPathComponent("skills"), prefix: prefix + "/")
            add(prefix + "/main", dir.appendingPathComponent("SKILL.md"))
            let prompt = dir.appendingPathComponent("prompt.md")
            if let data = try? Data(contentsOf: dir.appendingPathComponent("mcp.json")),
               let config = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
               let configured = config["mcpServers"] as? [String:Any] {
                for name in configured.keys.sorted() where valid(name) && servers[name] != nil {
                    let id = "mcp/" + name
                    guard !cards.contains(where: { $0.id == id }),
                          let cfg = servers[name] as? [String:Any],
                          cfg["disabled"] as? Bool != true, cfg["url"] == nil,
                          cfg["command"] is String else { continue }
                    let doc = document(prompt)
                    cards.append(Card(id: id, intent: .otherTool,
                                      description: doc?.description ?? "Local MCP server " + name,
                                      guide: doc?.body, server: name))
                }
            } else {
                add(prefix + "/prompt", prompt)
            }
        }
        return Self(cards: cards)
    }

    static func valid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 80 && id.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
    }

    static func document(_ file: URL) -> (description: String, body: String)? {
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65537), data.count <= 65536,
              let raw = String(data: data, encoding: .utf8) else { return nil }
        var lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var summary = ""
        if lines.first == "---" {
            guard let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
            let header = lines[1..<end]
            if header.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "disable-model-invocation: true" }) { return nil }
            if let line = header.first(where: { $0.hasPrefix("description:") }) {
                summary = String(line.dropFirst(12)).trimmingCharacters(in: .whitespaces)
            }
            lines.removeFirst(end + 1)
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        if summary.count <= 2 { summary = lines.first(where: { !$0.isEmpty }) ?? "" }
        return (String(summary.prefix(220)), String(body.prefix(16000)))
    }

    func card(_ id: String) -> Card? { cards.first { $0.id == id } }

    func menu() throws -> String {
        let rows = cards.map { [$0.id, $0.description] }
        return String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
    }
}
