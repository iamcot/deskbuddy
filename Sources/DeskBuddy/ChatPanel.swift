import AppKit
import SwiftUI

/// Cửa sổ chat: NSPanel nổi cạnh nhân vật, KHÔNG tự đóng khi mất focus.
/// Chỉ đóng khi nhấn lại nhân vật hoặc nút X trên header. Gõ phím được (key window).
final class ChatPanel: NSPanel {
    private let width: CGFloat = 380
    private let height: CGFloat = 520

    init(model: AppModel, onSend: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false

        let root = ChatView(model: model, onSend: onSend, onClose: onClose)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .windowBackgroundColor))
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        contentView = hosting
    }

    // Chat cần gõ phím → cho phép thành key window (nhưng không "main").
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Hiện panel NGAY TRÊN ĐẦU nhân vật, tự nhích vào trong nếu chạm mép màn hình.
    func show(near mascotFrame: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(mascotFrame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 10

        // Canh ngang: giữa panel thẳng giữa nhân vật.
        var x = mascotFrame.midX - width / 2
        // Không tràn mép phải / trái (chừa lề).
        x = min(x, visible.maxX - width - gap)
        x = max(x, visible.minX + gap)

        // Canh dọc: panel nằm NGAY TRÊN đầu nhân vật.
        var y = mascotFrame.maxY + gap
        // Nếu tràn trên (mèo ở sát đỉnh) thì đặt xuống dưới nhân vật.
        if y + height > visible.maxY - gap {
            y = mascotFrame.minY - height - gap
        }
        // Nếu vẫn tràn (màn thấp) thì ghim trong vùng nhìn.
        y = min(y, visible.maxY - height - gap)
        y = max(y, visible.minY + gap)

        setFrameOrigin(NSPoint(x: x, y: y))
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
