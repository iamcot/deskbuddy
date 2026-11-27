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

    /// Hiện panel NGAY TRÊN ĐẦU nhân vật, cách một tí, tự nhích vào mép màn hình.
    func show(near mascotFrame: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(mascotFrame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 8

        // Con mèo thật vẽ lệch xuống trong frame 180 (offset y ~+34 trong SwiftUI),
        // nên ĐỈNH mèo thật nằm thấp hơn mascotFrame.maxY. Bù lại để chat ôm sát đầu.
        // mascotTopInset lớn → chat tụt xuống gần mèo hơn.
        let mascotTopInset: CGFloat = 64   // phần trống phía trên mèo trong frame
        let mascotTopY = mascotFrame.maxY - mascotTopInset
        let mascotCenterX = mascotFrame.midX

        // Canh ngang: tâm panel ~ tâm mèo, nhưng ưu tiên không tràn lề.
        var x = mascotCenterX - width / 2
        x = min(x, visible.maxX - width - gap)
        x = max(x, visible.minX + gap)

        // Canh dọc: đáy panel ngay trên đỉnh mèo, cách `gap` (nhỏ → sát mèo).
        var y = mascotTopY + gap
        if y + height > visible.maxY - gap {
            // tràn trên → đặt dưới mèo
            y = mascotFrame.minY - height - gap
        }
        y = min(y, visible.maxY - height - gap)
        y = max(y, visible.minY + gap)

        setFrameOrigin(NSPoint(x: x, y: y))
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
