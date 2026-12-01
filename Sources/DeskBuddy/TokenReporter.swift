import Foundation

/// Aggregated total across all models for a given period.
struct TokenTotal {
    let hitPercent: Double
    let cost: Double
    let saved: Double
}

/// One row of token usage, one model per row.
struct TokenModelUsage {
    let model: String
    let hitPercent: Double
    let cost: Double
    let saved: Double

    var displayModel: String {
        var n = model
        if n.hasPrefix("anthropic.") { n = String(n.dropFirst("anthropic.".count)) }
        if let r = n.range(of: #"-\d{8}"#, options: .regularExpression) {
            n = String(n[n.startIndex..<r.lowerBound])
        }
        return n
    }
}

class TokenReporter: @unchecked Sendable {

    static let shared = TokenReporter()

    var onUpdate: (() -> Void)?

    private let queue      = DispatchQueue(label: "claude.token.reporter", qos: .utility)
    private let scriptDir:  String
    private let scriptPath: String
    private let cacheTTL: TimeInterval = 60

    // Per-period cache: days → (fetchDate, rows)
    private var caches: [Int: (date: Date, rows: [TokenModelUsage])] = [:]
    // Per-session breakdown cache
    private var sessionBreakdownCache: (date: Date, since: Date, map: [String: TokenTotal])?
    // In-flight guards
    private var fetching:          Set<Int> = []
    private var fetchingBreakdown  = false

    private init() {
        let home   = FileManager.default.homeDirectoryForCurrentUser.path
        scriptDir  = "\(home)/projects/claude-toolkit/tools/py/token-report"
        scriptPath = "\(scriptDir)/cc_token_report.py"
    }

    // MARK: - Public API

    func usage(for days: Int) -> [TokenModelUsage] { caches[days]?.rows ?? [] }

    func sessionBreakdown() -> [String: TokenTotal] { sessionBreakdownCache?.map ?? [:] }

    func fetchIfNeeded(days: Int) {
        queue.async { [weak self] in self?._fetchIfNeeded(days: days) }
    }

    func fetchSessionBreakdownIfNeeded(since: Date) {
        queue.async { [weak self] in self?._fetchSessionBreakdownIfNeeded(since: since) }
    }

    // MARK: - Private

    private func _fetchIfNeeded(days: Int) {
        if fetching.contains(days) { return }
        if let e = caches[days], Date().timeIntervalSince(e.date) < cacheTTL { return }
        fetching.insert(days)
        let raw  = runScript(daysStr: "\(days)", by: "model")
        let rows = parse(raw)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.caches[days] = (date: Date(), rows: rows)
            self.fetching.remove(days)
            self.onUpdate?()
        }
    }

    private func _fetchSessionBreakdownIfNeeded(since: Date) {
        if fetchingBreakdown { return }
        if let c = sessionBreakdownCache,
           Date().timeIntervalSince(c.date) < cacheTTL,
           abs(c.since.timeIntervalSince(since)) < 30 { return }
        fetchingBreakdown = true
        let days = max(Date().timeIntervalSince(since) / 86400, 1.0 / 1440)
        let raw  = runScript(daysStr: String(format: "%.6f", days), by: "session")
        let map  = parseSessionBreakdown(raw)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sessionBreakdownCache = (date: Date(), since: since, map: map)
            self.fetchingBreakdown = false
            self.onUpdate?()
        }
    }

    // MARK: - Process

    private func runScript(daysStr: String, by: String) -> String {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extras = ["\(home)/.local/bin", "/usr/local/bin", "/opt/homebrew/bin"]
        env["PATH"] = extras.joined(separator: ":") + ":" + (env["PATH"] ?? "/usr/bin:/bin")

        let args = [scriptPath, "--days", daysStr, "--by", by]
        if let out = launch("/usr/bin/env", args: ["uv", "run", "--offline", "python3"] + args, env: env), !out.isEmpty { return out }
        if let out = launch("/usr/bin/env", args: ["python3"] + args, env: env), !out.isEmpty { return out }
        return ""
    }

    private func launch(_ exec: String, args: [String], env: [String: String]) -> String? {
        let proc = Process()
        proc.executableURL       = URL(fileURLWithPath: exec)
        proc.arguments           = args
        proc.currentDirectoryURL = URL(fileURLWithPath: scriptDir)
        proc.environment         = env
        let stdout = Pipe()
        proc.standardOutput = stdout
        proc.standardError  = Pipe()
        do {
            try proc.run(); proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        } catch { return nil }
    }

    // MARK: - Parsing

    private func parse(_ raw: String) -> [TokenModelUsage] {
        var results: [TokenModelUsage] = []
        var inSection = false
        for line in raw.components(separatedBy: "\n") {
            if line.contains("== Theo model ==") { inSection = true; continue }
            if inSection && line.hasPrefix("==") { break }
            guard inSection else { continue }
            let cols = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard cols.count >= 10 else { continue }
            let name = cols[0]
            guard name != "nhóm", name != "nhom", !name.hasPrefix("-"), name != "TỔNG" else { continue }
            let hitStr = cols[7].replacingOccurrences(of: "%", with: "")
            guard let hit = Double(hitStr), let cost = Double(cols[8]), let noCache = Double(cols[9]) else { continue }
            results.append(TokenModelUsage(model: name, hitPercent: hit, cost: cost, saved: noCache - cost))
        }
        return results
    }

    /// Parse `--by session` → dict keyed by 8-char sessionId prefix after `/`.
    private func parseSessionBreakdown(_ raw: String) -> [String: TokenTotal] {
        var result: [String: TokenTotal] = [:]
        var inSection = false
        for line in raw.components(separatedBy: "\n") {
            if line.contains("== Theo session ==") { inSection = true; continue }
            if inSection && line.hasPrefix("==") { break }
            guard inSection else { continue }
            let cols = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard cols.count >= 10 else { continue }
            let nameCol = cols[0]
            let key8 = nameCol.contains("/")
                ? String(nameCol.split(separator: "/").last ?? "")
                : String(nameCol.prefix(8))
            guard !key8.isEmpty, key8 != "nhóm", !key8.hasPrefix("-"), key8 != "TỔNG" else { continue }
            let hitStr = cols[7].replacingOccurrences(of: "%", with: "")
            guard let hit = Double(hitStr), let cost = Double(cols[8]), let noCache = Double(cols[9]) else { continue }
            result[key8] = TokenTotal(hitPercent: hit, cost: cost, saved: noCache - cost)
        }
        return result
    }
}
