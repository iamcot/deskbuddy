import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private let monitor = StatusMonitor()
    private let permissions = PermissionWatcher()
    private let brain = BrainSession()

    private var panel: MascotPanel!
    private var statusItem: NSStatusItem!
    private var chatPanel: ChatPanel?
    private var reminderScheduler: ReminderScheduler!
    private var behaviorEngine: BehaviorEngine!

    private var lastMood: MascotMood = .noSession
    private var previousSessionStates: [String: SessionState] = [:]

    /// ⌥Space — toggle chat panel from any app.
    private var toggleHotkey: GlobalHotkey!

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        panel = MascotPanel(model: model) { [weak self] in self?.toggleDetail() }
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

        // Global hotkeys (work from any app).
        // ⌥Space: toggle chat panel.
        toggleHotkey = GlobalHotkey(keyCode: 49, modifiers: .option, id: 1) { [weak self] in
            self?.toggleDetail()
        }
        toggleHotkey.register()
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel?.savePosition()
        monitor.stop()
        permissions.stop()
        brain.stop()
        reminderScheduler.stop()
        behaviorEngine.stop()
        toggleHotkey.unregister()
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
                // Khác chữ theo lý do chờ (cùng mood attention).
                let reason = s.waitingMessage ?? "is waiting for you"
                model.showBubble("\(s.name) \(reason)")
            }
        } else if !newlyDone.isEmpty, let s = newlyDone.first {
            model.showBubble("\(s.name) is done 🎉")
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
            onSelectModel: { [weak self] alias in self?.applyModel(alias) }
        )
        chatPanel = cp
        cp.show(near: panel.frame)
        model.dismissBubble()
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
        button.image = Self.dot(color)
        button.image?.isTemplate = false
        rebuildMenu()
    }

    private static func dot(_ color: NSColor) -> NSImage {
        let size = CGSize(width: 12, height: 12)
        let img = NSImage(size: size)
        img.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 10, height: 10)).fill()
        img.unlockFocus()
        return img
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let count = model.sessions.count
        let header = NSMenuItem(title: "\(Branding.displayName) — \(count) session(s)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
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

        // Brain model submenu
        let modelItem = NSMenuItem(title: "Brain model", action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()
        for (label, alias) in [("Sonnet (cheaper)", "sonnet"), ("Opus (smartest)", "opus"), ("Fable (fastest)", "fable")] {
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
}
