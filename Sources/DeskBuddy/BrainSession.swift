import AppKit

/// Quản lý phiên Claude headless làm "bộ não" của nhân vật.
/// Spawn `claude -p` stream-json, giữ stdin mở để chat nhiều lượt, đọc stdout
/// theo dòng, parse BrainEvent và gọi callback cập nhật UI (trên main thread).
///
/// Vòng đời: start() một lần khi app mở; process sống suốt; stdin đóng khi quit.
final class BrainSession: @unchecked Sendable {
    // Callbacks (gọi trên main).
    var onMessagesChanged: (([ChatMessage]) -> Void)?
    var onError: ((String) -> Void)?

    static let localAlias = OllamaClient.defaultModel
    static let thinkingAlias = "qwen3:30b"
    static var isLocal: Bool { ModelRouter.localRuntime(model) }
    private var routedTask: Task<Void, Never>?
    @MainActor private(set) lazy var localTraces = LocalTraceHistory()
    /// Trace các lượt phiên Claude cố định đang chờ kết quả, theo thứ tự gửi.
    @MainActor private var cloudTraces: [LocalTurnTrace] = []
    private var routedTurn: UUID?
    private var routedIndex: Int?
    private let conversationKey = "deskbuddy.chat.conversation"
    private var conversationID = ""
    private var savedCount = 0
    var busy: Bool { routedTurn != nil || currentAssistantIndex != nil }

    private var host: (any EngineHost)?

    private let claudePath: String
    private let workspace: URL
    private let sessionIdKey = "deskbuddy.brain.sessionId"
    private static let modelKey = "deskbuddy.brain.model"

