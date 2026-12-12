import Foundation

/// Each turn is independent until the app supplies conversation history in M3.
@MainActor
final class OllamaHost: @preconcurrency EngineHost {
    enum Event {
        case began(UUID, String)
        case text(UUID, String)
        case ended(UUID, String?)
    }
    typealias Stream = @Sendable (String, @Sendable (String) async -> Void) async throws -> Void
    private let stream: Stream
    private var pending: [String] = []
    private var running: Task<Void, Never>?
    private var active: UUID?
    private var started = false
    var onEvent: ((Event) -> Void)?
    var queued: Int { pending.count }

    init(stream: @escaping Stream) { self.stream = stream }
    convenience init(client: OllamaClient) {
        self.init { prompt, receive in try await client.stream(prompt, receive: receive) }
    }

    func start() { started = true }

    func send(_ input: String) {
        guard started, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pending.append(input)
        drain()
    }

    private func drain() {
        guard started, active == nil, !pending.isEmpty else { return }
        let id = UUID()
        let prompt = pending.removeFirst()
        active = id
        running = Task { [weak self, stream] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await stream(prompt) { [weak self] delta in
                    await self?.deliver(delta, id: id)
                }
                self.finish(id, nil)
            } catch {
                self.finish(id, Self.message(error))
            }
        }
        onEvent?(.began(id, prompt))
    }

    private func deliver(_ delta: String, id: UUID) {
        guard id == active else { return }
        onEvent?(.text(id, delta))
    }

    private func finish(_ id: UUID, _ reason: String?) {
        guard id == active else { return }
        active = nil
        running = nil
        onEvent?(.ended(id, reason))
        drain()
    }

    func cancel() {
        guard let id = active else { return }
        running?.cancel()
        finish(id, "Đã hủy")
    }

    func stop() {
        started = false
        pending.removeAll()
        cancel()
    }

    private static func message(_ error: Error) -> String {
        if let failure = error as? OllamaClient.Failure {
            switch failure {
            case .notFound: return "Không tìm thấy model hoặc /api/chat."
            case .http(let code): return "HTTP \(code)"
            case .truncated: return "Phản hồi bị ngắt hoặc vượt giới hạn."
            default: return "Phản hồi Ollama không hợp lệ."
            }
        }
        return "Không kết nối được Ollama hoặc đã hết thời gian chờ."
    }
}
