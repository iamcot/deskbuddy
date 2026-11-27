import AppKit
import SwiftUI

/// Cửa sổ chat: NSPanel nổi cạnh nhân vật, KHÔNG tự đóng khi mất focus.
/// Chỉ đóng khi nhấn lại nhân vật hoặc nút X trên header. Gõ phím được (key window).
/// Nút expand: giãn full-width màn hình (giữ height), nhấn lại thu về cỡ ban đầu.
final class ChatPanel: NSPanel {
    private let baseWidth: CGFloat = 380
    private let height: CGFloat = 520

    private let model: AppModel
    private let onSend: (String) -> Void
    private let onClose: () -> Void

    private var hosting: NSHostingView<AnyView>!
    private var isExpanded = false
    /// Frame lúc chưa mở rộng, để thu về đúng chỗ cũ.
    private var collapsedFrame: NSRect?

    init(model: AppModel, onSend: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.model = model
        self.onSend = onSend
        self.onClose = onClose
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: baseWidth, height: height),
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

        hosting = NSHostingView(rootView: makeRoot())
        hosting.frame = NSRect(x: 0, y: 0, width: baseWidth, height: height)
        contentView = hosting
    }

    private func makeRoot() -> AnyView {
        AnyView(
            ChatView(
                model: model,
                onSend: onSend,
                onClose: onClose,
                onToggleExpand: { [weak self] in self?.toggleExpand() },
                isExpanded: isExpanded
            )
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(ChatTheme.background)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
        )
    }

    private func refreshContent() { hosting.rootView = makeRoot() }

    // Chat cần gõ phím → cho phép thành key window (nhưng không "main").
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Mở rộng full-width / thu về cỡ ban đầu. Giữ nguyên height.
    private func toggleExpand() {
        // Chọn màn hình chứa panel (robust hơn self.screen cho borderless panel).
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) }
            ?? self.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let gap: CGFloat = 8

        if !isExpanded {
            collapsedFrame = frame
            isExpanded = true
            let w = visible.width - gap * 2
            // Giữ height. Neo theo ĐÁY panel hiện tại, nhưng clamp để KHÔNG vượt
            // mép trên/dưới vùng nhìn (tránh đụng cạnh trên khi panel đang ở cao).
            let bottom = frame.minY
            var y = bottom
            let maxY = visible.maxY - height - gap   // y lớn nhất để đỉnh không tràn trên
            let minY = visible.minY + gap
            y = min(y, maxY)
            y = max(y, minY)
            let newFrame = NSRect(x: visible.minX + gap, y: y, width: w, height: height)
            refreshContent()
            setFrame(newFrame, display: true, animate: true)
        } else {
            isExpanded = false
            let target = collapsedFrame ?? NSRect(
                x: visible.maxX - baseWidth - gap, y: frame.minY, width: baseWidth, height: height)
            refreshContent()
            setFrame(target, display: true, animate: true)
        }
    }

    /// Hiện panel NGAY TRÊN ĐẦU nhân vật, cách một tí, tự nhích vào mép màn hình.
    func show(near mascotFrame: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(mascotFrame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 8

        // Mở ở trạng thái thu gọn.
        if isExpanded { isExpanded = false; refreshContent() }
        setContentSize(NSSize(width: baseWidth, height: height))

        // Con mèo thật vẽ lệch xuống trong frame 180 (offset y ~+34 trong SwiftUI),
        // nên ĐỈNH mèo thật nằm thấp hơn mascotFrame.maxY. Bù lại để chat ôm sát đầu.
        // mascotTopInset lớn → chat tụt xuống gần mèo hơn.
        let mascotTopInset: CGFloat = 64   // phần trống phía trên mèo trong frame
        let mascotTopY = mascotFrame.maxY - mascotTopInset
        let mascotCenterX = mascotFrame.midX

        // Canh ngang: tâm panel ~ tâm mèo, nhưng ưu tiên không tràn lề.
        var x = mascotCenterX - baseWidth / 2
        x = min(x, visible.maxX - baseWidth - gap)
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
