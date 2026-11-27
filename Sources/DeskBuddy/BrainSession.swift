import Foundation

/// Quản lý phiên Claude headless làm "bộ não" của nhân vật.
/// Spawn `claude -p` stream-json, giữ stdin mở để chat nhiều lượt, đọc stdout
/// theo dòng, parse BrainEvent và gọi callback cập nhật UI (trên main thread).
///
/// Vòng đời: start() một lần khi app mở; process sống suốt; stdin đóng khi quit.
final class BrainSession: @unchecked Sendable {
    // Callbacks (gọi trên main).
    var onMessagesChanged: (([ChatMessage]) -> Void)?
    var onError: ((String) -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private let ioQueue = DispatchQueue(label: "deskbuddy.brain.io", qos: .userInitiated)

    private let claudePath: String
    private let workspace: URL
    private let sessionIdKey = "deskbuddy.brain.sessionId"

    /// Toàn bộ lượt chat (nguồn sự thật, sửa trên main).
    private(set) var messages: [ChatMessage] = []
    /// Lượt assistant đang dựng dở (index trong messages), nil nếu chưa có.
    private var currentAssistantIndex: Int?
    /// Map tool_use_id → (messageIndex, toolCallIndex) để cập nhật status khi có tool_result.
    private var pendingTools: [String: (Int, Int)] = [:]

    private var buffer = Data()
    private var started = false

    /// session-id của bộ não (để StatusMonitor tự loại khỏi danh sách phiên).
    private(set) var brainSessionId: String?

    init() {
        claudePath = BrainSession.findClaude()
        workspace = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/workspace")
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        prepareWorkspace()

        let sid = resumeSessionId() ?? UUID().uuidString.lowercased()
        let isResume = resumeSessionId() != nil
        UserDefaults.standard.set(sid, forKey: sessionIdKey)
        brainSessionId = sid

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        var args = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--replay-user-messages",
            "--permission-mode", "default",
            "--permission-prompts", "none",
            "--allowedTools", "Read,Glob,Grep,ListAgents,SendMessage",
            "--disallowedTools", "Bash,Write,Edit,WebFetch",
            "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
            "--append-system-prompt", Self.systemPrompt,
        ]
        if isResume {
            args += ["--resume", sid]
        } else {
            args += ["--session-id", sid]
        }
        p.arguments = args
        p.currentDirectoryURL = workspace

        // PATH mở rộng để tìm node/claude (giống TokenReporter).
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extras = ["\(home)/.local/bin", "/usr/local/bin", "/opt/homebrew/bin"]
        env["PATH"] = extras.joined(separator: ":") + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env

        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        stdinHandle = inPipe.fileHandleForWriting

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            guard let self else { return }
            self.ioQueue.async { self.ingest(data) }
        }
        // stderr chỉ log, không hiện UI.
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty, let s = String(data: d, encoding: .utf8) {
                FileHandle.standardError.write("[brain stderr] \(s)".data(using: .utf8) ?? Data())
            }
        }

        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.onError?("Bộ não dừng. Khởi động lại app để chạy lại.") }
        }

        do {
            try p.run()
            process = p
        } catch {
            started = false
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Không chạy được claude: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        stdinHandle?.closeFile()
        process?.terminate()
        process = nil
    }

    /// Reset lịch sử chat (bắt đầu phiên mới lần mở sau).
    func resetConversation() {
        UserDefaults.standard.removeObject(forKey: sessionIdKey)
    }

    // MARK: - Gửi

    /// Gửi một message của người dùng vào bộ não.
    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Hiện ngay bong bóng user.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.messages.append(ChatMessage(role: .user, text: trimmed))
            // mở sẵn một lượt assistant streaming
            self.messages.append(ChatMessage(role: .assistant, streaming: true))
            self.currentAssistantIndex = self.messages.count - 1
            self.onMessagesChanged?(self.messages)
        }

        let payload: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": trimmed],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8)
        else { return }
        let line = json + "\n"
        ioQueue.async { [weak self] in
            self?.stdinHandle?.write(line.data(using: .utf8) ?? Data())
        }
    }

    // MARK: - Đọc & parse (trên ioQueue)

    private func ingest(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !lineData.isEmpty,
                  let ev = try? JSONDecoder().decode(BrainEvent.self, from: lineData)
            else { continue }
            DispatchQueue.main.async { [weak self] in self?.handle(ev) }
        }
    }

    // MARK: - Áp event vào messages (trên main)

    private func handle(_ ev: BrainEvent) {
        switch ev.type {
        case "assistant":
            applyAssistant(ev)
        case "user":
            applyToolResults(ev)
        case "stream_event":
            if let delta = ev.event?.textDelta { appendStreamingText(delta) }
        case "result":
            finishTurn(resultText: ev.result)
        default:
            break  // system/init, hook_*, command_lifecycle → bỏ qua
        }
    }

    private func ensureAssistant() -> Int {
        if let i = currentAssistantIndex, messages.indices.contains(i),
           messages[i].role == .assistant {
            return i
        }
        messages.append(ChatMessage(role: .assistant, streaming: true))
        let i = messages.count - 1
        currentAssistantIndex = i
        return i
    }

    private func applyAssistant(_ ev: BrainEvent) {
        guard let blocks = ev.message?.content else { return }
        let i = ensureAssistant()
        for b in blocks {
            switch b.type {
            case "text":
                if let t = b.text, !t.isEmpty {
                    // text đầy đủ từ assistant (không phải delta) → đặt làm nội dung.
                    messages[i].text = t
                }
            case "tool_use":
                let tc = ToolCall(
                    name: b.name ?? "tool",
                    argSummary: Self.argSummary(name: b.name, input: b.input),
                    status: .running
                )
                messages[i].toolCalls.append(tc)
                if let id = b.toolUseId {
                    pendingTools[id] = (i, messages[i].toolCalls.count - 1)
                }
            default:
                break
            }
        }
        onMessagesChanged?(messages)
    }

    private func applyToolResults(_ ev: BrainEvent) {
        guard let blocks = ev.message?.content else { return }
        for b in blocks where b.type == "tool_result" {
            guard let id = b.toolUseId, let (mi, ti) = pendingTools[id],
                  messages.indices.contains(mi), messages[mi].toolCalls.indices.contains(ti)
            else { continue }
            messages[mi].toolCalls[ti].status = (b.isError == true) ? .error : .done
            pendingTools[id] = nil
        }
        onMessagesChanged?(messages)
    }

    private func appendStreamingText(_ delta: String) {
        let i = ensureAssistant()
        messages[i].text += delta
        onMessagesChanged?(messages)
    }

    private func finishTurn(resultText: String?) {
        guard let i = currentAssistantIndex, messages.indices.contains(i) else { return }
        if let r = resultText, !r.isEmpty { messages[i].text = r }
        messages[i].streaming = false
        // KHÔNG đóng currentAssistantIndex=nil cứng: reply từ phiên khác có thể tới
        // trong turn kế. Nhưng mỗi 'result' là hết một lượt → mở lượt mới khi cần.
        currentAssistantIndex = nil
        onMessagesChanged?(messages)
    }

    // MARK: - Helpers

    /// Tóm tắt input tool thành chuỗi ngắn cho nhãn tool call.
    static func argSummary(name: String?, input: JSONValue?) -> String {
        guard let input else { return "" }
        // Ưu tiên vài key quen thuộc.
        for key in ["to", "pattern", "file_path", "path", "query", "command"] {
            if let v = input.string(key) { return v }
        }
        let s = input.inlineSummary
        return s.count > 48 ? String(s.prefix(48)) + "…" : s
    }

    private func resumeSessionId() -> String? {
        UserDefaults.standard.string(forKey: sessionIdKey)
    }

    private static func findClaude() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        return "claude"  // dựa vào PATH
    }

    private func prepareWorkspace() {
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let claudeMd = workspace.appendingPathComponent("CLAUDE.md")
        if !FileManager.default.fileExists(atPath: claudeMd.path) {
            try? Self.systemPrompt.write(to: claudeMd, atomically: true, encoding: .utf8)
        }
    }

    /// Vai trò của bộ não — cũng ghi thành CLAUDE.md trong workspace.
    static let systemPrompt = """
    Bạn là trợ lý điều phối của người dùng, hiện thân là một nhân vật nhỏ trên desktop.
    Nhiệm vụ: giúp người dùng quản lý nhiều phiên Claude Code đang chạy ở các repo khác nhau.

    Công cụ chính:
    - ListAgents: xem các phiên Claude Code khác đang chạy (tên, trạng thái idle/busy).
    - SendMessage: nhắn vào một phiên theo tên. Dùng notify_when_idle hoặc chờ để nhận trả lời.

    QUY TẮC AN TOÀN (bắt buộc):
    - CHỈ gửi message vào phiên đang 'idle'. TUYỆT ĐỐI KHÔNG gửi vào phiên 'busy' hay
      đang chờ duyệt quyền — phím gõ vào có thể vô tình trả lời một prompt xin quyền.
    - Không bao giờ tự duyệt quyền thay người dùng ở phiên khác.
    - Khi gửi, nói rõ bạn gửi gì cho repo nào.

    Trả lời ngắn gọn, bằng tiếng Việt, tập trung vào kết quả người dùng cần.
    """
}