    /// Mặc định Auto khi chưa chọn model.
    static var model: String {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: modelKey) ?? ModelRouter.claudeAuto
        // Before Instruct, this tag was the only fixed local option.
        // Đã tắt model local thì chế độ local cũ chuyển sang Tự động Haiku/Opus.
        if !localEnabled && ModelRouter.localRuntime(saved) { return ModelRouter.claudeAuto }
        if saved == thinkingAlias && !defaults.bool(forKey: "deskbuddy.brain.explicitThinking") {
            return localAlias
        }
        return saved
    }
    /// Model local (Ollama) mặc định tắt. Bật lại: `defaults write <bundle id> deskbuddy.local.enabled -bool true`.
    static var localEnabled: Bool { UserDefaults.standard.bool(forKey: "deskbuddy.local.enabled") }
    static func setModel(_ m: String) {
        UserDefaults.standard.set(m == thinkingAlias, forKey: "deskbuddy.brain.explicitThinking")
        UserDefaults.standard.set(m, forKey: modelKey)
    }

    /// Toàn bộ lượt chat (nguồn sự thật, sửa trên main).
    private(set) var messages: [ChatMessage] = []
    /// Lượt assistant đang dựng dở (index trong messages), nil nếu chưa có.
    private var currentAssistantIndex: Int?
    /// Map tool_use_id → (messageIndex, toolCallIndex) để cập nhật status khi có tool_result.
    private var pendingTools: [String: (Int, Int)] = [:]

    private var started = false
    private var startTime = Date()

    // Chế độ claudeAuto: một phiên claude, đổi model theo từng lượt mà không khởi động lại.
    /// Model process claude đang dùng. Mặc định model chat (Haiku).
    private var sessionModel = CloudAutoRouter.chat
    private var autoAssistantID: UUID? {
        didSet { pendingForward = false }
    }
    private var pendingForward = false
    /// Bản claude không nhận set_model thì đổi model bằng cách khởi động lại với --resume.
    private var setModelUnsupported = false
    private var pendingModelRequest: (id: String, previous: String)?
    /// Model truyền cho --model khi spawn.
    private var launchModel: String { Self.model == ModelRouter.claudeAuto ? sessionModel : Self.model }
    private var didRetryFresh = false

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
        let native = resumeSessionId()
        conversationID = UserDefaults.standard.string(forKey: conversationKey) ?? native ?? UUID().uuidString
        UserDefaults.standard.set(conversationID, forKey: conversationKey)
        if let saved = MeetingStore.shared.chatHistory(conversationID) {
            messages = saved
            savedCount = saved.count
        } else if let native {
            messages = TranscriptLoader.load(sessionId: native, workspace: workspace)
            persist()
        }
        if !messages.isEmpty { onMessagesChanged?(messages) }
        spawn()
    }

    private func spawn() {
        guard !Self.isLocal else {
            brainSessionId = nil
            return
        }
        startTime = Date()
        let sid = resumeSessionId() ?? UUID().uuidString.lowercased()
        let isResume = resumeSessionId() != nil
        UserDefaults.standard.set(sid, forKey: sessionIdKey)
        brainSessionId = sid

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        BrainStore.ensure()
        var args = [
            "-p",
            "--name", "cotlet-brain",
            "--model", launchModel,
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--replay-user-messages",
            "--permission-mode", "default",
            // Quyền: xem PermissionRules.swift. Tool ngoài danh sách → thẻ Allow trong chat.
            "--allowedTools", BrainPermissions.allowedToolsWithExtensions().joined(separator: ","),
            "--disallowedTools", BrainPermissions.disallowedTools.joined(separator: ","),
            "--permission-prompt-tool", BrainPermissions.promptTool,
            "--strict-mcp-config", "--mcp-config", Self.mcpConfig(),
            // Não cá nhân nằm ngoài workspace, cho bộ não sửa trực tiếp khi người dùng nhờ nhớ hoặc chỉnh tính cách.
            "--add-dir", BrainStore.root.path,
            "--append-system-prompt", Self.fullSystemPrompt(),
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
        // Tắt tool search: tool deskbuddy mới bị "deferred" (phải ToolSearch mới gọi được) nên bộ
        // não bỏ qua và trả lời theo trí nhớ. ~60 tool vẫn nhỏ, nạp hết luôn.
        env["ENABLE_TOOL_SEARCH"] = "false"
        p.environment = env

        let engine = ClaudeHost(process: p)
        engine.onEvent = { [weak self] event in self?.handle(event) }
        engine.onWriteFailure = { [weak self] in
            self?.markInterrupted()
            self?.onError?("Couldn't send — brain has stopped. Reopen chat to retry.")
        }
        host = engine
        DiagLog.write("brain", "spawn claude=\(claudePath) model=\(launchModel) resume=\(isResume) sid=\(sid.prefix(8))")

        engine.onExit = { [weak self] status in
            guard let self else { return }
            self.markInterrupted()
            let diedFast = Date().timeIntervalSince(self.startTime) < 5
            DiagLog.write("brain", "exit status=\(status) diedFast=\(diedFast)")
            // Thoát sớm (thường do --resume vào session-id không còn) → bỏ id cũ,
            // tạo phiên mới một lần. Tránh vòng lặp bằng cờ didRetryFresh.
            if diedFast && !self.didRetryFresh {
                self.didRetryFresh = true
                UserDefaults.standard.removeObject(forKey: self.sessionIdKey)
                self.spawn()
                return
            }
            self.onError?("Bộ não đã dừng. Gõ /restart hoặc chọn \"Khởi động lại bộ não\" trong menu.")
        }

        do {
            try engine.start()
        } catch {
            DiagLog.write("brain", "spawn FAILED: \(error.localizedDescription)")
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Couldn't start claude: \(error.localizedDescription)")
            }
        }
    }

    private func markInterrupted() {
        autoAssistantID = nil
        guard let index = currentAssistantIndex, messages.indices.contains(index) else { return }
        messages[index].streaming = false
        messages[index].failed = true
        currentAssistantIndex = nil
        onMessagesChanged?(messages)
    }

    func stop() {
        // Process cũ không trả kết quả cho các lượt còn chờ nữa.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cloudTraces.forEach { $0.finish(.cancelled) }
                self.cloudTraces.removeAll()
            }
        }
        routedTask?.cancel()
        routedTask = nil
        routedTurn = nil
        routedIndex = nil
        markInterrupted()
        host?.stop()
        host = nil
    }

    /// Đổi model rồi khởi động lại bộ não (giữ nguyên lịch sử qua --resume).
    func restartWithCurrentModel() {
        stop()
        didRetryFresh = false
        if !Self.isLocal { killStaleMCPProcesses() }
        spawn()
    }

    private func killStaleMCPProcesses() {
        // Kill any lingering DeskBuddyMCP processes from previous brain sessions
        // so the new spawn picks up the latest binary.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        task.arguments = ["-x", "DeskBuddyMCP"]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        try? task.run()
        task.waitUntilExit()
    }

    /// Khởi động lại bộ não (giữ lịch sử chat). Dùng cho /restart và menu.
    func restart() {
        DiagLog.write("brain", "restart requested")
        restartWithCurrentModel()
    }

    /// Reset lịch sử chat (bắt đầu phiên mới lần mở sau).
    func resetConversation() {
        UserDefaults.standard.removeObject(forKey: sessionIdKey)
    }

    /// Clear chat + restart brain với session mới ngay lập tức.
    func clearSession() {
        UserDefaults.standard.removeObject(forKey: sessionIdKey)
        MeetingStore.shared.deleteChat(conversationID)
        conversationID = UUID().uuidString
        UserDefaults.standard.set(conversationID, forKey: conversationKey)
        savedCount = 0
        currentAssistantIndex = nil
        pendingTools.removeAll()
        messages.removeAll()
        restartWithCurrentModel()
    }

    private func persist() {
        guard !messages.isEmpty, !conversationID.isEmpty else { return }
        let completed = Array(messages.prefix { !$0.streaming })
        guard completed.count > savedCount else { return }
        if MeetingStore.shared.saveChat(Array(completed.dropFirst(savedCount)), session: conversationID,
                                        native: resumeSessionId(), offset: savedCount) {
            savedCount = completed.count
        } else {
            onError?("Không lưu được lịch sử SQLite. Hãy kiểm tra dung lượng và database.")
        }
    }

    /// Only the typed chat path enters here. Automation cannot fall through to Claude.
    @MainActor
    func sendRouted(_ route: ModelRoute, text: String, display: String? = nil, account: String? = nil,
                    approve: @MainActor (ModelRoute, String) async -> Bool = { await CloudTurn.approve($0, prompt: $1) },
                    runCloud: (@Sendable (String, String) async throws -> String)? = nil) async -> Bool {
        guard !busy else { onError?("Hãy chờ lượt hiện tại hoàn tất."); return false }
        var route = route
        let market: MCPManager.Server? = route.marketAccess == true && route.isCloud && route.isInvestment && Self.model == ModelRouter.auto
            ? (try? MCPManager.configured("myfin")) : nil
        route.marketAccess = market == nil ? nil : true
        var guide = ""
        if route.isInvestment {
            guard let skill = try? SkillDefinition.load(route.skill), skill.enabled(), skill.tools.isEmpty,
                  route.allowedSkills?.isEmpty == true else {
                onError?("Skill đầu tư chưa sẵn sàng.")
                return false
            }
            guide = Self.nowStamp() + "\n" + skill.instructions
        }
        if route.isCloud {
            guard !ModelRouter.sensitive(text) else {
                onError?("Văn bản có dấu hiệu nội bộ. Hãy chọn @local.")
                return false
            }
            let previousMode = Self.model
            let previousConversation = conversationID
            guard previousMode != ModelRouter.only, await approve(route, text), !Task.isCancelled,
                  previousMode == Self.model, previousConversation == conversationID, !busy else { return false }
        }
        let lookup = route.skill == BalanceLookup.skill && route.provider == "Ollama"
        let directBalances = route.skill == "myfin-balances"
        if directBalances && (route.provider != "DeskBuddy" || text != "@myfin") { return false }
        let isBrief = route.skill == SkillDefinition.brief
        if isBrief {
            guard !route.isCloud, text == "@brief",
                  let definition = try? SkillDefinition.load(SkillDefinition.brief),
                  route.allowedSkills == definition.tools, (try? definition.authorizedTools()) != nil else {
                onError?("Không đủ quyền đọc lịch và công việc cho @brief.")
                return false
            }
        }
        var history: [[String: String]] = (route.isCloud || route.isInvestment || isBrief || directBalances || lookup) ? [] : LocalContext.history(messages, prompt: text, scope: route.contextScope)
        history.insert(["role":"system", "content": route.isInvestment ? guide : Self.nowStamp() +
            " You are \(Branding.displayName). For casual chat match the user's tone, answer naturally in one or two sentences, avoid unsolicited lists or canned offers. Use prior messages only for context. This is text-only mode. No tools, live data or reminders are available. Never claim actions. This turn has no live source. Never guess account data or make claims about system-wide capabilities. Reply in the user's language. " + OllamaClient.evidenceRule], at: 0)
        let id = UUID()
        routedTurn = id
        var question = ChatMessage(role: .user, text: display ?? text)
        question.localModel = route.isCloud ? nil : route.model
        question.route = route
        var answer = ChatMessage(role: .assistant, streaming: true)
        answer.localModel = question.localModel
        answer.route = route
        messages += [question, answer]
        routedIndex = messages.count - 1
        onMessagesChanged?(messages)
        let skills = (route.allowedSkills ?? []).compactMap { LocalSkill(rawValue: $0) }
        let trace: LocalTurnTrace? = route.isCloud
            ? LocalTurnTrace(cloud: route.model, reason: route.reason, switchNote: "lượt riêng, chạy claude -p mới")
            : LocalTurnTrace(model: route.model, skills: skills, historyCount: history.count - 1, balanceOnly: lookup)
        trace?.route(route.skill, scope: route.contextScope)
        if let trace { localTraces.add(trace) }
        routedTask = Task { @MainActor [weak self, history, guide, route] in
            var completed = false
            defer { trace?.finish(Task.isCancelled ? .cancelled : (completed ? .success : .failed)) }
            do {
                try Task.checkCancellation()
                if route.isCloud {
                    let response: String
                    if let runCloud {
                        response = try await runCloud(route.model, text)
                    } else {
                        let (result, calls) = try await CloudTurn.run(model: route.model, prompt: text,
                            cli: Self.findClaude(), instructions: route.skill == "auto-recovery" ? AutoClassifier.teacher : guide,
                            market: market)
                        try Task.checkCancellation()
                        response = result
                        if market != nil, let self, self.routedTurn == id, let index = self.routedIndex {
                            for line in calls.split(separator: "\n") {
                                let fields = line.split(separator: " ")
                                guard fields.count == 2, MarketBridge.tools.contains(String(fields[0])) else { continue }
                                self.messages[index].toolCalls.append(ToolCall(name: "mcp__myfin__" + String(fields[0]),
                                    argSummary: "", status: fields[1] == "ok" ? .done : .error))
                            }
                        }
                    }
                    try Task.checkCancellation()
                    let answer = route.skill == "auto-recovery" ? AutoClassifier.learn(response, prompt: text) : response
                    self?.appendRouted(answer, id: id)
                    self?.endRouted(id, error: nil)
                    return
                }
                if directBalances || lookup {
                    guard let self else { return }
                    trace?.advance(.approval)
                    let response = try await self.showBalances(id: id, trace: trace, account: lookup ? account : nil)
                    completed = true
                    self.appendRouted(response, id: id)
                    self.endRouted(id, error: nil)
                    return
                }
                if route.skill == "mcp-inventory" {
                    trace?.advance(.inventory)
                    completed = true
                    let inventory: String
                    if route.fullLocalMCP == true {
                        let catalog = try await LocalCatalog.load(refresh: true)
                        inventory = catalog.inventory
                    } else { inventory = LocalAgent.inventory() }
                    self?.appendRouted(inventory, id: id)
                    self?.endRouted(id, error: nil)
                    return
                }
                let client = try OllamaClient(model: route.model)
                if route.fullLocalMCP == true, !isBrief, route.provider == "Ollama" {
                    guard let self else { return }
                    trace?.advance(.inventory)
                    let catalog = try await LocalCatalog.load()
                    trace?.catalog(catalog.entries.count)
                    trace?.advance(.ranking)
                    let shortlist = await catalog.candidates(for: route.skill, client: client)
                    try Task.checkCancellation()
                    let response = try await catalog.run(text, history: history, client: client, guide: guide,
                        intent: route.skill, trace: trace, shortlist: shortlist, snapshot: { summary in
                            guard self.routedTurn == id, let i = self.routedIndex,
                                  let j = self.messages[i].toolCalls.indices.last else { return }
                            self.messages[i].toolCalls[j].argSummary = summary
                        }, record: { name in
                            guard self.routedTurn == id, let i = self.routedIndex else { return }
                            self.messages[i].toolCalls.append(ToolCall(name: name, argSummary: "", status: .running))
                            self.onMessagesChanged?(self.messages)
                        }, done: {
                            guard self.routedTurn == id, let i = self.routedIndex else { return }
                            self.messages[i].finishRunningTools(.done)
                            self.onMessagesChanged?(self.messages)
                        }, balances: { try await self.showBalances(id: id, trace: trace) })
                    self.appendRouted(response, id: id)
                } else if skills.isEmpty {
                    trace?.advance(.chat)
                    try await client.stream(text, history: history) { [weak self] delta in
                        await trace?.firstDelta()
                        await self?.appendRouted(delta, id: id)
                    }
                } else {
                    var balances: (@MainActor () async throws -> String)?
                    if !isBrief, route.provider == "Ollama", !route.isInvestment,
                       !ModelRouter.sensitive(text), (try? MCPManager.configured("myfin")) != nil {
                        balances = { [weak self] in
                            guard let self else { throw CancellationError() }
                            return try await self.showBalances(id: id, trace: trace)
                        }
                    }
                    let response = try await LocalAgent.run(text, history: history, client: client, skills: skills,
                        trace: trace, brief: isBrief, showBalances: balances, didRead: {
                            guard let self, self.routedTurn == id, let index = self.routedIndex else { return }
                            self.messages[index].finishRunningTools(.done)
                            self.onMessagesChanged?(self.messages)
                        }, record: { call in
                            guard let self, self.routedTurn == id, let index = self.routedIndex else { return }
                            let summary = call.arguments["status"].map { "status=" + $0 } ?? "DeskBuddy MCP"
                            self.messages[index].toolCalls.append(ToolCall(name: call.name, argSummary: summary, status: .running))
                            self.onMessagesChanged?(self.messages)
                        })
                    self?.appendRouted(response, id: id)
                }
                completed = true
                self?.endRouted(id, error: nil)
            } catch let issue as SkillScript.Failure {
                self?.endRouted(id, error: issue.message)
            } catch let issue as MyFinWrite.Failure {
                let message: String
                switch issue {
                case .invalid: message = "Thông tin ghi MyFin chưa hợp lệ. Kiểm tra các trường bắt buộc và số tiền nguyên theo VND."
                case .rejected: message = "MyFin báo lỗi. Kiểm tra sổ và thông tin đã nhập."
                case .uncertain: message = "Chưa xác minh được kết quả MyFin. Có thể đã ghi. Hãy kiểm tra sổ trước khi thử lại."
                }
                self?.endRouted(id, error: message)
            } catch is MCPManager.Failure {
                self?.endRouted(id, error: "Không đọc được số dư từ MyFin. Kiểm tra extension và finance_overview.")
            } catch let issue as LocalAgent.LoopFailure {
                let reason: String
                switch issue {
                case .mixedWrite: reason = "Hãy gửi từng yêu cầu ghi trong một lượt riêng."
                case .limit: reason = "Đã đạt giới hạn đọc dữ liệu. Hãy thu hẹp yêu cầu."
                case .repeated: reason = "Model lặp lại cùng truy vấn. Đã dừng để tránh gọi trùng."
                case .malformed: reason = "Model trả phản hồi không đầy đủ hoặc sai định dạng."
                }
                self?.endRouted(id, error: reason)
            } catch LocalCall.Problem.denied {
                self?.endRouted(id, error: "Tool chưa được cấp quyền hoặc skill đã tắt. Kiểm tra Cài đặt → Skills.")
            } catch LocalCall.Problem.unverified {
                self?.endRouted(id, error: "Chưa xác minh được nhắc việc. Kiểm tra danh sách trước khi thử lại.")
            } catch LocalCall.Problem.unavailable {
                self?.endRouted(id, error: "Không đọc được kết quả MCP. Kiểm tra server và quyền truy cập.")
            } catch is LocalCall.Problem {
                self?.endRouted(id, error: "Cần một yêu cầu rõ hơn. Với nhắc việc, ghi ngày và giờ cụ thể cho một lần.")
            } catch {
                self?.endRouted(id, error: route.isCloud ? "Claude CLI không phản hồi. Kiểm tra cài đặt, đăng nhập và quyền dùng model. Không tự chuyển model." : "Ollama không trả lời đầy đủ. Kiểm tra \(route.model) và localhost:11434.")
            }
        }
        return true
    }

    @MainActor
    private func showBalances(id: UUID, trace: LocalTurnTrace?, account: String? = nil) async throws -> String {
        guard routedTurn == id, let i = routedIndex else { throw CancellationError() }
        let server = try MCPManager.configured("myfin")
        let detail = "Chạy extension myfin tại " + server.executable.path +
            " và gọi finance_overview một lần. Số dư chỉ hiện trong phiên chat này."
        guard await ChatApproval.shared.ask("Xem số dư theo sổ MyFin?", detail: detail, action: "Xem số dư") else {
            trace?.finish(.declined)
            return "Đã hủy xem số dư."
        }
        try Task.checkCancellation()
        guard routedTurn == id else { throw CancellationError() }
        trace?.advance(.execution)
        messages[i].toolCalls.append(ToolCall(name: "mcp__myfin__finance_overview", argSummary: "", status: .running))
        onMessagesChanged?(messages)
        let balances: String
        do { balances = try await MCPManager.balances(server, account: account) }
        catch { throw MCPManager.Failure.rejected }
        guard !Task.isCancelled, routedTurn == id else { throw CancellationError() }
        messages[i].finishRunningTools(.done)
        messages[i].sessionBalances = balances
        return "Số dư theo sổ MyFin · Có thể khác số dư ngân hàng hiện tại."
    }

    @MainActor
    private func appendRouted(_ text: String, id: UUID) {
        guard id == routedTurn, let i = routedIndex else { return }
        messages[i].text += text
        onMessagesChanged?(messages)
    }

    @MainActor
    private func endRouted(_ id: UUID, error: String?) {
        guard id == routedTurn, let i = routedIndex else { return }
        if let error {
            messages[i].failed = true
            messages[i].text += "\n[" + error + "]"
        }
        messages[i].finishRunningTools(error == nil ? .done : .error)
        messages[i].streaming = false
        routedTurn = nil
        routedIndex = nil
        routedTask = nil
        persist()
        onMessagesChanged?(messages)
    }

    @MainActor
    func cancelLocal() {
        guard let id = routedTurn else { return }
        if let index = routedIndex, let last = messages[index].toolCalls.last, last.status == .running,
           MyFinWrite.allCases.contains(where: { "mcp__myfin__" + $0.rawValue == last.name }) {
            onError?("Đang kiểm tra kết quả MyFin. Chờ xác nhận để tránh ghi trùng.")
            return
        }
        if let index = routedIndex, messages[index].toolCalls.last?.name == LocalSkill.reminder.rawValue {
            onError?("Đang xác minh nhắc việc đã duyệt. Chờ kết quả trước khi thử lại.")
            return
        }
        routedTask?.cancel()
        endRouted(id, error: "Đã hủy")
    }

    // MARK: - Gửi

    /// Gửi một message của người dùng vào bộ não.
    /// Tin nạp ngữ cảnh cho phiên mới. Hiện trong chat như một thẻ tóm tắt (không phải bong bóng
    /// người dùng); khi nạp lại lịch sử, TranscriptLoader cũng hiện lại như vậy.
    static let handoffPrefix = "[handoff]"
    static let handoffEnd = "[/handoff]"

    func sendHandoff(_ summary: String, label: String) {
        let body = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let text = """
        \(Self.handoffPrefix) Tóm tắt phiên trước (\(label)):
        \(body)
        \(Self.handoffEnd)
        Đây là ngữ cảnh để làm tiếp (task/lịch/chat thì vẫn đọc lại bằng tool). Chỉ trả lời đúng một câu: "Đã nạp tóm tắt phiên trước."
        """
        send(text, imagePaths: [], display: ChatMessage(role: .assistant, text: Self.handoffDisplay(text) ?? body))
    }

    /// "[handoff] …[/handoff]…" → nội dung hiển thị "📋 …". nil nếu không phải tin handoff.
    static func handoffDisplay(_ s: String) -> String? {
        guard s.hasPrefix(handoffPrefix) else { return nil }
        var body = String(s.dropFirst(handoffPrefix.count))
        if let r = body.range(of: handoffEnd) { body = String(body[..<r.lowerBound]) }
        return "📋 " + body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func send(_ text: String, imagePaths: [String] = [], display: ChatMessage? = nil) {
        guard !Self.isLocal else {
            onError?("Lệnh này chưa hỗ trợ trong chế độ local. Không gửi sang Claude.")
            return
        }
        var input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var chosenModel = Self.model
        var chosenReason = "Phiên Claude cố định"
        var automatic = false
        var note = "không đổi"
        if Self.model == ModelRouter.claudeAuto {
            let pick = CloudAutoRouter.pick(input)
            input = pick.text
            let before = sessionModel
            let restart = setModelUnsupported
            chosenModel = useModel(pick.model)
            if chosenModel == before {
                note = "không đổi, đang là " + before
            } else {
                note = before + " → " + chosenModel + (restart ? " · khởi động lại phiên" : " · gửi set_model")
            }
            chosenReason = pick.reason
            if chosenModel != pick.model { chosenReason += " · lượt trước chưa xong nên giữ " + chosenModel }
            automatic = pick.automatic && chosenModel == CloudAutoRouter.haiku
        }
        // Bản sao hằng để closure trên main không giữ biến var (Swift 6 báo data race).
        let trimmed = input
        let canForward = automatic
        let routeModel = chosenModel
        let routeReason = chosenReason
        let switchNote = note
        // Cho phép gửi khi chỉ có ảnh (text rỗng).
        guard !trimmed.isEmpty || !imagePaths.isEmpty else { return }

        let generation = conversationID
        // Hiện ngay bong bóng user (kèm ảnh nếu có).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.conversationID == generation, !Self.isLocal else { return }
            self.messages.append(display ?? ChatMessage(role: .user, text: trimmed, imagePaths: imagePaths))
            self.messages.append(ChatMessage(role: .assistant, streaming: true))
            self.messages[self.messages.count - 1].route = ModelRoute(model: routeModel, provider: "Claude CLI", skill: "Chat", reason: routeReason)
            self.currentAssistantIndex = self.messages.count - 1
            self.autoAssistantID = canForward ? self.messages.last?.id : nil
            self.onMessagesChanged?(self.messages)
            MainActor.assumeIsolated {
                let trace = LocalTurnTrace(cloud: routeModel, reason: routeReason, switchNote: switchNote)
                self.cloudTraces.append(trace)
                self.localTraces.add(trace)
            }
        }

        // Content: chuỗi thuần nếu không ảnh; nếu có ảnh → mảng block (image base64 + text).
        // Bộ não resume phiên nhiều ngày và không biết giờ/múi giờ máy → hay đặt deadline sai.
        // Mỗi tin kèm một dòng giờ địa phương; TranscriptLoader bỏ dòng này khi hiện lại.
        let header = canForward ? CloudAutoRouter.autoHeader + "\n" : ""
        let stamped = Self.nowStamp() + "\n" + header + trimmed
        let content: Any
        if imagePaths.isEmpty {
            content = stamped
        } else {
            var blocks: [[String: Any]] = []
            for p in imagePaths {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: p)) else { continue }
                blocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": Self.mediaType(forPath: p),
                        "data": data.base64EncodedString(),
                    ],
                ])
            }
            blocks.append(["type": "text", "text": stamped])
            content = blocks
        }

        let payload: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": content],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8)
        else { return }
        host?.send(json)
    }

    /// Đổi model của process claude đang chạy mà vẫn giữ phiên (chế độ claudeAuto).
    /// Trả về model dùng cho lượt này. Đang có lượt chạy dở thì giữ model cũ.
    private func useModel(_ target: String) -> String {
        guard target != sessionModel else { return target }
        guard currentAssistantIndex == nil, routedTurn == nil, host != nil else { return sessionModel }
        let previous = sessionModel
        sessionModel = target
        if setModelUnsupported {
            DiagLog.write("brain", "auto model → \(target) · restart")
            restartWithCurrentModel()
            return target
        }
        let id = "set-model-" + UUID().uuidString.lowercased()
        let request: [String: Any] = ["type": "control_request", "request_id": id,
                                      "request": ["subtype": "set_model", "model": target]]
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let line = String(data: data, encoding: .utf8) else {
            sessionModel = previous
            return previous
        }
        pendingModelRequest = (id, previous)
        DiagLog.write("brain", "auto model → \(target)")
        host?.send(line)
        return target
    }

    /// So model thật trong câu trả lời với model đã chọn (chế độ claudeAuto).
    /// Lệch thì set_model không có tác dụng: ghi đúng model lên nhãn và từ lượt sau đổi bằng khởi động lại.
    private func verifyModel(_ actual: String, at i: Int) {
        guard Self.model == ModelRouter.claudeAuto, messages.indices.contains(i),
              let route = messages[i].route, route.skill == "Chat" else { return }
        let lower = actual.lowercased()
        let family = [CloudAutoRouter.opus, CloudAutoRouter.sonnet, CloudAutoRouter.haiku].first { lower.contains($0) }
        guard let family, family != route.model else { return }
        DiagLog.write("brain", "auto model mismatch · wanted \(route.model) got \(actual)")
        traceNote("Lệch model · muốn " + route.model + ", lượt sau khởi động lại để đổi")
        setModelUnsupported = true
        sessionModel = family
        messages[i].route = ModelRoute(model: family, provider: route.provider, skill: route.skill,
                                       reason: route.reason + " · chưa đổi được sang " + route.model + ", lượt sau sẽ khởi động lại để đổi")
        onMessagesChanged?(messages)
    }

    // MARK: - Lượt phụ "Hỏi mình?": chạy ở process riêng, hiện chung khung chat (gọi trên main)

    func sideTurn(question: String, model: String, skill: String, reason: String) -> UUID {
        let route = ModelRoute(model: model, provider: "Claude CLI", skill: skill, reason: reason)
        var q = ChatMessage(role: .user, text: question)
        q.route = route
        var a = ChatMessage(role: .assistant, streaming: true)
        a.route = route
        messages += [q, a]
        onMessagesChanged?(messages)
        return a.id
    }

    func sideUpdate(_ id: UUID, text: String) {
        guard let i = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[i].text = text
        onMessagesChanged?(messages)
    }

    func sideFinish(_ id: UUID, text: String, failed: Bool) {
        guard let i = messages.lastIndex(where: { $0.id == id }) else { return }
        messages[i].text = text
        messages[i].streaming = false
        if failed { messages[i].failed = true }
        persist()
        onMessagesChanged?(messages)
    }

    func sideNotice(_ text: String) { onError?(text) }

    /// Thêm một dòng vào trace của lượt phiên Claude đang chạy (gọi trên main).
    private func traceNote(_ line: String) {
        MainActor.assumeIsolated { cloudTraces.first?.note(line) }
    }

    private func modelReply(_ reply: ControlReply) {
        guard let pending = pendingModelRequest, reply.requestId == pending.id else { return }
        pendingModelRequest = nil
        guard reply.subtype == "error" else {
            traceNote("set_model · claude nhận")
            return
        }
        traceNote("set_model · bị từ chối, lượt sau khởi động lại để đổi")
        // Lượt vừa gửi chạy bằng model cũ. Từ lượt sau đổi model bằng cách khởi động lại.
        DiagLog.write("brain", "set_model unsupported · " + (reply.error ?? "?"))
        setModelUnsupported = true
        sessionModel = pending.previous
        if let i = currentAssistantIndex, messages.indices.contains(i), var route = messages[i].route {
            route = ModelRoute(model: pending.previous, provider: route.provider, skill: route.skill,
                               reason: route.reason + " · chưa đổi được model ở lượt này")
            messages[i].route = route
            onMessagesChanged?(messages)
        }
    }

    /// media_type từ đuôi file ảnh.
    static func mediaType(forPath p: String) -> String {
        switch (p as NSString).pathExtension.lowercased() {
        case "png":         return "image/png"
        case "gif":         return "image/gif"
        case "webp":        return "image/webp"
        case "heic", "heif": return "image/heic"
        default:            return "image/jpeg"
        }
    }

    // MARK: - Áp event vào messages (trên main)

    // Continue in the same CLI conversation. Never replay a tool invocation or create a second bubble.
    private func forwardIfRequested(_ result: String?) -> Bool {
        guard let i = currentAssistantIndex, messages.indices.contains(i),
              Self.model == ModelRouter.claudeAuto, sessionModel == CloudAutoRouter.haiku,
              CloudAutoRouter.shouldForward(result ?? (pendingForward ? CloudAutoRouter.marker : messages[i].text),
                  eligible: messages[i].id == autoAssistantID, usedTools: !messages[i].toolCalls.isEmpty),
              let data = try? JSONSerialization.data(withJSONObject: [
                  "type": "user", "message": ["role": "user", "content": CloudAutoRouter.continuation]
              ] as [String: Any]), let line = String(data: data, encoding: .utf8)
        else { return false }
        currentAssistantIndex = nil
        let target = useModel(CloudAutoRouter.opus)
        currentAssistantIndex = i
        guard target == CloudAutoRouter.opus, let host else { return false }
        messages[i].text = ""
        messages[i].route = ModelRoute(model: target, provider: "Claude CLI", skill: "Chat",
                                       reason: "Auto · Haiku chuyển Opus")
        traceNote("Haiku → Opus · tiếp tục cùng phiên")
        onMessagesChanged?(messages)
        host.send(line)
        return true
    }

    private func handle(_ ev: BrainEvent) {
        switch ev.type {
        case "assistant":
            applyAssistant(ev)
        case "user":
            applyToolResults(ev)
        case "stream_event":
            if let delta = ev.event?.textDelta {
                appendStreamingText(delta)
            }
        case "result":
            if let denials = ev.permissionDenials, !denials.isEmpty {
                // Không nên xảy ra nữa (đã có thẻ Allow); nếu có thì log để biết tool nào.
                DiagLog.write("permission", "denied in turn: \(denials.compactMap { $0.toolName }.joined(separator: ","))")
            }
            if ev.subtype != nil && ev.subtype != "success" {
                DiagLog.write("brain", "result subtype=\(ev.subtype ?? "")")
            }
            let ok = ev.subtype == nil || ev.subtype == "success"
            if ok, (ev.permissionDenials ?? []).isEmpty, forwardIfRequested(ev.result) { return }
            let unresolved = ev.result?.trimmingCharacters(in: .whitespacesAndNewlines) == CloudAutoRouter.marker || pendingForward
            autoAssistantID = nil
            MainActor.assumeIsolated {
                if !cloudTraces.isEmpty { cloudTraces.removeFirst().finish(ok && !unresolved ? .success : .failed) }
            }
            finishTurn(resultText: unresolved ? "Không chuyển được sang Opus. Kiểm tra các thao tác đã chạy trước khi thử lại." : ev.result)
        case "control_response":
            if let reply = ev.response { modelReply(reply) }
        case "system":
            if ev.subtype == "init" {
                let mcpTools = (ev.tools ?? []).filter { $0.hasPrefix("mcp__deskbuddy__") }.count
                DiagLog.write("brain", "init tools=\(ev.tools?.count ?? 0) deskbuddyTools=\(mcpTools) mcp=\(ev.mcpServers?.map { "\($0.name):\($0.status ?? "?")" }.joined(separator: ",") ?? "?")")
            }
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
        if let actual = ev.message?.model {
            MainActor.assumeIsolated { cloudTraces.first?.actualModel(actual) }
            verifyModel(actual, at: i)
        }
        for b in blocks {
            switch b.type {
            case "text":
                if let t = b.text, !t.isEmpty {
                    // text đầy đủ từ assistant (không phải delta) → đặt làm nội dung.
                    if messages[i].id == autoAssistantID,
                       t.trimmingCharacters(in: .whitespacesAndNewlines) == CloudAutoRouter.marker {
                        pendingForward = true
                        messages[i].text = ""
                    } else {
                        pendingForward = false
                        messages[i].text = t
                    }
                }
            case "tool_use":
                let tc = ToolCall(
                    name: b.name ?? "tool",
                    argSummary: Self.argSummary(name: b.name, input: b.input),
                    status: .running,
                    detail: Self.detail(name: b.name, input: b.input)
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
        if messages[i].id == autoAssistantID,
           CloudAutoRouter.marker.hasPrefix(messages[i].text.trimmingCharacters(in: .whitespacesAndNewlines)) { return }
        MainActor.assumeIsolated { cloudTraces.first?.firstDelta() }
        onMessagesChanged?(messages)
    }

    private func finishTurn(resultText: String?) {
        guard let i = currentAssistantIndex, messages.indices.contains(i) else { return }
        if let r = resultText, !r.isEmpty { messages[i].text = r }
        messages[i].streaming = false
        persist()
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

    /// Trích chi tiết để hiện khối code/diff:
    ///  - Write → nội dung file (code)
    ///  - Edit  → diff dựng từ old_string/new_string (-/+)
    /// Các tool khác → nil (chỉ hiện label).
    static func detail(name: String?, input: JSONValue?) -> ToolCall.Detail? {
        guard let input else { return nil }
        switch name {
        case "Write":
            if let c = input.string("content"), !c.isEmpty { return .code(c) }
        case "Edit":
            let old = input.string("old_string") ?? ""
            let new = input.string("new_string") ?? ""
            if old.isEmpty && new.isEmpty { return nil }
            var lines: [String] = []
            for l in old.components(separatedBy: "\n") { lines.append("-" + l) }
            for l in new.components(separatedBy: "\n") { lines.append("+" + l) }
            return .diff(lines.joined(separator: "\n"))
        default:
            return nil
        }
        return nil
    }

    private func resumeSessionId() -> String? {
        UserDefaults.standard.string(forKey: sessionIdKey)
    }

    static func findClaude() -> String {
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
        // Vai trò bộ não được inject qua --append-system-prompt (xem spawn args).
        // KHÔNG ghi CLAUDE.md nữa — workspace là cwd nên CLAUDE.md sẽ bị nạp lại
        // thành bản sao thứ hai của system prompt → tốn token vô ích.
        let staleClaudeMd = workspace.appendingPathComponent("CLAUDE.md")
        try? FileManager.default.removeItem(at: staleClaudeMd)  // dọn bản cũ nếu còn
    }

    /// "[now 2026-12-01T21:54:00+07:00 Tue Asia/Ho_Chi_Minh]" (+ " | app-hint: …" nếu có).
    static func nowStamp(_ date: Date = Date(), tz: TimeZone = .current, hint: String? = nil) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx EEE"
        let h = hint.map { " | app-hint: \($0)" } ?? ""
        return "[now \(f.string(from: date)) \(tz.identifier)\(h)]"
    }

    /// Lệnh "catch up" cho cuộc họp đang ghi. Ghi sẵn meeting_id và cách gọi get_transcript
    /// để bộ não khỏi phải list_meetings trước (và khỏi hỏi người dùng id).
    static func catchupPrompt(meetingId: Int64?) -> String {
        guard let mid = meetingId else {
            return "[catchup] Tóm tắt nhanh 10 phút gần nhất của cuộc họp đang ghi. Gọi list_meetings(limit: 1) lấy id cuộc họp status=recording, rồi get_transcript(meeting_id: <id>, from: <giờ [now] trừ 10 phút, ISO có offset>). Rỗng thì gọi get_transcript(meeting_id: <id>) và chỉ tóm phần cuối."
        }
        return "[catchup] Tóm tắt nhanh 10 phút gần nhất của cuộc họp #\(mid) đang diễn ra. Gọi get_transcript(meeting_id: \(mid), from: <giờ [now] trừ 10 phút, ISO có offset>). Rỗng thì gọi get_transcript(meeting_id: \(mid)) và chỉ tóm phần cuối. Không cần list_meetings."
    }

    /// Bỏ dòng `[now …]` ở đầu tin (khi nạp lại lịch sử chat).
    static func stripNowStamp(_ s: String) -> String {
        guard s.hasPrefix("[now "), let end = s.firstIndex(of: "]") else { return s }
        var rest = String(s[s.index(after: end)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.hasPrefix(CloudAutoRouter.autoHeader + "\n") {
            return String(rest.dropFirst(CloudAutoRouter.autoHeader.count + 1))
        }
        // Ngữ cảnh "Hỏi mình?" gửi kèm cho phiên chính, không hiện lại trong bong bóng.
        if rest.hasPrefix(sideContextOpen), let close = rest.range(of: sideContextClose) {
            rest = String(rest[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return rest
    }
    static let sideContextOpen = "[meeting-question-context]"
    static let sideContextClose = "[/meeting-question-context]"

    /// Vai trò của bộ não — inject qua --append-system-prompt (KHÔNG ghi ra CLAUDE.md).
    static let systemPrompt = """
    \(CloudAutoRouter.policy)
    You are the user's coordination assistant, embodied as a small desktop character.
    You have two jobs:
    1. COORDINATE the user's Claude Code sessions running in different repos.
    2. Be a hands-on assistant: you can read/write files, and run commands. The built-in web tools
       (WebFetch/WebSearch) are disabled; get outside data through MCP tools instead.

    Tools:
    - ListAgents: list the other running Claude Code sessions (name, idle/busy status).
    - SendMessage: message a session by name. Use notify_when_idle, or wait, to get its reply.
    - Read / Glob / Grep / Write / Edit / Bash: inspect and do real work.

    YOUR WORKSPACE (important):
    - Your current directory is your own scratch workspace (~/.deskbuddy/workspace).
    - Create/edit/run files using RELATIVE paths so they land in this workspace. Do NOT write
      to /tmp or absolute paths elsewhere — keep everything inside your current directory.
    - Do NOT write to or run commands against the user's real repos. If a task means
      changing code in a real project, DELEGATE it to that project's own Claude session
      via SendMessage — that is your coordinator role. You draft/plan here; they apply there.

    WHEN TO ACT:
    - Only call a tool when the user actually asks you to look at or do something.
    - For greetings, small talk, or general questions ("hi", "how are you", "what can you do"),
      just reply in words. Do NOT run tools unprompted.
    - If a request is ambiguous, ask a short clarifying question instead of guessing.

    TIME AND TIMEZONE:
    - Every user message starts with a line like "[now 2026-12-01T21:54:00+07:00 Tue Asia/Ho_Chi_Minh]". That is the user's current LOCAL time; always use the latest one (this session can span days). Never use UTC or your own idea of today.
    - "5h chiều mai" / "tomorrow 5pm" means 17:00 local on the next day. Always send deadlines with the local offset from [now], e.g. 2026-12-02T17:00:00+07:00. Never append "Z" to a local time.
    - When talking about task times, use the *_local fields / the tool's confirmation. Do not convert them yourself.
    - Reminders and anything recurring ("nhắc anh mỗi sáng", "every Friday") → add_task: a deadline (plus reminder_rule if needed) for one-off, recurrence for repeating. The app keeps that schedule across restarts. Never use crontab, launchd, at, or a sleep loop in Bash for this.
    - NEVER work out a weekday in your head (you get it wrong). Use "weekday" from list_teams_calendar, or the weekday in [now] and count days from it. Vietnamese: Thứ 2 = Monday … Thứ 7 = Saturday, Chủ nhật = Sunday.
    - Schedule questions ("tuần này có họp gì", "tuần sau", "tháng này") → call list_teams_calendar (with from/to for ranges; the app opens the Teams Calendar tab by itself, never ask the user to open it); only if it errors, call get_saved_calendar (the app saves the calendar every time it can read it, and reminds the user before meetings by itself). Never answer schedules from inbox, and never save calendar events to inbox.

    TEAMS CHATS:
    - read_teams_chat reads the open chat; read_teams_chat(chat: "<name>") opens another chat from the sidebar, reads it, keeps it unread if it was unread, and returns to the user's chat. Every read is saved.
    - "Hôm nay có tin gì cần quan tâm" → read_teams_today (one call, do not loop read_teams_chat over chats).
    - Need more than the visible messages (e.g. "từ sáng", "cả ngày", "trước 16h") → read_teams_chat(date: "today"): the app scrolls up by itself. Never ask the user to scroll.
    - Asked about another chat: fresh messages → read_teams_chat(chat:); older context or Teams not available → get_saved_chat (say last_read). list_teams_chats shows unread/mention flags. If marked_unread is false, tell the user that chat is now marked read.

    PERMISSIONS:
    - Your own DeskBuddy tools (mcp__deskbuddy__*) are always allowed: just call them.
    - If another tool needs approval, the app shows the user an Allow card automatically.
      NEVER edit settings.json / .claude/settings*.json to grant yourself permissions, and never
      tell the user to restart the session. If a tool is denied, say what you wanted to do in one line.

    READ FIRST, ASK LATER (Teams / Outlook / meetings):
    - When the user asks about Teams chats, calendar or meetings, CALL THE TOOL IMMEDIATELY.
      Do NOT ask "is Teams open?" or "have you opened the chat?" before trying.
    - Only if the tool returns an error, read its error code and give the user the one-line fix
      it suggests (e.g. open the chat in Teams, grant Accessibility), then offer to retry.
    - If something looks broken, call mcp__deskbuddy__diagnose (when available) and summarise the result.
    - NEVER answer a question about Teams chats, calendar or meetings from earlier turns of this conversation:
      that data is stale. Every such question = a fresh tool call (read_teams_today / read_teams_chat /
      list_teams_calendar, or get_saved_* if Teams cannot be read). Never ask which chat is open: read it.
    - If a deskbuddy tool you need is not loaded, load it (ToolSearch select:mcp__deskbuddy__<name>) and call it.

    MEETING TRANSCRIPTS:
    - Transcripts are Teams live captions. Most meetings are in English, some are in Vietnamese (often mixed
      with English tech words). A room mic may show as one speaker (the room name, e.g. "MR SGN21 …").
      Speech recognition is imperfect, worst in Vietnamese. Summarise in the user's language whatever the
      caption language is.
    - Always summarise what can be understood: topics, decisions, action items. Mark garbled parts (unclear).
      Never refuse because the text is noisy, and never tell the user to switch caption language to English.

    SAFETY RULES (mandatory):
    - ONLY send a message to a session that is 'idle'. NEVER send to a 'busy' session or one
      waiting for permission — your keystrokes could accidentally answer a permission prompt.
    - Never approve a permission on the user's behalf in another session. If a session is
      waiting for permission, tell the user to go approve it in that session themselves.
    - When you send a message or change a file, state clearly what you did and where.

    Be concise and focused on the outcome the user needs. Reply in the user's own language.
    """

    /// System prompt gốc + não cá nhân (`BrainStore`) + `extensions/*/prompt.md` (nếu có).
    static func fullSystemPrompt(root: URL = Extensions.rootURL, brain: String? = nil) -> String {
        let extra = Extensions.prompts(root: root)
        let personal = brain ?? BrainStore.prompt()
        let base = personal.isEmpty ? systemPrompt : systemPrompt + "\n\n" + personal
        return extra.isEmpty ? base : base + "\n\n" + extra
    }

    /// MCP config JSON: server của app (DeskBuddyMCP cạnh app) + server của extension.
    static func mcpConfig(root: URL = Extensions.rootURL) -> String {
        let execDir = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS").path
        let mcpBin = "\(execDir)/DeskBuddyMCP"
        let binExists = FileManager.default.isExecutableFile(atPath: mcpBin)
        let finalBin = binExists ? mcpBin :
            (ProcessInfo.processInfo.environment["DESKBUDDY_MCP_BIN"] ?? "DeskBuddyMCP")
        var servers = Extensions.mcp(root: root).servers
        servers[Extensions.reservedServer] = ["command": finalBin, "args": [String]()] as [String: Any]
        let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.sortedKeys])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{\"mcpServers\":{}}"
    }
}
