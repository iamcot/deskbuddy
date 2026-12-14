import Foundation

/// Only bundled descriptors may select a privileged adapter. External documents are local guidance.
struct AgentSkills: Sendable {
    struct Card: Decodable, Sendable {
        let id: String
        let intent: AutoClassifier.Intent
        let description: String
        var guide: String? = nil
        var server: String? = nil
        var scriptRoot: URL? = nil
        var sourceDirectory: URL? = nil
        var scriptInventory: SkillScript.Inventory {
            SkillScript.inventory(local: scriptRoot, source: sourceDirectory, guide: guide ?? "")
        }
        var scripts: [String] { scriptInventory.names }
    }
    let cards: [Card]
    var diagnostics: [String] = []

    @MainActor private static var cached: (until: Date, index: AgentSkills)?

    /// Each turn used to rescan every skill folder twice, once to classify and once to build the catalog.
    /// Reuse one scan briefly. Skill settings call invalidate(); edits on disk show up within 30 seconds.
    @MainActor static func discover(refresh: Bool = false) async throws -> Self {
        if !refresh, let hit = Self.cached, hit.until > Date() { return hit.index }
        let index = try await Task.detached(priority: .userInitiated) { try Self.load() }.value
        Self.cached = (Date().addingTimeInterval(30), index)
        return index
    }

    @MainActor static func invalidate() { Self.cached = nil }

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
            let source = file.resolvingSymlinksInPath()
            let directory = source.lastPathComponent == "SKILL.md" ? source.deletingLastPathComponent() : nil
            cards.append(Card(id: id, intent: .otherTool, description: document.description,
                              guide: document.body, server: server, scriptRoot: directory,
                              sourceDirectory: source.deletingLastPathComponent()))
        }
        var diagnostics = [String]()
        let fm = FileManager.default
        // Keep the installed alias for routing, resolve only the filesystem lookup.
        func scan(_ dir: URL, prefix: String, ancestors: Set<String> = []) {
            let target = dir.resolvingSymlinksInPath()
            guard ancestors.count < 5, !ancestors.contains(target.path) else {
                diagnostics.append(prefix + " · vòng lặp hoặc quá sâu")
                return
            }
            guard let children = try? fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else {
                if !ancestors.isEmpty || fm.fileExists(atPath: dir.path) {
                    diagnostics.append(prefix + " · không đọc được thư mục")
                }
                return
            }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = child.lastPathComponent
                guard valid(name), !["node_modules", "vendor", "build", "dist"].contains(name) else { continue }
                let resolved = child.resolvingSymlinksInPath()
                var directory: ObjCBool = false
                let id = prefix + name
                guard fm.fileExists(atPath: resolved.path, isDirectory: &directory) else {
                    diagnostics.append(id + " · liên kết hỏng hoặc không có quyền đọc")
                    continue
                }
                let file: URL
                let alias: String
                if directory.boolValue {
                    file = resolved.appendingPathComponent("SKILL.md")
                    alias = id
                    if !fm.fileExists(atPath: file.path) {
                        scan(resolved, prefix: id + "/", ancestors: ancestors.union([target.path]))
                        continue
                    }
                } else {
                    guard resolved.lastPathComponent.lowercased() == "skill.md" ||
                            (ancestors.isEmpty && name.lowercased().hasSuffix(".md") && resolved.pathExtension.lowercased() == "md"),
                          (try? fm.destinationOfSymbolicLink(atPath: child.path)) != nil else { continue }
                    file = resolved
                    alias = name.lowercased().hasSuffix(".md") ? String(id.dropLast(3)) : id
                }
                let count = cards.count
                add(alias, file)
                if cards.count == count { diagnostics.append(alias + " · trùng tên, bị tắt hoặc SKILL.md không hợp lệ") }
                else if child.path != resolved.path || file.path != file.resolvingSymlinksInPath().path {
                    diagnostics.append(alias + " · symlink OK")
                }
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
        return Self(cards: cards, diagnostics: diagnostics)
    }

    static func valid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 80 && id.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
    }

    static func document(_ source: URL) -> (description: String, body: String)? {
        let file = source.resolvingSymlinksInPath()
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
            if let start = header.firstIndex(where: { $0.hasPrefix("description:") }) {
                summary = String(header[start].dropFirst(12)).trimmingCharacters(in: .whitespaces)
                if ["", ">", "|", ">-", "|-", ">+", "|+"].contains(summary) {
                    summary = header[(start + 1)...].prefix { $0.isEmpty || $0.hasPrefix(" ") || $0.hasPrefix("\t") }
                        .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                }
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
