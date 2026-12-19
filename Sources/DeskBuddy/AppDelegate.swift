import AppKit
import SwiftUI
import ApplicationServices
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private let monitor = StatusMonitor()
    private let permissions = PermissionWatcher()
    private let brain = BrainSession()
    private lazy var meetingQuestion = MeetingQuestion(brain: brain)
    private let preloader = OllamaPreloader()
    private let tokenReporter = TokenReporter.shared
    private let busyLight = BusyLightLink()

    private var panel: MascotPanel!
    private var traceWindow: LocalTraceWindow?
    private var ollamaWindow: NSWindow?
    private var statusItem: NSStatusItem!
    private var chatPanel: ChatPanel?
    private var reminderScheduler: ReminderScheduler!
    private var extensionNotifier: ExtensionNotifier!
    private var behaviorEngine: BehaviorEngine!

    private var lastMood: MascotMood = .noSession
    private var previousSessionStates: [String: SessionState] = [:]
    private var meetingMonitor: MeetingMonitor!
    private var calendarRefreshTimer: Timer?

    /// ⌥Space — toggle chat panel from any app.
    private var toggleHotkey: GlobalHotkey!
    private var recordHotkey: GlobalHotkey!
    private var catchupHotkey: GlobalHotkey!
    private var questionHotkey: GlobalHotkey!

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiagLog.pruneOld(days: 7)
        DispatchQueue.global(qos: .utility).async { MeetingStore.shared.purgeOldTranscripts() }
        // DECISIONS §2: ~/.deskbuddy không được nằm trong thư mục đồng bộ cloud.
        let dataDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy").path
        if let provider = Diagnostics.cloudSyncProvider(for: dataDir) {
            DiagLog.write("app", "WARNING data dir inside \(provider)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                self.model.showBubble("⚠️ ~/.deskbuddy đang nằm trong \(provider). Hãy chuyển ra ngoài thư mục đồng bộ cloud.", sticky: true)
            }
        }
        DiagLog.write("app", "launch version=\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") build=\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") macOS=\(ProcessInfo.processInfo.operatingSystemVersionString) ax=\(AXIsProcessTrusted())")
        // Request Accessibility permission (cần để đọc Teams captions + chat)
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        // Unix socket server — MCP gọi app (DECISIONS §3). Handler AX chạy trên AXService.queue.
        AppSocketServer.shared.register("teams.readChat", deadline: 15) { params in
            if let chat = params["chat"] as? String, !chat.isEmpty {
                return try TeamsReader.openAndReadChat(chat, date: params["date"] as? String, limit: params["limit"] as? Int,
                                                       keepUnread: params["keep_unread"] as? Bool ?? true)
            }
            return try TeamsReader.readChat(date: params["date"] as? String, limit: params["limit"] as? Int)
        }
        AppSocketServer.shared.register("teams.readToday", deadline: 60) { params in
            try TeamsReader.readChatsSince(params["since"] as? String,
                                           skip: Set(params["skip"] as? [String] ?? []),
                                           includeMuted: params["include_muted"] as? Bool ?? false)
        }
        AppSocketServer.shared.register("teams.listChats") { params in
            try TeamsReader.listChats(filter: params["filter"] as? String, limit: params["limit"] as? Int)
        }
        AppSocketServer.shared.register("teams.listCalendar", deadline: 60) { params in
            try TeamsReader.calendar(date: params["date"] as? String,
                                     from: params["from"] as? String, to: params["to"] as? String)
        }
        AppSocketServer.shared.register("teams.debug") { _ in
            TeamsReader.debugInfo()
        }
        AppSocketServer.shared.register("teams.find") { params in
            try TeamsReader.find(query: params["query"] as? String ?? "")
        }
        AppSocketServer.shared.register("teams.snapshot") { params in
            try TeamsReader.snapshot(includeText: params["include_text"] as? Bool ?? false)
        }
        AppSocketServer.shared.registerWaiting("diag.run", timeout: 30) { _ in
            Diagnostics.runChecks().map { $0.asDict }
        }
        // Hỏi quyền cho bộ não (--permission-prompt-tool → MCP → socket). Không dùng AX,
        // chờ user tối đa 2 phút nên chạy ngoài AX queue.
        AppSocketServer.shared.registerWaiting("permission.ask", timeout: PermissionBroker.shared.timeout + 5) { params in
            PermissionBroker.shared.ask(params: params)
        }
        AppSocketServer.shared.registerWaiting("memory.propose", timeout: 125) { params in
            MemoryReview.handle(params)
        }
        AppSocketServer.shared.registerWaiting("meeting.saved", timeout: 5) { [weak self] params in
            guard let id = params["id"] as? Int64 else { return ["queued": false] }
            Task { @MainActor [weak self] in self?.model.loadProposals(id) }
            return ["queued": true]
        }
        // Thiết bị nói bên ngoài (app cầu của extension) dùng chung phiên chat. Xem VoiceBridge.
        VoiceBridge.shared.attach(brain: brain) { [weak self] in
            self?.model.pendingPermissions.isEmpty == false
        }
        AppSocketServer.shared.registerWaiting("voice.ask", timeout: 10) { params in
            try VoiceBridge.shared.ask(params)
        }
        AppSocketServer.shared.registerWaiting("voice.turn", timeout: 5) { params in
            try VoiceBridge.shared.turn(params)
        }
        PermissionBroker.shared.onAsk = { [weak self] ask in
            guard let self else { return }
            self.model.pendingPermissions.append(ask)
            // Chat đang đóng → bubble trên nhân vật để user biết mà mở chat.
            if self.chatPanel?.isVisible != true {
                self.model.showBubble(
                    "Claude xin quyền dùng \(ask.toolName)",
                    actions: [
                        BubbleAction(label: "Cho phép", action: .custom {
                            PermissionBroker.shared.decide(ask.id, .allowOnce)
                            self.model.dismissBubble()
                        }),
                        BubbleAction(label: "Xem", action: .custom {
                            self.model.dismissBubble()
                            self.toggleDetail()
                        }),
                        BubbleAction(label: "Từ chối", action: .custom {
                            PermissionBroker.shared.decide(ask.id, .deny)
                            self.model.dismissBubble()
                        }),
                    ],
                    sticky: true)
            }
        }
        PermissionBroker.shared.onResolved = { [weak self] id in
            guard let self else { return }
            self.model.pendingPermissions.removeAll { $0.id == id }
            if self.model.bubble?.hasPrefix("Claude xin quyền") == true { self.model.dismissBubble() }
            self.rebuildMenu()
        }
        AppSocketServer.shared.start()

        // Permission watcher → cung cấp tập "chờ duyệt" cho monitor
        permissions.onChange = { [weak self] in self?.monitor.refreshNow() }
        monitor.permissionWaitingProvider = { [weak self] in
            self?.permissions.waitingKinds() ?? [:]
        }
        // Phiên busy trở lại → xoá cờ waiting cũ ngay (self-heal, thay cho TTL).
        monitor.onSessionResumed = { [weak self] sid in
            self?.permissions.clear(sessionId: sid)
        }
        // Tự loại chính app khỏi danh sách phiên
        monitor.excludedPID = ProcessInfo.processInfo.processIdentifier

        monitor.onChange = { [weak self] mood, sessions in
            self?.handleUpdate(mood: mood, sessions: sessions)
        }

        permissions.start()
        monitor.start()

        // Đèn BusyLight qua Bluetooth (mặc định tắt, bật trong menu).
        busyLight.onStatusChange = { [weak self] in self?.rebuildMenu() }
        busyLight.start()

        // Bộ não (phiên Claude headless) — tự loại chính nó khỏi danh sách phiên.
        brain.onMessagesChanged = { [weak self] msgs in
            self?.model.chat = msgs
        }
        brain.onError = { [weak self] err in
            self?.model.showBubble(err)
        }
        model.restartBrain = { [weak self] in self?.restartBrain() }
        model.exportDiagnostics = { [weak self] in self?.exportDiagnostics() }
        model.runSelfCheck = { [weak self] in self?.runSelfCheck() }
        model.sendRouted = { [weak self] route, text, display, account in await self?.brain.sendRouted(route, text: text, display: display, account: account) ?? false }
        model.cancelLocal = { [weak self] in self?.brain.cancelLocal() }
        model.askMeetingQuestion = { [weak self] in self?.askMeetingQuestion() }
        brain.start()
        preloader.prepare(openingChat: false, busy: brain.busy)
        // Loại phiên bộ não khỏi danh sách theo dõi: theo id hiện tại (đọc lại mỗi lần, id đổi khi
        // xoá chat / sang ngày) và theo thư mục workspace của bộ não.
        let brainRef = brain   // BrainSession là Sendable; closure chạy trên queue của monitor
        monitor.excludedSessionIdProvider = { brainRef.brainSessionId }
        monitor.excludedCwds = [FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/workspace").path]

        // Cửa sổ nhân vật
        panel = MascotPanel(model: model) { [weak self] in
            self?.toggleDetail()
        }
        panel.show()

        // Menu bar
        setupStatusItem()
        updateStatusIcon(.noSession)

        // Reminder scheduler
        reminderScheduler = ReminderScheduler(appModel: model, brainSession: brain)
        reminderScheduler.start()
        extensionNotifier = ExtensionNotifier(appModel: model)
        extensionNotifier.start()

        // Behavior engine (ngáp nhắc nghỉ, etc.)
        behaviorEngine = BehaviorEngine(appModel: model, brainSession: brain)
        behaviorEngine.mascotPanel = panel
        panel.onHomeChanged = { [weak self] point in self?.behaviorEngine.updateHome(point) }
        behaviorEngine.start()

        // Accessory manager
        model.accessories.start()

        // Meeting monitor — phát hiện Teams + ghi phụ đề
        meetingMonitor = MeetingMonitor()
        meetingMonitor.showBubble = { [weak self] text in
            self?.model.showBubble(text)
        }
        meetingMonitor.onWaitingForCaptions = { [weak self] title in
            guard let self, !self.model.isRecording else { return }
            self.model.meetingBar = .waitingForCaptions(title: title)
            self.model.showBubble("Bật Live captions trong Teams để mình ghi lại nhé (hoặc bấm Ghi trong chat)")
        }
        meetingMonitor.onMeetingGone = { [weak self] in
            guard let self else { return }
            switch self.model.meetingBar {
            case .waitingForCaptions?, .prompting?: self.model.meetingBar = nil
            default: break
            }
        }
        meetingMonitor.onStats = { [weak self] lines, visible in
            self?.model.recordingLines = lines
            self?.model.captionsVisible = visible
        }
        meetingMonitor.showPrompt = { [weak self] title, start, skip in
            guard let self else { return }
            self.model.meetingBar = .prompting(title: title)
            self.model.showBubble(
                "Ghi phụ đề \"\(title)\" không?",
                actions: [
                    BubbleAction(label: "Ghi", action: .custom {
                        self.model.dismissBubble()
                        start()
                    }),
                    BubbleAction(label: "Bỏ qua", action: .custom {
                        self.model.dismissBubble()
                        self.model.meetingBar = nil
                        skip()
                    }),
                ],
                sticky: true
            )
        }
        meetingMonitor.onRecordingStarted = { [weak self] meetingId, title in
            self?.model.isRecording = true
            self?.model.recordingLines = 0
            self?.model.captionsVisible = false
            self?.model.meetingBar = .recording(title: title, meetingId: meetingId, startedAt: Date())
            self?.model.accessories.functionalOverrides["head"] = "headphones"
            self?.meetingQuestion.warm(meetingId: meetingId)
        }
        meetingMonitor.onRecordingEnded = { [weak self] meetingId in
            guard let self else { return }
            self.model.isRecording = false
            self.model.accessories.functionalOverrides.removeValue(forKey: "head")
            self.meetingQuestion.stop()
            // Update bar to ended state
            if case .recording(let title, _, let startedAt) = self.model.meetingBar {
                let duration = Int(Date().timeIntervalSince(startedAt) / 60)
                self.model.meetingBar = .ended(title: title, meetingId: meetingId, duration: duration)
                // Auto-clear bar after 2h
                DispatchQueue.main.asyncAfter(deadline: .now() + 7200) {
                    if case .ended(_, let mid, _) = self.model.meetingBar, mid == meetingId {
                        self.model.meetingBar = nil
                    }
                }
            }
            if BrainSession.isLocal {
                self.reminderScheduler.jobs.meeting(meetingId)
                return
            }
            self.reminderScheduler.afterMeeting(meetingId)
            self.behaviorEngine.triggerFetch()
        }
        meetingMonitor.start()
        startCalendarRefresh()

        // Global hotkeys (work from any app).
        // ⌥Space: toggle chat panel.
        toggleHotkey = GlobalHotkey(keyCode: 49, modifiers: .option, id: 1) { [weak self] in
            self?.toggleDetail()
        }
        toggleHotkey.register()

        // ⌘⇧R: toggle recording
        recordHotkey = GlobalHotkey(keyCode: 15, modifiers: [.command, .shift], id: 2) { [weak self] in
            guard let self else { return }
            if self.model.isRecording { self.meetingMonitor.forceStop() }
            else { self.meetingMonitor.startFromUser() }
        }
        recordHotkey.register()

        // ⌘⇧K: catch me up
        catchupHotkey = GlobalHotkey(keyCode: 40, modifiers: [.command, .shift], id: 3) { [weak self] in
            guard let self else { return }
            let mid: Int64?
            if case .recording(_, let m, _) = self.model.meetingBar { mid = m } else { mid = nil }
            let prompt = BrainSession.catchupPrompt(meetingId: mid)
            self.brain.send(prompt, imagePaths: [])
        }
        catchupHotkey.register()

        // ⌘⇧J: Hỏi mình? (tìm câu hỏi hoặc mối lo chưa ai trả lời trong 5 phút phụ đề gần nhất)
        questionHotkey = GlobalHotkey(keyCode: 38, modifiers: [.command, .shift], id: 4) { [weak self] in
            self?.askMeetingQuestion()
        }
        questionHotkey.register()

        // Prime token cache
        tokenReporter.onUpdate = { [weak self] in self?.rebuildMenu() }
        tokenReporter.fetchIfNeeded(days: 1)
        tokenReporter.fetchIfNeeded(days: 7)
        tokenReporter.fetchIfNeeded(days: 30)

    }

    /// URL scheme chỉ cho việc vô hại (DECISIONS §3): KHÔNG đọc dữ liệu qua URL scheme.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "deskbuddy" {
            switch url.host {
            case "open-panel":
                if chatPanel?.isVisible != true { toggleDetail() }
            default:
                DiagLog.write("app", "ignored URL route \(url.host ?? "?")")
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel?.savePosition()
        monitor.stop()
        busyLight.stop()
        permissions.stop()
        preloader.cancel()
        brain.stop()
        reminderScheduler.stop()
        extensionNotifier?.stop()
        behaviorEngine.stop()
        model.accessories.stop()
        meetingMonitor.stop()
        AppSocketServer.shared.stop()
        MCPReadPool.shared.closeAll()
        toggleHotkey.unregister()
        recordHotkey.unregister()
        catchupHotkey.unregister()
        questionHotkey.unregister()
        meetingQuestion.stop()
    }

    // MARK: - Cập nhật trạng thái

    private func handleUpdate(mood: MascotMood, sessions: [SessionInfo]) {
        model.mood = mood
        model.sessions = sessions
        updateStatusIcon(mood)
        busyLight.update(mood: mood)

        // Có việc quan trọng → pet về nhà ngay
        if mood == .attention || mood == .error {
            behaviorEngine?.returnHome()
        }

        // Dọn trạng thái "chờ duyệt" cho phiên đã thoát khỏi đó
        let currentWaiting = Set(sessions.filter { $0.state == .waitingForUser }.map { $0.sessionId })
        for (sid, st) in previousSessionStates where st == .waitingForUser && !currentWaiting.contains(sid) {
            permissions.clear(sessionId: sid)
        }

        announceIfNeeded(mood: mood, sessions: sessions)

        previousSessionStates = Dictionary(uniqueKeysWithValues: sessions.map { ($0.sessionId, $0.state) })
        lastMood = mood
    }

    /// Phát bubble khi có chuyển biến đáng báo (ít làm phiền). Mỗi lần CHỈ một bubble,
    /// và "waiting" ưu tiên tuyệt đối hơn "done".
    private func announceIfNeeded(mood: MascotMood, sessions: [SessionInfo]) {
        guard !model.isDND else { return }

        let waitingCount = sessions.filter { $0.state == .waitingForUser }.count
        let waitingIds = Set(sessions.filter { $0.state == .waitingForUser }.map { $0.sessionId })

        // Phiên vừa chuyển sang chờ duyệt quyền.
        let newlyWaiting = sessions.filter {
            $0.state == .waitingForUser && previousSessionStates[$0.sessionId] != .waitingForUser
        }
        // Phiên vừa xong (working/stale → idle) — NHƯNG bỏ qua phiên đang chờ quyền
        // (một phiên không thể vừa 'done' vừa 'waiting').
        let newlyDone = sessions.filter {
            $0.state == .idle &&
            !waitingIds.contains($0.sessionId) &&
            (previousSessionStates[$0.sessionId] == .working || previousSessionStates[$0.sessionId] == .stale)
        }

        // Ưu tiên waiting trước; chỉ phát MỘT bubble mỗi lần.
        if !newlyWaiting.isEmpty {
            if waitingCount > 1 {
                model.showBubble("\(waitingCount) sessions waiting for you")
            } else if let s = newlyWaiting.first {
                let reason = s.waitingMessage ?? "is waiting for you"
                model.showBubble("\(s.name) \(reason)")
            }
        } else if !newlyDone.isEmpty, let s = newlyDone.first {
            model.showBubble("\(s.name) is done 🎉")
            behaviorEngine.triggerFetch()
        }
    }

    private func toggleDetail() {
        // Nếu đang mở → đóng (nhấn lại nhân vật).
        if let cp = chatPanel, cp.isVisible {
            cp.orderOut(nil)
            return
        }
        let cp = chatPanel ?? ChatPanel(
            model: model,
            onSend: { [weak self] text, images in self?.brain.send(text, imagePaths: images) },
            onClose: { [weak self] in self?.chatPanel?.orderOut(nil) },
            onSelectModel: { [weak self] alias in self?.applyModel(alias) },
            onStartRecording: { [weak self] in self?.meetingMonitor.startFromUser() },
            onStopRecording: { [weak self] in self?.meetingMonitor.forceStop() }
        )
        chatPanel = cp
        cp.show(near: panel.frame)
        preloader.prepare(openingChat: true, busy: brain.busy)
        model.dismissBubble()
        // User mở chat → đã thấy kết quả task, bỏ papers
        behaviorEngine.clearPapers()
        // Lần mở chat đầu tiên trong ngày → morning brief
        reminderScheduler.triggerFirstInteractionIfNeeded()
    }

    // MARK: - Menu bar

    @objc private func toggleRoutine(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let routine = BuddyRoutine(rawValue: name) else { return }
        routine.enabled = !routine.enabled
        rebuildMenu()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        rebuildMenu()
    }

    private func updateStatusIcon(_ mood: MascotMood) {
        guard let button = statusItem?.button else { return }
        let color: NSColor
        switch mood {
        case .noSession: color = .systemGray
        case .idle:      color = .systemGreen
        case .working:   color = .systemOrange
        case .attention: color = .systemYellow
        case .error:     color = .systemRed
        }
        button.image = Self.menuBarIcon(mood: mood, dotColor: color, skin: model.skin)
        button.image?.isTemplate = false
        rebuildMenu()
    }

    private static func menuBarIcon(mood: MascotMood, dotColor: NSColor, skin: MascotSkin) -> NSImage {
        let size = CGSize(width: 22, height: 18)
        let img = NSImage(size: size)
        img.lockFocus()

        // Con cua frame idle, grayscale
        if let sprite = MascotSprites.frame(.idle, 0, skin: skin) {
            let spriteRect = NSRect(x: 0, y: 1, width: 16, height: 16)
            sprite.draw(in: spriteRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            // Overlay grayscale bằng cách vẽ lại với blend
            NSColor.black.withAlphaComponent(0.0).setFill()
        }

        // Dot màu status ở góc phải dưới
        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 15, y: 0, width: 7, height: 7)).fill()

        img.unlockFocus()
        return img
    }


    private func rebuildMenu() {
        let menu = NSMenu()

        let count = model.sessions.count
        let header = NSMenuItem(title: "\(Branding.displayName) — \(count) session(s)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        // ── Sessions inline ──────────────────────────────��───────────
        let sessions = model.sessions
        // Dùng oldest từ cả sessions + brain start time để cover brain
        let brainStart = brain.brainSessionId != nil
            ? (UserDefaults.standard.double(forKey: "deskbuddy.brain.startedAt") > 0
                ? UserDefaults.standard.double(forKey: "deskbuddy.brain.startedAt")
                : Date().timeIntervalSince1970 - 86400)  // fallback: hôm nay
            : nil
        let allStarts = sessions.map({ $0.startedAt }) + [brainStart].compactMap { $0 }
        if let oldest = allStarts.min() {
            tokenReporter.fetchSessionBreakdownIfNeeded(since: Date(timeIntervalSince1970: oldest))
        }
        let breakdown = tokenReporter.sessionBreakdown()

        // Brain session item (nếu có)
        if let brainId = brain.brainSessionId {
            let brainCost = breakdown[String(brainId.prefix(8))]
            menu.addItem(makeBrainSessionItem(cost: brainCost))
        }

        for session in sessions {
            menu.addItem(makeSessionItem(session, cost: breakdown[session.sessionKey]))
        }

        // ── Token usage inline: Today / Week / Month ─────────────────
        for (label, days) in [("Today", 1), ("Week", 7), ("Month", 30)] {
            tokenReporter.fetchIfNeeded(days: days)
            let rows = tokenReporter.usage(for: days)
            guard !rows.isEmpty else { continue }

            let hdr = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            hdr.isEnabled = false
            hdr.attributedTitle = NSAttributedString(string: label, attributes: [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            menu.addItem(hdr)
            for row in rows { menu.addItem(makeTokenItem(row)) }
        }

        menu.addItem(.separator())

        // ── Dùng hằng ngày ──────────────────────────────────────────
        let showHide = NSMenuItem(
            title: panel.isVisible ? "Ẩn nhân vật" : "Hiện nhân vật",
            action: #selector(toggleMascot), keyEquivalent: "")
        showHide.target = self
        menu.addItem(showHide)
        let rescue = NSMenuItem(title: "Đưa nhân vật về màn hình này", action: #selector(resetMascot), keyEquivalent: "")
        rescue.target = self
        menu.addItem(rescue)

        let dnd = NSMenuItem(title: "Không làm phiền", action: #selector(toggleDND), keyEquivalent: "")
        dnd.target = self
        dnd.state = model.isDND ? .on : .off
        menu.addItem(dnd)

        let light = NSMenuItem(title: busyLight.isEnabled ? "Đèn BusyLight: \(busyLight.status)" : "Đèn BusyLight (Bluetooth)",
                               action: #selector(toggleBusyLight), keyEquivalent: "")
        light.target = self
        light.state = busyLight.isEnabled ? .on : .off
        menu.addItem(light)

        menu.addItem(.separator())

        let restartItem = NSMenuItem(title: "Khởi động lại bộ não", action: #selector(restartBrainFromMenu), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)

        let clearChat = NSMenuItem(title: "Xoá lịch sử chat", action: #selector(clearChat), keyEquivalent: "")
        clearChat.target = self
        menu.addItem(clearChat)

        // ── Cài đặt ─────────────────────────────────────────────────
        let settingsItem = NSMenuItem(title: "Cài đặt", action: nil, keyEquivalent: "")
        let settingsMenu = NSMenu()

        let skinItem = NSMenuItem(title: "Skin", action: nil, keyEquivalent: "")
        let skinMenu = NSMenu()
        for skin in MascotSkin.allCases where skin.isAvailable || skin == model.skin {
            let mi = NSMenuItem(title: skin.displayName, action: #selector(selectSkin(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = skin.rawValue
            mi.state = (model.skin == skin) ? .on : .off
            skinMenu.addItem(mi)
        }
        skinItem.submenu = skinMenu
        settingsMenu.addItem(skinItem)

        let renameItem = NSMenuItem(title: "Đổi tên (\(Branding.displayName))…", action: #selector(renamePet), keyEquivalent: "")
        renameItem.target = self
        settingsMenu.addItem(renameItem)

        let routines = NSMenuItem(title: "Trợ lý chủ động · Claude", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for routine in BuddyRoutine.allCases {
            let item = NSMenuItem(title: routine.title, action: #selector(toggleRoutine(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = routine.rawValue
            item.state = routine.enabled ? .on : .off
            submenu.addItem(item)
        }
        routines.submenu = submenu
        settingsMenu.addItem(routines)

        let modelItem = NSMenuItem(title: "Model của bộ não", action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()
        let localModes = [("Auto · theo tác vụ", ModelRouter.auto), ("Chỉ local · chặn cloud", ModelRouter.only), ("Ollama · Qwen3 30B Instruct", BrainSession.localAlias), ("Ollama · Qwen3 30B Thinking", BrainSession.thinkingAlias)]
        let cloudModes = [("Haiku (nhanh nhất)", "haiku"), ("Sonnet (cân bằng)", "sonnet"), ("Opus (giỏi nhất)", "opus"), ("Fable (sáng tạo)", "fable")]
        for (label, alias) in [("Tự động · Haiku/Opus", ModelRouter.claudeAuto)] + (BrainSession.localEnabled ? localModes : []) + cloudModes {
            let mi = NSMenuItem(title: label, action: #selector(selectModel(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = alias
            mi.state = (BrainSession.model == alias) ? .on : .off
            modelMenu.addItem(mi)
        }
        if BrainSession.localEnabled {
        modelMenu.addItem(.separator())
        for category in ModelRouter.Category.allCases {
            let item = NSMenuItem(title: "Auto · " + category.rawValue, action: nil, keyEquivalent: "")
            let options = NSMenu()
            for name in ModelRouter.choices {
                let option = NSMenuItem(title: name, action: #selector(changeRoute(_:)), keyEquivalent: "")
                option.target = self
                option.representedObject = [category.rawValue, name]
                option.state = category.selection() == name ? .on : .off
                options.addItem(option)
            }
            item.submenu = options
            modelMenu.addItem(item)
        }
        let resetRoutes = NSMenuItem(title: "Khôi phục ánh xạ Auto", action: #selector(resetRouting), keyEquivalent: "")
        resetRoutes.target = self
        modelMenu.addItem(resetRoutes)
        }
        modelMenu.addItem(.separator())
        let cliAvailable = FileManager.default.isExecutableFile(atPath: BrainSession.findClaude())
        modelMenu.addItem(withTitle: cliAvailable ? "Claude CLI · đã cài" : "Claude CLI · chưa tìm thấy", action: nil, keyEquivalent: "")
        modelMenu.addItem(withTitle: "Codex · chưa có adapter", action: nil, keyEquivalent: "")
        if BrainSession.localEnabled {
            let check = NSMenuItem(title: "Kiểm tra Ollama · Qwen3 30B Instruct", action: #selector(checkLocalModel), keyEquivalent: "")
            check.target = self
            modelMenu.addItem(check)
        }
        modelItem.submenu = modelMenu
        settingsMenu.addItem(modelItem)
        if BrainSession.localEnabled {
        let memory = NSMenuItem(title: "Ollama · Giữ model trong RAM", action: nil, keyEquivalent: "")
        let profiles = NSMenu()
        for profile in OllamaLifetime.allCases {
            let item = NSMenuItem(title: profile.label, action: #selector(selectLifetime(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.rawValue
            item.state = profile == OllamaLifetime.current() ? .on : .off
            profiles.addItem(item)
        }
        memory.submenu = profiles
        settingsMenu.addItem(memory)
        }
        settingsMenu.addItem(skillsMenuItem())
        settingsMenu.addItem(brainStoreMenuItem())
        if BrainSession.localEnabled {
            let trial = NSMenuItem(title: "Thử Ollama…", action: #selector(showOllamaTrial), keyEquivalent: "")
            trial.target = self
            settingsMenu.addItem(trial)
        }
        if BrainSession.isLocal {
            let retry = NSMenuItem(title: "Thử lại tóm tắt local bị lỗi", action: #selector(retrySummaries), keyEquivalent: "")
            retry.target = self
            settingsMenu.addItem(retry)
        }

        settingsMenu.addItem(.separator())

        // Quyền "luôn cho phép" đã lưu — bấm để gỡ.
        let rules = PermissionRuleStore.shared.all
        let rulesItem = NSMenuItem(title: "Quyền đã cho phép (\(rules.count))", action: nil, keyEquivalent: "")
        let rulesMenu = NSMenu()
        if rules.isEmpty {
            let none = NSMenuItem(title: "Chưa có", action: nil, keyEquivalent: "")
            none.isEnabled = false
            rulesMenu.addItem(none)
        } else {
            for (i, r) in rules.enumerated() {
                let mi = NSMenuItem(title: "Gỡ: \(r.label)", action: #selector(removePermissionRule(_:)), keyEquivalent: "")
                mi.target = self
                mi.tag = i
                rulesMenu.addItem(mi)
            }
            rulesMenu.addItem(.separator())
            let all = NSMenuItem(title: "Gỡ tất cả", action: #selector(removeAllPermissionRules), keyEquivalent: "")
            all.target = self
            rulesMenu.addItem(all)
        }
        rulesItem.submenu = rulesMenu
        settingsMenu.addItem(rulesItem)

        let hookInstalled = HookInstaller.isInstalled()
        let hookItem = NSMenuItem(
            title: hookInstalled ? "Gỡ hook báo phiên chờ duyệt" : "Cài hook báo phiên chờ duyệt",
            action: #selector(toggleHook), keyEquivalent: "")
        hookItem.target = self
        settingsMenu.addItem(hookItem)

        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)

        // ── Chẩn đoán (cho đồng nghiệp gửi lại khi gặp lỗi) ─────────
        let diagItem = NSMenuItem(title: "Chẩn đoán", action: nil, keyEquivalent: "")
        let diagMenu = NSMenu()
        for item in diagnosticsMenuItems() { diagMenu.addItem(item) }
        diagMenu.addItem(.separator())
        let devToggle = NSMenuItem(title: "Hiện menu Developer", action: #selector(toggleDevMenu), keyEquivalent: "")
        devToggle.target = self
        devToggle.state = Self.showDevMenu ? .on : .off
        diagMenu.addItem(devToggle)
        diagItem.submenu = diagMenu
        menu.addItem(diagItem)

        // ── Developer (ẩn mặc định) ─────────────────────────────────
        if Self.showDevMenu {
            menu.addItem(makeDeveloperMenuItem())
        }

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    // MARK: - Actions

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        panel?.recoverIfNeeded()
    }

    @objc private func resetMascot() {
        panel.resetPosition()
        panel.show()
        rebuildMenu()
    }

    @objc private func toggleMascot() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.show() }
        rebuildMenu()
    }

    @objc private func toggleBusyLight() {
        busyLight.setEnabled(!busyLight.isEnabled)
        rebuildMenu()
    }

    @objc private func toggleDND() {
        model.isDND.toggle()
        if model.isDND { model.bubble = nil }
        rebuildMenu()
    }

    private func skillsMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Skills", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        root.submenu = menu
        menu.addItem(withTitle: "Auto chọn model · Không áp dụng cho phiên Claude cố định", action: nil, keyEquivalent: "")
        for id in SkillDefinition.ids {
            guard let skill = try? SkillDefinition.load(id) else {
                menu.addItem(withTitle: id + " · lỗi cấu hình", action: nil, keyEquivalent: "")
                continue
            }
            let name = skill.label + " · " + (skill.enabled() ? skill.selected() : "Đã tắt")
            let row = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            let options = NSMenu()
            row.submenu = options
            menu.addItem(row)
            func add(_ title: String, _ value: String, checked: Bool = false) {
                let item = NSMenuItem(title: title, action: #selector(editSkill(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [id, value]
                item.state = checked ? .on : .off
                options.addItem(item)
            }
            add("Bật Skill", "toggle", checked: skill.enabled())
            add("Xem hướng dẫn và quyền…", "info")
            options.addItem(.separator())
            for model in skill.choices { add(model, model, checked: skill.selected() == model) }
            add("Khôi phục mặc định", "reset")
        }
        return root
    }

    /// Menu "Não cá nhân": mở thư mục, xuất ra .zip, nhập từ .zip.
    private func brainStoreMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Não cá nhân", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for (title, action) in [("Mở thư mục não", #selector(openBrainFolder)),
                                ("Xuất não ra file…", #selector(exportBrain)),
                                ("Nhập não từ file…", #selector(importBrain))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        root.submenu = menu
        return root
    }

    @objc private func openBrainFolder() {
        BrainStore.ensure()
        NSWorkspace.shared.open(BrainStore.root)
    }

    @objc private func exportBrain() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "deskbuddy-brain.zip"
        panel.allowedContentTypes = [.zip]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try BrainStore.export(to: url)
            model.showBubble("Đã xuất não ra " + url.lastPathComponent)
        } catch {
            model.showBubble("Xuất não lỗi: " + error.localizedDescription)
        }
    }

    @objc private func importBrain() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !brain.busy else {
            model.showBubble("Chờ lượt đang chạy kết thúc rồi nhập não.")
            return
        }
        do {
            let backup = try BrainStore.importArchive(url)
            MemoryReview.shared.resetAfterImport()
            brain.restart()
            let note = backup.map { " Não cũ ở " + $0.lastPathComponent + "." } ?? ""
            model.showBubble("Đã nhập não." + note)
        } catch {
            model.showBubble("Nhập não lỗi: " + error.localizedDescription)
        }
    }

    @objc private func editSkill(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let skill = try? SkillDefinition.load(pair[0]) else { return }
        let defaults = UserDefaults.standard
        switch pair[1] {
        case "info":
            let alert = NSAlert()
            alert.messageText = skill.label
            let tools = skill.tools.isEmpty ? "Không có tool" : skill.tools.map { name in
                let access = name == LocalSkill.reminder.rawValue ? "ghi sau xác nhận" : "chỉ đọc"
                return name + " (" + access + ")"
            }.joined(separator: ", ")
            alert.informativeText = "Auto · " + skill.selected() + " · " + tools + "\n\n" + skill.instructions
            alert.runModal()
            return
        case "toggle": defaults.set(skill.enabled(), forKey: skill.disabledKey)
        case "reset":
            defaults.removeObject(forKey: skill.disabledKey)
            defaults.removeObject(forKey: skill.modelKey)
        default:
            guard skill.choices.contains(pair[1]) else { return }
            defaults.set(pair[1], forKey: skill.modelKey)
        }
        AgentSkills.invalidate()
        rebuildMenu()
    }

    @objc private func changeRoute(_ item: NSMenuItem) {
        guard let pair = item.representedObject as? [String], pair.count == 2,
              let category = ModelRouter.Category(rawValue: pair[0]), ModelRouter.choices.contains(pair[1]) else { return }
        UserDefaults.standard.set(pair[1], forKey: category.key)
        rebuildMenu()
    }

    @objc private func resetRouting() {
        for category in ModelRouter.Category.allCases { UserDefaults.standard.removeObject(forKey: category.key) }
        for id in SkillDefinition.ids {
            if let skill = try? SkillDefinition.load(id) { UserDefaults.standard.removeObject(forKey: skill.modelKey) }
        }
        rebuildMenu()
    }

    @objc private func checkLocalModel() {
        Task {
            do {
                let client = try OllamaClient(model: BrainSession.localAlias, timeout: 5)
                let installed = try await client.installed()
                model.showBubble(installed ? "Ollama · qwen3:30b-instruct đã cài" : "Ollama đang chạy, chưa thấy qwen3:30b-instruct.")
            } catch {
                model.showBubble("Không kết nối được Ollama tại 127.0.0.1:11434.")
            }
        }
    }

    @objc private func selectLifetime(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let selected = OllamaLifetime(rawValue: raw),
              selected != OllamaLifetime.current() else { return }
        preloader.cancel()
        UserDefaults.standard.set(raw, forKey: OllamaLifetime.key)
        preloader.prepare(openingChat: chatPanel?.isVisible == true, busy: brain.busy)
        rebuildMenu()
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let alias = sender.representedObject as? String else { return }
        applyModel(alias)
    }

    @objc private func selectSkin(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let skin = MascotSkin(rawValue: raw) else { return }
        MascotSkin.current = skin
        model.skin = skin
        SpriteConfigStore.shared.setSkin(skin)
        rebuildMenu()
    }

    @objc private func renamePet() {
        let alert = NSAlert()
        alert.messageText = "Đặt tên cho pet"
        alert.informativeText = "Nhập tên mới (để trống để về mặc định \"\(Branding.defaultDisplayName)\"):"
        alert.addButton(withTitle: "Lưu")
        alert.addButton(withTitle: "Huỷ")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = Branding.displayName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Branding.setDisplayName(field.stringValue)
        rebuildMenu()
    }

    /// Đổi model bộ não (dùng chung cho menu bar + badge trên chat). Đồng bộ model.brainModel.
    private func applyModel(_ alias: String) {
        guard alias != BrainSession.model else { return }
        guard !brain.busy else {
            model.showBubble("Chờ lượt đang chạy kết thúc trước khi đổi model.")
            return
        }
        if ModelRouter.localRuntime(alias) || BrainSession.isLocal {
            let alert = NSAlert()
            switch alias {
            case ModelRouter.auto:
                alert.messageText = "Bật Auto?"
                alert.informativeText = "Qwen xử lý chat nội bộ, lịch và nhắc việc. Đầu tư và nghiên cứu theo ánh xạ Auto. Mỗi lượt cloud đều cần duyệt. Tóm tắt họp và ngày dùng Ollama."
            case ModelRouter.only, BrainSession.localAlias, BrainSession.thinkingAlias:
                alert.messageText = "Dùng Qwen3 30B trên Mac?"
                let policy = alias == ModelRouter.only ? "Chặn cả @opus và @sonnet." : "@opus và @sonnet cần duyệt từng lượt."
                alert.informativeText = "Ollama tại 127.0.0.1 nhận các lượt gần đây, họp và tổng kết ngày. MCP đọc task, lịch đã lưu và tạo nhắc việc sau khi duyệt. Lịch extension tạm dừng. " + policy
            default:
                alert.messageText = "Quay lại Claude?"
                alert.informativeText = "Tin tiếp theo và tác vụ nền sẽ dùng phiên Claude cố định. Không tự gửi các lượt local sang Claude."
            }
            alert.addButton(withTitle: "Tiếp tục")
            alert.addButton(withTitle: "Hủy")
            guard alert.runModal() == .alertFirstButtonReturn, !brain.busy else { return }
        }
        ChatApproval.shared.cancel()
        BrainSession.setModel(alias)
        model.brainModel = alias
        preloader.cancel()
        brain.restartWithCurrentModel()
        preloader.prepare(openingChat: chatPanel?.isVisible == true, busy: brain.busy)
        reminderScheduler.jobs.tick()
        model.showBubble("Brain model: \(alias)")
        rebuildMenu()
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === ollamaWindow {
            closing.contentViewController = nil
            ollamaWindow = nil
        }
    }

    @objc private func retrySummaries() {
        MeetingStore.shared.retryFailedJobs()
        reminderScheduler.jobs.tick()
    }

    @objc private func showOllamaTrial() {
        let window: NSWindow
        if let existing = ollamaWindow {
            window = existing
        } else {
            window = NSWindow(contentViewController: NSHostingController(rootView: OllamaTrialView()))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.title = "Cotlet · Ollama"
            window.setContentSize(NSSize(width: 640, height: 520))
            window.center()
            ollamaWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleHook() {
        do {
            if HookInstaller.isInstalled() {
                try HookInstaller.uninstall()
                model.showBubble("Permission hook uninstalled")
            } else {
                try HookInstaller.install()
                model.showBubble("Hook installed. New sessions will notify on permission prompts.")
            }
        } catch {
            model.showBubble("Failed to update hook")
        }
        rebuildMenu()
    }

    @objc private func clearChat() {
        if BrainSession.isLocal {
            let alert = NSAlert()
            alert.messageText = "Xóa hội thoại khỏi DeskBuddy?"
            alert.informativeText = "Không tạo tóm tắt. Transcript riêng của Claude vẫn còn."
            alert.addButton(withTitle: "Xóa")
            alert.addButton(withTitle: "Hủy")
            if alert.runModal() == .alertFirstButtonReturn {
                ChatApproval.shared.cancel()
                brain.clearSession()
                model.chat.removeAll()
            }
            return
        }
        // Gửi prompt tổng kết vào brain trước khi clear
        let summaryPrompt = """
        [daily-summary] Trước khi clear chat, hãy tổng kết ngày hôm nay thành vài đoạn ngắn gọn:
        - Hôm nay đã làm gì (dùng list_tasks và read_ledger để bổ sung)
        - Quyết định / thay đổi quan trọng
        - Việc còn dở, cần làm tiếp
        - Note quan trọng khác
        Chỉ trả lời bằng bản tóm tắt (app tự lưu và nạp lại vào phiên mới, không cần ghi file), kết thúc bằng dòng [SUMMARY_DONE].
        """
        brain.send(summaryPrompt, imagePaths: [])
        model.showBubble("Đang tổng kết ngày…")

        // Theo dõi khi brain reply xong (có [SUMMARY_DONE]) → clear
        waitForSummaryAndClear()
    }

    private func waitForSummaryAndClear() {
        // Poll mỗi 1s, tối đa 60s
        var attempts = 0
        func check() {
            attempts += 1
            guard !BrainSession.isLocal else { return }
            let lastMsg = model.chat.last
            if let text = lastMsg?.text, text.contains("[SUMMARY_DONE]"), lastMsg?.streaming == false {
                // Brain xong → app tự lưu tóm tắt, clear, rồi nạp lại tóm tắt vào phiên mới.
                let summary = DailySummary.extract(from: text)
                DailySummary.save(summary)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard !BrainSession.isLocal else { return }
                    self.model.chat.removeAll()
                    ChatApproval.shared.cancel()
                    self.brain.clearSession()
                    self.brain.sendHandoff(summary, label: "trước khi xoá chat")
                    self.model.showBubble("Đã xoá chat. Tóm tắt được giữ lại ở đầu phiên mới.")
                    self.rebuildMenu()
                }
                return
            }
            if attempts < 90 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { check() }
            } else {
                // Timeout → clear, dùng tóm tắt đã lưu gần nhất (nếu có)
                self.model.chat.removeAll()
                ChatApproval.shared.cancel()
                self.brain.clearSession()
                if let s = DailySummary.load(DailySummary.day()) { self.brain.sendHandoff(s, label: "tóm tắt đã lưu hôm nay") }
                self.model.showBubble("Đã xoá chat (bot tóm tắt quá lâu).")
                self.rebuildMenu()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { check() }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func makeSessionItem(_ session: SessionInfo, cost: TokenTotal?) -> NSMenuItem {
        let item = NSMenuItem()

        let dotColor: NSColor
        switch session.state {
        case .working:          dotColor = .systemOrange
        case .waitingForUser:   dotColor = .systemYellow
        case .stale:            dotColor = .systemRed
        case .idle:             dotColor = .systemGreen
        }

        let dot = NSTextField(labelWithString: "●")
        dot.font = NSFont.menuFont(ofSize: 0); dot.textColor = dotColor; dot.sizeToFit()

        let nameLabel = NSTextField(labelWithString: session.name)
        nameLabel.font = NSFont.menuFont(ofSize: 0); nameLabel.textColor = .labelColor; nameLabel.sizeToFit()

        let costStr = cost.map { String(format: "  $%.2f", $0.cost) } ?? ""
        let costLabel = NSTextField(labelWithString: costStr)
        costLabel.font = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
        costLabel.textColor = .secondaryLabelColor; costLabel.sizeToFit()

        let cwdLabel = NSTextField(labelWithString: session.displayCwd)
        cwdLabel.font = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
        cwdLabel.textColor = .secondaryLabelColor; cwdLabel.sizeToFit()

        let hPad: CGFloat = 14, dotGap: CGFloat = 6, lineGap: CGFloat = 1
        let dotX  = hPad
        let nameX = dotX + dot.frame.width + dotGap
        let costX = nameX + nameLabel.frame.width
        let row1Y = cwdLabel.frame.height + lineGap + 2
        let totalH = row1Y + nameLabel.frame.height + 4
        let totalW = costX + costLabel.frame.width + hPad

        dot.frame       = NSRect(x: dotX,  y: row1Y, width: dot.frame.width,      height: dot.frame.height)
        nameLabel.frame = NSRect(x: nameX, y: row1Y, width: nameLabel.frame.width, height: nameLabel.frame.height)
        costLabel.frame = NSRect(x: costX, y: row1Y, width: costLabel.frame.width, height: costLabel.frame.height)
        cwdLabel.frame  = NSRect(x: nameX, y: 2,     width: cwdLabel.frame.width,  height: cwdLabel.frame.height)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))
        container.addSubview(dot); container.addSubview(nameLabel)
        if !costStr.isEmpty { container.addSubview(costLabel) }
        if !session.displayCwd.isEmpty { container.addSubview(cwdLabel) }
        item.view = container
        return item
    }

    private func makeTokenItem(_ row: TokenModelUsage) -> NSMenuItem {
        let item = NSMenuItem()
        let name  = row.displayModel.padding(toLength: 22, withPad: " ", startingAt: 0)
        let hit   = String(format: "hit %.0f%%", row.hitPercent).padding(toLength: 8, withPad: " ", startingAt: 0)
        let cost  = String(format: "$%.2f", row.cost).padding(toLength: 8, withPad: " ", startingAt: 0)
        let saved = String(format: "saved $%.2f", row.saved)
        let text  = "\(name)  \(hit)  \(cost)  \(saved)"

        let label = NSTextField(labelWithString: text)
        label.font      = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        label.textColor = .labelColor
        label.sizeToFit()

        let hPad: CGFloat = 14, vPad: CGFloat = 2
        let container = NSView(frame: NSRect(x: 0, y: 0,
            width: label.frame.width + hPad * 2, height: label.frame.height + vPad * 2))
        label.frame = NSRect(x: hPad, y: vPad, width: label.frame.width, height: label.frame.height)
        container.addSubview(label)
        item.view = container
        return item
    }

    private func makeBrainSessionItem(cost: TokenTotal?) -> NSMenuItem {
        let item = NSMenuItem()

        let dot = NSTextField(labelWithString: "🧠")
        dot.font = NSFont.menuFont(ofSize: 0); dot.sizeToFit()

        let nameLabel = NSTextField(labelWithString: "cotlet-brain")
        nameLabel.font = NSFont.menuFont(ofSize: 0); nameLabel.textColor = .labelColor; nameLabel.sizeToFit()

        let costStr = cost.map { String(format: "  $%.2f", $0.cost) } ?? ""
        let costLabel = NSTextField(labelWithString: costStr)
        costLabel.font = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)
        costLabel.textColor = .secondaryLabelColor; costLabel.sizeToFit()

        let hPad: CGFloat = 14, dotGap: CGFloat = 6
        let dotX  = hPad
        let nameX = dotX + dot.frame.width + dotGap
        let costX = nameX + nameLabel.frame.width
        let totalH = nameLabel.frame.height + 6
        let totalW = costX + costLabel.frame.width + hPad

        dot.frame       = NSRect(x: dotX,  y: 3, width: dot.frame.width,      height: dot.frame.height)
        nameLabel.frame = NSRect(x: nameX, y: 3, width: nameLabel.frame.width, height: nameLabel.frame.height)
        costLabel.frame = NSRect(x: costX, y: 3, width: costLabel.frame.width, height: costLabel.frame.height)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))
        container.addSubview(dot); container.addSubview(nameLabel)
        if !costStr.isEmpty { container.addSubview(costLabel) }
        item.view = container
        return item
    }

    // MARK: - Menu: Developer / Chẩn đoán

    private static let devMenuKey = "deskbuddy.showDevMenu"
    private static var showDevMenu: Bool { UserDefaults.standard.bool(forKey: devMenuKey) }

    @objc private func toggleDevMenu() {
        UserDefaults.standard.set(!Self.showDevMenu, forKey: Self.devMenuKey)
        rebuildMenu()
    }

    /// Mục trong menu "Chẩn đoán".
    private func diagnosticsMenuItems() -> [NSMenuItem] {
        func item(_ title: String, _ sel: Selector) -> NSMenuItem {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            mi.target = self
            return mi
        }
        return [
            item("Kiểm tra hệ thống…", #selector(runSelfCheck)),
            item("Tạo gói chẩn đoán…", #selector(exportDiagnosticsFromMenu)),
            item("Mở thư mục log", #selector(openLogsFolder)),
            item("Nạp lại locator Teams", #selector(reloadLocators)),
        ]
    }

    @objc func runSelfCheck() {
        model.showBubble("Đang kiểm tra hệ thống…")
        DispatchQueue.global(qos: .userInitiated).async {
            let checks = Diagnostics.runChecks()
            let text = Diagnostics.report(checks)
            let bad = checks.filter { $0.status == .fail }.count
            DispatchQueue.main.async {
                self.model.dismissBubble()
                let alert = NSAlert()
                alert.messageText = bad == 0 ? "Không thấy lỗi nghiêm trọng" : "\(bad) mục lỗi"
                alert.informativeText = text
                alert.addButton(withTitle: "Đóng")
                alert.addButton(withTitle: "Tạo gói chẩn đoán…")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertSecondButtonReturn { self.exportDiagnostics() }
            }
        }
    }

    @objc private func exportDiagnosticsFromMenu() { exportDiagnostics() }

    /// Hỏi có kèm nội dung chữ không (mặc định KHÔNG), tạo zip trên Desktop, mở Finder.
    func exportDiagnostics() {
        let alert = NSAlert()
        alert.messageText = "Tạo gói chẩn đoán"
        alert.informativeText = "Gói gồm phiên bản, kết quả kiểm tra, log sự kiện và cấu trúc cây Accessibility của Teams. Mặc định KHÔNG chứa nội dung chat hay phụ đề. File được lưu trên Desktop để bạn tự gửi, app không gửi đi đâu cả."
        let box = NSButton(checkboxWithTitle: "Kèm nội dung chữ (chat với bot gần đây + chat/phụ đề Teams đang hiện) để dễ dò lỗi hơn", target: nil, action: nil)
        box.state = .off
        alert.accessoryView = box
        alert.addButton(withTitle: "Tạo")
        alert.addButton(withTitle: "Huỷ")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let includeText = box.state == .on
        model.showBubble("Đang tạo gói chẩn đoán…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Diagnostics.makeBundle(includeText: includeText) }
            DispatchQueue.main.async {
                switch result {
                case .success(let url):
                    self.model.showBubble("Đã lưu \(url.lastPathComponent) trên Desktop")
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .failure(let e):
                    self.model.showBubble("Không tạo được gói chẩn đoán: \(e.localizedDescription)")
                }
            }
        }
    }

    @objc private func reloadLocators() {
        AXService.shared.queue.async {
            AXService.shared.reloadLocators()
            let src = AXService.shared.locatorSource
            Task { @MainActor in self.model.showBubble("Đã nạp lại locator (\(src))") }
        }
    }

    @objc private func openLogsFolder() {
        try? FileManager.default.createDirectory(at: DiagLog.logsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(DiagLog.logsDir)
    }

    private var registry = MCPToolRegistry()
    private var inspectingServer: String?

    @objc private func inspectMCP(_ item: NSMenuItem) {
        guard inspectingServer == nil, let name = item.representedObject as? String else { return }
        let server: MCPManager.Server
        do { server = try MCPManager.configured(name) }
        catch {
            model.showBubble("Không đọc được cấu hình stdio hoặc không tìm thấy chương trình MCP.")
            return
        }
        if name != Extensions.reservedServer {
            let confirm = NSAlert()
            confirm.messageText = "Chạy extension " + name + "?"
            confirm.informativeText = server.executable.path + "\nChỉ kiểm tra nếu bạn tin cậy cấu hình mcp.json. Chương trình chạy với quyền người dùng. DeskBuddy chỉ yêu cầu danh sách tool."
            confirm.addButton(withTitle: "Hủy")
            confirm.addButton(withTitle: "Kiểm tra")
            guard confirm.runModal() == .alertSecondButtonReturn else { return }
        }
        inspectingServer = name
        rebuildMenu()
        Task { @MainActor in
            defer { inspectingServer = nil; rebuildMenu() }
            let alert = NSAlert()
            do {
                let entries = try await MCPManager.discover(server)
                try registry.replace(server: name, with: entries)
                let names = registry.tools.keys.filter { $0.server == name }.map { $0.name }.sorted()
                alert.messageText = name + " · " + String(names.count) + " tool"
                alert.informativeText = "Đã đọc tools/list. Quyền gọi tool local giữ nguyên."
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 410, height: 260))
                let text = NSTextView(frame: scroll.bounds)
                text.textContainerInset = NSSize(width: 12, height: 10)
                text.autoresizingMask = [.width]
                text.isHorizontallyResizable = false
                text.textContainer?.widthTracksTextView = true
                text.isEditable = false
                text.isVerticallyResizable = true
                text.string = names.joined(separator: "\n")
                scroll.documentView = text
                scroll.hasVerticalScroller = true
                alert.accessoryView = scroll
            } catch {
                try? registry.replace(server: name, with: [])
                alert.messageText = "Không đọc được tool · " + name
                alert.informativeText = (error as? MCPManager.Failure)?.rawValue ?? "Kiểm tra đường dẫn, quyền chạy và cấu hình server."
            }
            alert.runModal()
        }
    }

    private func makeDeveloperMenuItem() -> NSMenuItem {
        let debugItem = NSMenuItem(title: "Developer", action: nil, keyEquivalent: "")
        let debugMenu = NSMenu()
        func add(_ title: String, _ sel: Selector) {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            mi.target = self
            debugMenu.addItem(mi)
        }
        let check = NSMenuItem(title: inspectingServer.map { "Đang kiểm tra " + $0 } ?? "Kiểm tra MCP", action: nil, keyEquivalent: "")
        let servers = NSMenu()
        for name in [Extensions.reservedServer] + Extensions.mcp().servers.keys.sorted() {
            let option = NSMenuItem(title: name, action: #selector(inspectMCP(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = name
            servers.addItem(option)
        }
        check.submenu = servers
        debugMenu.addItem(check)
        add("Trace chat (model từng lượt)", #selector(showLocalTrace))
        add("Sprite Gallery", #selector(debugOpenGallery))
        debugMenu.addItem(.separator())
        add("Test walk", #selector(debugTestWalk))
        add("Test bubble", #selector(debugTestBubble))
        add("Test reminder (Done/Skip)", #selector(debugTestReminder))
        add("Test fetch + papers", #selector(debugTestFetch))
        add("Test morning brief", #selector(debugTestMorningBrief))
        add("Test recording (toggle)", #selector(debugTestRecording))
        add("Detect captions now", #selector(debugDetectCaptions))
        add("Snapshot Teams AX (structure)", #selector(debugSnapshotTeams))
        let rec = NSMenuItem(title: "Record caption snapshots (debug)", action: #selector(toggleRecordCaptionSnapshots), keyEquivalent: "")
        rec.target = self
        rec.state = UserDefaults.standard.bool(forKey: CaptionReader.recordSnapshotsKey) ? .on : .off
        debugMenu.addItem(rec)

        let accItem = NSMenuItem(title: "Accessories", action: nil, keyEquivalent: "")
        let accMenu = NSMenu()
        let clearAcc = NSMenuItem(title: "Clear accessories", action: #selector(debugSetAccessory(_:)), keyEquivalent: "")
        clearAcc.target = self; clearAcc.representedObject = "none"
        accMenu.addItem(clearAcc)
        accMenu.addItem(.separator())
        for (name, def) in ItemRegistry.shared.defs.sorted(by: { $0.key < $1.key }) {
            let mi = NSMenuItem(title: "\(name) (\(def.slot))",
                                action: #selector(debugSetAccessory(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = name
            mi.state = (model.accessories.functionalOverrides[def.slot] == name) ? .on : .off
            accMenu.addItem(mi)
        }
        accItem.submenu = accMenu
        debugMenu.addItem(accItem)

        debugItem.submenu = debugMenu
        return debugItem
    }

    @objc private func debugSnapshotTeams() {
        AXService.shared.queue.async {
            let r = Result { try TeamsReader.snapshot(includeText: false) }
            Task { @MainActor in
                switch r {
                case .success(let d): self.model.showBubble("Đã lưu \((d["path"] as? String).map { ($0 as NSString).lastPathComponent } ?? "snapshot")")
                case .failure(let e): self.model.showBubble(e.localizedDescription)
                }
            }
        }
    }

    @objc private func toggleRecordCaptionSnapshots() {
        let k = CaptionReader.recordSnapshotsKey
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: k), forKey: k)
        model.showBubble(UserDefaults.standard.bool(forKey: k)
            ? "Sẽ ghi snapshot phụ đề vào ~/.deskbuddy/debug/ (có nội dung họp) từ lần ghi sau"
            : "Đã tắt ghi snapshot phụ đề")
        rebuildMenu()
    }

    @objc private func removePermissionRule(_ sender: NSMenuItem) {
        let rules = PermissionRuleStore.shared.all
        guard rules.indices.contains(sender.tag) else { return }
        PermissionRuleStore.shared.remove(rules[sender.tag])
        model.showBubble("Đã gỡ quyền \(rules[sender.tag].label)")
        rebuildMenu()
    }

    @objc private func removeAllPermissionRules() {
        PermissionRuleStore.shared.removeAll()
        model.showBubble("Đã gỡ tất cả quyền đã lưu")
        rebuildMenu()
    }

    @objc private func restartBrainFromMenu() { restartBrain() }

    private func restartBrain() {
        ChatApproval.shared.cancel()
        model.showBubble("Đang khởi động lại bộ não…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.brain.cancelLocal()
            self.brain.restart()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.model.showBubble("Bộ não đã khởi động lại ✓")
            }
        }
    }

    private func askMeetingQuestion() {
        let mid: Int64?
        if case .recording(_, let m, _) = model.meetingBar { mid = m } else { mid = nil }
        meetingQuestion.ask(meetingId: mid)
        if chatPanel?.isVisible != true { toggleDetail() }
    }

    @objc private func showLocalTrace() {
        if traceWindow == nil { traceWindow = LocalTraceWindow(history: brain.localTraces) }
        traceWindow?.present()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func debugTestWalk() { behaviorEngine.debugTriggerWalk() }
    @objc private func debugOpenGallery() { GalleryWindowController.show(accessories: model.accessories) }

    @objc private func debugTestBubble() {
        model.showBubble("⏰ 2 tiếng rồi đó, đứng dậy vươn vai chút đi!")
    }

    @objc private func debugTestReminder() {
        let fakeId = "debug-task-\(Int.random(in: 1000...9999))"
        model.showBubble("🔔 Đi tè — now", actions: [
            BubbleAction(label: "Done", taskId: fakeId, action: .done),
            BubbleAction(label: "Skip", taskId: fakeId, action: .skip),
        ], sticky: true)
    }

    @objc private func debugTestFetch() { behaviorEngine.triggerFetch() }

    @objc private func debugTestMorningBrief() {
        reminderScheduler.forceMorningBrief()
    }

    @objc private func debugTestRecording() {
        if model.isRecording { meetingMonitor.forceStop() }
        else { meetingMonitor.startFromUser() }
    }

    @objc private func debugDetectCaptions() {
        meetingMonitor.debugDetect { result in
            let path = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".deskbuddy/caption_debug.txt").path
            try? result.write(toFile: path, atomically: true, encoding: .utf8)
            self.model.showBubble("Ghi vào ~/.deskbuddy/caption_debug.txt")
        }
    }

    @objc private func debugSetAccessory(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if name == "none" {
            model.accessories.functionalOverrides = [:]
        } else if let def = ItemRegistry.shared.defs[name] {
            let slot = def.slot
            if model.accessories.functionalOverrides[slot] == name {
                model.accessories.functionalOverrides[slot] = nil
            } else {
                model.accessories.functionalOverrides[slot] = name
            }
        }
        rebuildMenu()
    }

    // MARK: - Lưu lịch Teams định kỳ

    /// Mỗi 5 phút thử đọc lịch Teams (có giới hạn, trên AX queue). Chỉ đọc được khi tab
    /// Calendar đang hiện; đọc được thì TeamsReader tự lưu vào calendar_events. Nhờ vậy chỉ cần
    /// mở Calendar một lần là pet nhắc họp được cả tuần, kể cả khi đã đóng Teams Calendar.
    private func startCalendarRefresh() {
        let t = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            AXService.shared.queue.async {
                guard AXService.shared.isTrusted, AXService.shared.runningTeams() != nil else { return }
                _ = try? TeamsReader.listCalendar(date: nil)
            }
        }
        t.tolerance = 30
        calendarRefreshTimer = t
    }
}
