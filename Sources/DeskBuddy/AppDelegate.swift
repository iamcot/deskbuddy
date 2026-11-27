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
    private var detailPopover: NSPopover?

    private var lastMood: MascotMood = .noSession
    private var previousSessionStates: [String: SessionState] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Permission watcher → cung cấp tập "chờ duyệt" cho monitor
        permissions.onChange = { [weak self] in self?.monitor.refreshNow() }
        monitor.permissionWaitingProvider = { [weak self] in
            self?.permissions.waitingSessionIDs() ?? []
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
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel?.savePosition()
        monitor.stop()
        permissions.stop()
        brain.stop()
    }

    // MARK: - Cập nhật trạng thái

    private func handleUpdate(mood: MascotMood, sessions: [SessionInfo]) {
        model.mood = mood
        model.sessions = sessions
        updateStatusIcon(mood)

        // Dọn trạng thái "chờ duyệt" cho phiên đã thoát khỏi đó
        let currentWaiting = Set(sessions.filter { $0.state == .waitingForUser }.map { $0.sessionId })
        for (sid, st) in previousSessionStates where st == .waitingForUser && !currentWaiting.contains(sid) {
            permissions.clear(sessionId: sid)
        }

        announceIfNeeded(mood: mood, sessions: sessions)

        previousSessionStates = Dictionary(uniqueKeysWithValues: sessions.map { ($0.sessionId, $0.state) })
        lastMood = mood
    }

    /// Phát bubble khi có chuyển biến đáng báo (ít làm phiền).
    private func announceIfNeeded(mood: MascotMood, sessions: [SessionInfo]) {
        guard !model.isDND else { return }

        // Phiên vừa chuyển sang chờ duyệt quyền
        let newlyWaiting = sessions.filter {
            $0.state == .waitingForUser && previousSessionStates[$0.sessionId] != .waitingForUser
        }
        // Phiên vừa xong (working/stale → idle)
        let newlyDone = sessions.filter {
            $0.state == .idle &&
            (previousSessionStates[$0.sessionId] == .working || previousSessionStates[$0.sessionId] == .stale)
        }

        let waitingCount = sessions.filter { $0.state == .waitingForUser }.count

        if !newlyWaiting.isEmpty {
            if waitingCount > 1 {
                model.showBubble("\(waitingCount) phiên đang chờ bạn duyệt")
            } else if let s = newlyWaiting.first {
                model.showBubble("\(s.name) đang chờ bạn duyệt")
            }
        } else if !newlyDone.isEmpty, let s = newlyDone.first {
            model.showBubble("\(s.name) xong rồi 🎉")
        }
    }

    private func toggleDetail() {
        if let pop = detailPopover, pop.isShown {
            pop.performClose(nil)
            detailPopover = nil
            return
        }
        let chat = ChatView(model: model) { [weak self] text in
            self?.brain.send(text)
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(rootView: chat)
        if let content = panel.contentView {
            pop.show(relativeTo: content.bounds, of: content, preferredEdge: .minY)
        }
        detailPopover = pop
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
        let header = NSMenuItem(title: "\(Branding.displayName) — \(count) phiên", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let showHide = NSMenuItem(
            title: panel.isVisible ? "Ẩn nhân vật" : "Hiện nhân vật",
            action: #selector(toggleMascot), keyEquivalent: "")
        showHide.target = self
        menu.addItem(showHide)

        let dnd = NSMenuItem(title: "Do Not Disturb", action: #selector(toggleDND), keyEquivalent: "")
        dnd.target = self
        dnd.state = model.isDND ? .on : .off
        menu.addItem(dnd)

        menu.addItem(.separator())

        let hookInstalled = HookInstaller.isInstalled()
        let hookItem = NSMenuItem(
            title: hookInstalled ? "Gỡ hook duyệt-quyền" : "Cài hook duyệt-quyền",
            action: #selector(toggleHook), keyEquivalent: "")
        hookItem.target = self
        menu.addItem(hookItem)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Thoát", action: #selector(quit), keyEquivalent: "q")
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

    @objc private func toggleHook() {
        do {
            if HookInstaller.isInstalled() {
                try HookInstaller.uninstall()
                model.showBubble("Đã gỡ hook duyệt-quyền")
            } else {
                try HookInstaller.install()
                model.showBubble("Đã cài hook. Phiên mới sẽ báo khi xin quyền.")
            }
        } catch {
            model.showBubble("Lỗi khi cập nhật hook")
        }
        rebuildMenu()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}
