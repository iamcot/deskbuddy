import AppKit
import SwiftUI

/// Cửa sổ nhân vật: NSPanel nổi, không viền, không cướp focus, kéo thả được, nhớ vị trí.
/// Tự phân biệt click (mở chat) vs drag (bứng mèo đi chỗ khác): nếu chuột di quá
/// `dragThreshold` thì coi là kéo và KHÔNG mở chat.
final class MascotPanel: NSPanel {
    private let posKey = "deskbuddy.mascot.origin"
    private let onTap: () -> Void

    private var didDrag = false
    private var dragDX: CGFloat = 0   // tổng dịch chuyển tích luỹ khi kéo
    private var dragDY: CGFloat = 0
    private let dragThreshold: CGFloat = 4       // px vượt ngưỡng này = kéo, không phải click

    init(model: AppModel, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Tự xử kéo ở mouseDragged nên KHÔNG dùng isMovableByWindowBackground
        // (nó nuốt mất phân biệt click/drag).
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true

        let root = MascotRootView(model: model)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 180, height: 180)
        // Tự resize panel khi SwiftUI content thay đổi (bubble hiện/ẩn)
        hosting.sizingOptions = [.intrinsicContentSize]
        contentView = hosting

        // Observe hosting size để resize panel, giữ nguyên bottom-left corner
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                               object: hosting, queue: .main) { [weak self] _ in
            guard let self, let hosting = self.contentView else { return }
            let newH = hosting.frame.height
            let oldH = self.frame.height
            if newH > 0 && abs(newH - oldH) > 1 {
                var f = self.frame
                f.size.height = newH
                self.setFrame(f, display: true, animate: false)
            }
        }

        restorePosition()
    }

    // Không bao giờ thành key window chính (không cướp focus), nhưng vẫn nhận chuột.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var onHomeChanged: ((NSPoint) -> Void)?

    func show() {
        recoverIfNeeded()
        orderFrontRegardless()
    }

    /// Di chuyển panel đến điểm đến theo animation (30fps, ~40pt/s).
    /// Callback onDone gọi khi đến nơi hoặc bị cancel.
    private var walkTimer: Timer?
    private var walkTarget: NSPoint?

    func walkTo(_ target: NSPoint, onDone: (() -> Void)? = nil) {
        walkTimer?.invalidate()
        walkTarget = target
        let speed: CGFloat = 40.0 / 30.0  // pt mỗi frame ở 30fps
        walkTimer = Timer.scheduledTimer(withTimeInterval: 1/30.0, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let cur = self.frame.origin
            let dx = target.x - cur.x
            let dy = target.y - cur.y
            let dist = sqrt(dx*dx + dy*dy)
            if dist <= speed {
                self.setFrameOrigin(target)
                t.invalidate()
                self.walkTimer = nil
                self.walkTarget = nil
                onDone?()
            } else {
                let nx = cur.x + dx/dist * speed
                let ny = cur.y + dy/dist * speed
                self.setFrameOrigin(NSPoint(x: nx, y: ny))
            }
        }
    }

    func stopWalking() {
        walkTimer?.invalidate()
        walkTimer = nil
        walkTarget = nil
    }

    var isWalking: Bool { walkTimer != nil }

    // MARK: - Kéo thả vs click

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        dragDX = 0
        dragDY = 0
    }

    override func mouseDragged(with event: NSEvent) {
        // Dùng delta tương đối của sự kiện (mượt, không lệch con trỏ như so toạ độ tuyệt đối).
        dragDX += event.deltaX
        dragDY += event.deltaY
        if !didDrag && (abs(dragDX) > dragThreshold || abs(dragDY) > dragThreshold) {
            didDrag = true
        }
        if didDrag {
            // deltaY của AppKit hướng xuống; frame gốc toạ độ hướng lên → trừ dy.
            let o = frame.origin
            setFrameOrigin(NSPoint(x: o.x + event.deltaX, y: o.y - event.deltaY))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            savePosition()
        } else {
            onTap()
        }
        didDrag = false
    }

    override func rightMouseUp(with event: NSEvent) {
        let menu = NSMenu()
        let hide = NSMenuItem(title: "Ẩn Cotlet", action: #selector(hidePet), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        NSMenu.popUpContextMenu(menu, with: event, for: contentView!)
    }

    @objc private func hidePet() {
        orderOut(nil)
    }

    // MARK: - Nhớ vị trí

    private func restorePosition() {
        if let s = UserDefaults.standard.string(forKey: posKey) {
            let p = NSPointFromString(s)
            setFrameOrigin(p)
        } else {
            resetPosition()
        }
    }

    // Only the pet at the bottom of the panel matters, not the variable-height bubble.
    nonisolated static func reachable(_ frame: NSRect, screens: [NSRect]) -> Bool {
        let center = NSPoint(x: frame.midX, y: frame.minY + min(90, frame.height / 2))
        return screens.contains { $0.insetBy(dx: 30, dy: 30).contains(center) }
    }

    func recoverIfNeeded() {
        if !Self.reachable(frame, screens: NSScreen.screens.map { $0.visibleFrame }) {
            resetPosition()
        }
    }

    func resetPosition() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        stopWalking()
        let bounds = screen.visibleFrame
        setFrameOrigin(NSPoint(x: bounds.maxX - frame.width - 20, y: bounds.minY + 80))
        savePosition()
    }

    func savePosition() {
        onHomeChanged?(frame.origin)
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: posKey)
    }
}
