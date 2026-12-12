import Foundation

/// Ollama chat transport. No automatic fallback, tools, transcript access or redirects.
struct OllamaClient: Sendable {
    enum Failure: Error, Equatable {
        case invalidEndpoint, remoteDisabled, invalidSettings
        case notFound, http(Int), malformed, truncated
    }

    struct Reply: Decodable, Sendable {
        struct Message: Decodable, Sendable { let content: String }
        let message: Message
        let done: Bool
        let done_reason: String?
        let eval_count: Int?
        let eval_duration: Double?

        var tokensPerSecond: Double? {
            guard let count = eval_count, let ns = eval_duration, ns > 0 else { return nil }
            return Double(count) * 1e9 / ns
        }
    }

    private let url: URL
    var isLocalEndpoint: Bool { url.host == "127.0.0.1" }
    private let model: String
    private let context: Int
    private let timeout: TimeInterval

    init(endpoint: String = "http://127.0.0.1:11434", allowRemote: Bool = false,
         model: String = "qwen3:14b", context: Int = 8192, timeout: TimeInterval = 120) throws {
        guard let parts = URLComponents(string: endpoint),
              let host = parts.host?.lowercased(), !host.isEmpty,
              let scheme = parts.scheme, ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", (1...65535).contains(parts.port ?? 80),
              let base = parts.url else { throw Failure.invalidEndpoint }
        if !["127.0.0.1", "localhost", "[::1]", "::1"].contains(host) {
            guard allowRemote else { throw Failure.remoteDisabled }
            guard scheme == "https" else { throw Failure.invalidEndpoint }
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              context > 0, timeout.isFinite, timeout > 0 else { throw Failure.invalidSettings }
        self.url = base.appendingPathComponent("api/chat")
        self.model = model
        self.context = context
        self.timeout = timeout
    }

    func request(_ prompt: String, streaming: Bool = false, history: [[String: String]] = []) throws -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model, "stream": streaming, "think": false,
            "messages": history + [["role": "user", "content": prompt]],
            "options": ["num_ctx": context, "temperature": 0.2] as [String: Any]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func parse(_ data: Data, status: Int) throws -> Reply {
        guard status != 404 else { throw Failure.notFound }
        guard (200..<300).contains(status) else { throw Failure.http(status) }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw Failure.malformed
        }
        guard reply.done, reply.done_reason != "length" else { throw Failure.truncated }
        guard !reply.message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.malformed }
        return reply
    }

    func installed() async throws -> Bool {
        struct Catalog: Decodable {
            struct Entry: Decodable { let name: String }
            let models: [Entry]
        }
        guard isLocalEndpoint, let tags = URL(string: "http://127.0.0.1:11434/api/tags") else { throw Failure.remoteDisabled }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: tags)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.malformed }
        return try JSONDecoder().decode(Catalog.self, from: data).models.contains { $0.name == model }
    }

    func agentResponse(_ body: Data) async throws -> Data {
        guard url.host == "127.0.0.1" else { throw Failure.remoteDisabled }
        var req = try request("")
        req.httpBody = body
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure.malformed }
        guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
        return data
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    func chat(_ prompt: String, json: Bool = false) async throws -> Reply {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        var req = try request(prompt)
        if json, let data = req.httpBody, var body = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body["format"] = "json"
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure.malformed }
        return try Self.parse(data, status: http.statusCode)
    }

    /// AsyncBytes.lines reassembles UTF-8 even across TCP packet boundaries.
    func stream(_ prompt: String, history: [[String: String]] = [], receive: @Sendable (String) async -> Void) async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request(prompt, streaming: true, history: history))
        guard let http = response as? HTTPURLResponse else { throw Failure.malformed }
        guard http.statusCode != 404 else { throw Failure.notFound }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        var parser = OllamaStream()
        for try await line in bytes.lines where !line.isEmpty {
            try Task.checkCancellation()
            let delta = try parser.accept(line)
            if !delta.isEmpty { await receive(delta) }
            if parser.done { return }
        }
        throw Failure.truncated
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

struct OllamaStream {
    private(set) var done = false
    private var hasText = false

    mutating func accept(_ line: String) throws -> String {
        guard !done, let frame = try? JSONDecoder().decode(OllamaClient.Reply.self, from: Data(line.utf8))
        else { throw OllamaClient.Failure.malformed }
        if frame.done_reason == "length" { throw OllamaClient.Failure.truncated }
        let delta = frame.message.content
        if !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hasText = true }
        if frame.done && !hasText { throw OllamaClient.Failure.malformed }
        done = frame.done
        return delta
    }
}
