import Foundation

/// Ollama owns the idle timer. No polling loop or forced unloading of shared models.
enum OllamaLifetime: String, CaseIterable, Sendable {
    case economy, balanced, ready

    static let key = "deskbuddy.ollama.lifetime"
    static func current(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .balanced
    }

    var keepAlive: String {
        switch self {
        case .economy: return "5m"
        case .balanced: return "15m"
        case .ready: return "30m"
        }
    }

    var label: String {
        switch self {
        case .economy: return "Tiết kiệm · Nạp khi gửi · 5 phút"
        case .balanced: return "Cân bằng · Nạp khi mở chat · 15 phút"
        case .ready: return "Sẵn sàng · Nạp khi vào local · 30 phút"
        }
    }

    func warmTarget(mode: String, openingChat: Bool) -> String? {
        guard ModelRouter.localRuntime(mode), self != .economy,
              openingChat || self == .ready else { return nil }
        return mode == BrainSession.thinkingAlias ? BrainSession.thinkingAlias : BrainSession.localAlias
    }
}

@MainActor
final class OllamaPreloader {
    private var pending: Task<Void, Never>?
    private var generation = 0

    func cancel() {
        generation += 1
        pending?.cancel()
        pending = nil
    }

    func prepare(openingChat: Bool, busy: Bool) {
        let policy = OllamaLifetime.current()
        guard !busy, pending == nil,
              let target = policy.warmTarget(mode: BrainSession.model, openingChat: openingChat) else { return }
        let token = generation
        pending = Task {
            defer { if token == generation { pending = nil } }
            do {
                try Task.checkCancellation()
                let client = try OllamaClient(model: target, lifetime: policy)
                // Avoid competing with another app or extending an already loaded model's timer.
                guard try await client.serverIsIdle() else { return }
                try Task.checkCancellation()
                let start = ProcessInfo.processInfo.systemUptime
                try await client.warmUp()
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                DiagLog.write("brain", "Ollama preload · \(policy.rawValue) · \(elapsed) ms")
            } catch {
                if !Task.isCancelled { DiagLog.write("brain", "Ollama preload unavailable") }
            }
        }
    }
}
