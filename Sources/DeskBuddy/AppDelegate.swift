import AppKit
import SwiftUI
import ApplicationServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private let monitor = StatusMonitor()
    private let permissions = PermissionWatcher()
    private let brain = BrainSession()
    private let tokenReporter = TokenReporter.shared

    private var panel: MascotPanel!
    private var statusItem: NSStatusItem!
    private var chatPanel: ChatPanel?
    private var reminderScheduler: ReminderScheduler!
    private var behaviorEngine: BehaviorEngine!

    private var lastMood: MascotMood = .noSession
    private var previousSessionStates: [String: SessionState] = [:]
    private var meetingMonitor: MeetingMonitor!

    /// ⌥Space — toggle chat panel from any app.
    private var toggleHotkey: GlobalHotkey!
    private var recordHotkey: GlobalHotkey!
    private var catchupHotkey: GlobalHotkey!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Request Accessibility permission (cần để đọc Teams captions + chat)
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        // Unix socket server — AX proxy cho MCP
        AppSocketServer.shared.register("teams.readChat") { params in
            try teamsReadChatAX(date: params["date"] as? String ?? "today")
        }
        AppSocketServer.shared.register("teams.listChats") { params in
            try teamsListChatsAX(filter: params["filter"] as? String,
                                 limit: params["limit"] as? Int)
        }
        AppSocketServer.shared.register("teams.listCalendar") { params in
            try teamsListCalendarAX(date: params["date"] as? String)
        }
        AppSocketServer.shared.register("teams.debug") { _ in
            var info: [String: Any] = [
                "ax_trusted": AXIsProcessTrustedWithOptions(nil),
                "pid": ProcessInfo.processInfo.processIdentifier,
            ]
            // Try to get Teams window info
            if let app = NSWorkspace.shared.runningApplications
                .first(where: { $0.bundleIdentifier == "com.microsoft.teams2" }) {
                let el = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(el, 1.0)
                var ref: CFTypeRef?
                let winResult = AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &ref)
                let wins = ref as? [AXUIElement] ?? []
                info["teams_pid"] = Int(app.processIdentifier)
                info["win_ax_result"] = Int(winResult.rawValue)
                info["win_count"] = wins.count
                if let win = wins.first {
                    // Try each path and log result
                    var pathResults: [[String: Any]] = []
                    let paths: [[Int]] = [[0,0,0,0,0,0],[0,0,0,0,0],[0,0,0,0],[0,0,0],[0,0],[0]]
                    for path in paths {
                        if let node = axNavEl(win, path) {
                            let role = axStrEl(node, kAXRoleAttribute as String) ?? "?"
                            let childCount = axChildrenEl(node).count
                            pathResults.append(["path": path.map { "\($0)" }.joined(separator: ","),
                                                "role": role, "children": childCount])
                        } else {
                            pathResults.append(["path": path.map { "\($0)" }.joined(separator: ","),
                                                "role": "FAIL"])
                        }
                    }
                    info["paths"] = pathResults
                }
            }
            return info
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

        // Bộ não (phiên Claude headless) — tự loại chính nó khỏi danh sách phiên.
        brain.onMessagesChanged = { [weak self] msgs in
            self?.model.chat = msgs
        }
        brain.onError = { [weak self] err in
            self?.model.showBubble(err)
        }
        brain.start()
        // Loại phiên bộ não khỏi danh sách theo dõi.
        monitor.excludedSessionId = brain.brainSessionId

        // Cửa sổ nhân vật
        panel = MascotPanel(model: model) { [weak self] in
            guard let self else { return }
            // Tap pet khi đang ghi → dừng recording thay vì mở chat
            if self.model.isRecording {
                self.meetingMonitor.forceStop()
            } else {
                self.toggleDetail()
            }
        }
        panel.show()

        // Menu bar
        setupStatusItem()
        updateStatusIcon(.noSession)

        // Reminder scheduler
        reminderScheduler = ReminderScheduler(appModel: model, brainSession: brain)
        reminderScheduler.start()

        // Behavior engine (ngáp nhắc nghỉ, etc.)
        behaviorEngine = BehaviorEngine(appModel: model, brainSession: brain)
        behaviorEngine.mascotPanel = panel
        behaviorEngine.start()

        // Accessory manager
        model.accessories.start()

        // Meeting monitor — phát hiện Teams + ghi phụ đề
        meetingMonitor = MeetingMonitor()
        meetingMonitor.showBubble = { [weak self] text in
            self?.model.showBubble(text)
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
            self?.model.meetingBar = .recording(title: title, meetingId: meetingId, startedAt: Date())
            self?.model.accessories.functionalOverrides["head"] = "headphones"
        }
        meetingMonitor.onRecordingEnded = { [weak self] meetingId in
            guard let self else { return }
            self.model.isRecording = false
            self.model.accessories.functionalOverrides.removeValue(forKey: "head")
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
            // Phase D
            self.brain.send(
                "[meeting-summary] Cuộc họp #\(meetingId) vừa kết thúc. Dùng get_transcript(meeting_id:\(meetingId)) để đọc transcript rồi tóm tắt và lưu bằng save_meeting_summary(). Chỉ ghi những gì có trong transcript, đánh dấu (unclear) chỗ không rõ.",
                imagePaths: []
            )
            self.behaviorEngine.triggerFetch()
        }
        meetingMonitor.start()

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
            else { self.meetingMonitor.forceStartDebug() }
        }
        recordHotkey.register()

        // ⌘⇧K: catch me up
        catchupHotkey = GlobalHotkey(keyCode: 40, modifiers: [.command, .shift], id: 3) { [weak self] in
            guard let self else { return }
            let mid: Int64?
            if case .recording(_, let m, _) = self.model.meetingBar { mid = m } else { mid = nil }
            let prompt = "[catchup] Tóm tắt nhanh 10 phút gần nhất\(mid.map { " cuộc họp #\($0)" } ?? "")."
            self.brain.send(prompt, imagePaths: [])
        }
        catchupHotkey.register()

        // Prime token cache
        tokenReporter.onUpdate = { [weak self] in self?.rebuildMenu() }
        tokenReporter.fetchIfNeeded(days: 1)
        tokenReporter.fetchIfNeeded(days: 7)
        tokenReporter.fetchIfNeeded(days: 30)

        // Distributed notification: MCP yêu cầu đọc Teams chat (cần AX permission từ app)
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("vn.deskbuddy.readTeamsChat"),
            object: nil, queue: .main
        ) { [weak self] notif in
            let date = notif.userInfo?["date"] as? String ?? "today"
            let outputPath = (notif.userInfo?["output"] as? String)
                ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".deskbuddy/teams-chat-cache.json").path
            self?.handleReadTeamsChatRequest(date: date, outputPath: outputPath)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme == "deskbuddy" else { continue }
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            func q(_ k: String) -> String? { comps?.queryItems?.first(where: { $0.name == k })?.value }
            let output = q("output") ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".deskbuddy/teams-ax-cache.json").path

            switch url.host {
            case "read-teams-chat":
                handleReadTeamsChatRequest(date: q("date") ?? "today", outputPath: output)
            case "list-teams-chats":
                handleTeamsAXRequest(outputPath: output) { try teamsListChatsAX(filter: q("filter"), limit: q("limit").flatMap { Int($0) }) }
            case "list-teams-calendar":
                handleTeamsAXRequest(outputPath: output) { try teamsListCalendarAX(date: q("date")) }
            default: break
            }
        }
    }

    private func handleTeamsAXRequest(outputPath: String, fn: @escaping () throws -> Any) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try fn()
                let data = try JSONSerialization.data(withJSONObject: result, options: .prettyPrinted)
                try? data.write(to: URL(fileURLWithPath: outputPath))
            } catch {
                let err = ["error": error.localizedDescription]
                if let data = try? JSONSerialization.data(withJSONObject: err) {
                    try? data.write(to: URL(fileURLWithPath: outputPath))
                }
            }
        }
    }

    private func handleReadTeamsChatRequest(date: String, outputPath: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try teamsReadChatAX(date: date)
                let data = try JSONSerialization.data(withJSONObject: result,
                                                     options: .prettyPrinted)
                try? data.write(to: URL(fileURLWithPath: outputPath))
            } catch {
                let err = ["error": error.localizedDescription]
                if let data = try? JSONSerialization.data(withJSONObject: err) {
                    try? data.write(to: URL(fileURLWithPath: outputPath))
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel?.savePosition()
        monitor.stop()
        permissions.stop()
        brain.stop()
        reminderScheduler.stop()
        behaviorEngine.stop()
        model.accessories.stop()
        meetingMonitor.stop()
        AppSocketServer.shared.stop()
        toggleHotkey.unregister()
        recordHotkey.unregister()
        catchupHotkey.unregister()
    }

    // MARK: - Cập nhật trạng thái

    private func handleUpdate(mood: MascotMood, sessions: [SessionInfo]) {
        model.mood = mood
        model.sessions = sessions
        updateStatusIcon(mood)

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
            onStartRecording: { [weak self] in self?.meetingMonitor.forceStartDebug() },
            onStopRecording: { [weak self] in self?.meetingMonitor.forceStop() }
        )
        chatPanel = cp
        cp.show(near: panel.frame)
        model.dismissBubble()
        // User mở chat → đã thấy kết quả task, bỏ papers
        behaviorEngine.clearPapers()
        // Lần mở chat đầu tiên trong ngày → morning brief
        reminderScheduler.triggerFirstInteractionIfNeeded()
    }

    // MARK: - Menu bar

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

        let showHide = NSMenuItem(
            title: panel.isVisible ? "Hide character" : "Show character",
            action: #selector(toggleMascot), keyEquivalent: "")
        showHide.target = self
        menu.addItem(showHide)

        let dnd = NSMenuItem(title: "Do Not Disturb", action: #selector(toggleDND), keyEquivalent: "")
        dnd.target = self
        dnd.state = model.isDND ? .on : .off
        menu.addItem(dnd)

        menu.addItem(.separator())

        // Skin submenu
        let skinItem = NSMenuItem(title: "Pet skin", action: nil, keyEquivalent: "")
        let skinMenu = NSMenu()
        for skin in MascotSkin.allCases {
            let mi = NSMenuItem(title: skin.displayName, action: #selector(selectSkin(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = skin.rawValue
            mi.state = (model.skin == skin) ? .on : .off
            skinMenu.addItem(mi)
        }
        skinItem.submenu = skinMenu
        menu.addItem(skinItem)

        // Rename pet
        let renameItem = NSMenuItem(title: "Đổi tên (\(Branding.displayName))", action: #selector(renamePet), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)

        // Brain model submenu
        let modelItem = NSMenuItem(title: "Brain model", action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()
        for (label, alias) in [("Haiku (fastest)", "haiku"), ("Sonnet (balanced)", "sonnet"), ("Opus (smartest)", "opus"), ("Fable (creative)", "fable")] {
            let mi = NSMenuItem(title: label, action: #selector(selectModel(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = alias
            mi.state = (BrainSession.model == alias) ? .on : .off
            modelMenu.addItem(mi)
        }
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)

        let hookInstalled = HookInstaller.isInstalled()
        let hookItem = NSMenuItem(
            title: hookInstalled ? "Uninstall permission hook" : "Install permission hook",
            action: #selector(toggleHook), keyEquivalent: "")
        hookItem.target = self
        menu.addItem(hookItem)

        let clearChat = NSMenuItem(title: "Clear chat history", action: #selector(clearChat), keyEquivalent: "")
        clearChat.target = self
        menu.addItem(clearChat)

        let debugItem = NSMenuItem(title: "DEBUG", action: nil, keyEquivalent: "")
        let debugMenu = NSMenu()

        let walkMI = NSMenuItem(title: "Test walk", action: #selector(debugTestWalk), keyEquivalent: "")
        walkMI.target = self
        debugMenu.addItem(walkMI)

        let bubbleMI = NSMenuItem(title: "Test bubble", action: #selector(debugTestBubble), keyEquivalent: "")
        bubbleMI.target = self
        debugMenu.addItem(bubbleMI)

        let reminderMI = NSMenuItem(title: "Test reminder (Done/Skip)", action: #selector(debugTestReminder), keyEquivalent: "")
        reminderMI.target = self
        debugMenu.addItem(reminderMI)

        let fetchMI = NSMenuItem(title: "Test fetch + papers", action: #selector(debugTestFetch), keyEquivalent: "")
        fetchMI.target = self
        debugMenu.addItem(fetchMI)

        let morningBriefMI = NSMenuItem(title: "Test morning brief", action: #selector(debugTestMorningBrief), keyEquivalent: "")
        morningBriefMI.target = self
        debugMenu.addItem(morningBriefMI)

        let recMI = NSMenuItem(title: "Test recording (toggle)", action: #selector(debugTestRecording), keyEquivalent: "")
        recMI.target = self
        debugMenu.addItem(recMI)

        let restartMcpMI = NSMenuItem(title: "Restart brain + MCP", action: #selector(debugRestartBrain), keyEquivalent: "")
        restartMcpMI.target = self
        debugMenu.addItem(restartMcpMI)

        let galleryMI = NSMenuItem(title: "Sprite Gallery", action: #selector(debugOpenGallery), keyEquivalent: "")
        galleryMI.target = self
        debugMenu.addItem(galleryMI)

        debugMenu.addItem(.separator())
        let clearAcc = NSMenuItem(title: "Clear accessories", action: #selector(debugSetAccessory(_:)), keyEquivalent: "")
        clearAcc.target = self; clearAcc.representedObject = "none"
        debugMenu.addItem(clearAcc)

        let registry = ItemRegistry.shared
        for (name, def) in registry.defs.sorted(by: { $0.key < $1.key }) {
            let mi = NSMenuItem(title: "  \(name) (\(def.slot))",
                                action: #selector(debugSetAccessory(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = name
            mi.state = (model.accessories.functionalOverrides[def.slot] == name) ? .on : .off
            debugMenu.addItem(mi)
        }
        debugItem.submenu = debugMenu
        menu.addItem(debugItem)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    // MARK: - Actions

    @objc private func toggleMascot() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.show() }
        rebuildMenu()
    }

    @objc private func toggleDND() {
        model.isDND.toggle()
        if model.isDND { model.bubble = nil }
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
        BrainSession.setModel(alias)
        model.brainModel = alias
        brain.restartWithCurrentModel()
        model.showBubble("Brain model: \(alias)")
        rebuildMenu()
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
        // Gửi prompt tổng kết vào brain trước khi clear
        let summaryPrompt = """
        [daily-summary] Trước khi clear chat, hãy tổng kết ngày hôm nay thành vài đoạn ngắn gọn:
        - Hôm nay đã làm gì (dùng list_tasks và read_ledger để bổ sung)
        - Quyết định / thay đổi quan trọng
        - Việc còn dở, cần làm tiếp
        - Note quan trọng khác
        Ghi tóm tắt vào ledger bằng tool write (tạo file ~/.deskbuddy/daily/YYYY-MM-DD.md), rồi trả lời tóm tắt cho user thấy. Sau đó kết thúc bằng dòng [SUMMARY_DONE].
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
            let lastMsg = model.chat.last
            if let text = lastMsg?.text, text.contains("[SUMMARY_DONE]"), lastMsg?.streaming == false {
                // Brain xong → clear
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.model.chat.removeAll()
                    self.brain.clearSession()
                    self.model.showBubble("Chat cleared. Tóm tắt đã ghi vào ledger.")
                    self.rebuildMenu()
                }
                return
            }
            if attempts < 60 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { check() }
            } else {
                // Timeout → clear luôn
                self.model.chat.removeAll()
                self.brain.clearSession()
                self.model.showBubble("Chat cleared.")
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
        else { meetingMonitor.forceStartDebug() }
    }

    @objc private func debugRestartBrain() {
        model.showBubble("Restarting brain + MCP…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.brain.restartWithCurrentModel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.model.showBubble("Brain + MCP restarted ✓")
            }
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
}
