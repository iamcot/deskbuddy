import AppKit
import SwiftUI

/// Observable box để pass isExpanded vào SwiftUI mà không recreate view.
final class ExpandState: ObservableObject {
    @Published var isExpanded = false
}

/// Cửa sổ chat: NSPanel nổi cạnh nhân vật, KHÔNG tự đóng khi mất focus.
/// Chỉ đóng khi nhấn lại nhân vật hoặc nút X trên header. Gõ phím được (key window).
/// Nút expand: giãn full-width màn hình (giữ height), nhấn lại thu về cỡ ban đầu.
final class ChatPanel: NSPanel {
    private let baseWidth: CGFloat = 380
    private let height: CGFloat = 520

    private let model: AppModel
    private let onSend: (String, [String]) -> Void
    private let onClose: () -> Void
    private let onSelectModel: (String) -> Void

    private var hosting: NSHostingView<AnyView>!
    private var isExpanded = false
    /// Frame lúc chưa mở rộng, để thu về đúng chỗ cũ.
    private var collapsedFrame: NSRect?

    init(model: AppModel,
         onSend: @escaping (String, [String]) -> Void,
         onClose: @escaping () -> Void,
         onSelectModel: @escaping (String) -> Void = { _ in }) {
        self.model = model
        self.onSend = onSend
        self.onClose = onClose
        self.onSelectModel = onSelectModel
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: baseWidth, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        isOpaque = true
        backgroundColor = NSColor(ChatTheme.background)
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false

        hosting = DropHostingView(rootView: makeRoot())
        hosting.frame = NSRect(x: 0, y: 0, width: baseWidth, height: height)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 14
        hosting.layer?.masksToBounds = true
        hosting.layer?.isOpaque = true
        if let bg = NSColor(ChatTheme.background).cgColor as CGColor? {
            hosting.layer?.backgroundColor = bg
        }
        // Nhận kéo-thả file ảnh → đổ vào model.pendingImages.
        (hosting as? DropHostingView)?.onDropImages = { [weak self] paths in
            guard let self else { return }
            DispatchQueue.main.async { self.model.pendingImages.append(contentsOf: paths) }
        }
        contentView = hosting
    }

    private func makeRoot() -> AnyView {
        AnyView(
            ChatView(
                model: model,
                onSend: onSend,
                onClose: onClose,
                onToggleExpand: { [weak self] in self?.toggleExpand() },
                onSelectModel: onSelectModel,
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

    // Suppress title bar redraw khi panel become/resign key — nguồn gốc nháy.
    override func becomeKey() {
        super.becomeKey()
        contentView?.needsDisplay = false
    }
    override func resignKey() {
        super.resignKey()
        contentView?.needsDisplay = false
    }

    /// ⌘↑: expand/collapse — xử lý trước. Các Cmd key khác (C/V/A/Z/X) forward thẳng
    /// vào firstResponder vì nonactivatingPanel hay nuốt chúng.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 126 && event.modifierFlags.contains(.command) {
            toggleExpand()
            return true
        }
        // Forward Cmd+C/V/A/Z/X xuống firstResponder (NSTextView).
        if event.modifierFlags.contains(.command),
           let fr = firstResponder as? NSTextView {
            switch event.keyCode {
            case 8:  fr.copy(nil);              return true  // C
            case 9:  fr.paste(nil);             return true  // V
            case 0:  fr.selectAll(nil);         return true  // A
            case 6:  fr.undoManager?.undo();    return true  // Z
            case 7:  fr.cut(nil);               return true  // X
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// ESC via local NSEvent monitor — NSPanel.keyDown bị TextField nuốt mất.
    private var escMonitor: Any?

    private func installEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.keyCode == 53 else { return event }
            if self.isExpanded { self.toggleExpand() } else { self.onClose() }
            return nil  // consume event
        }
    }

    private func removeEscMonitor() {
        if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
    }

    override func orderOut(_ sender: Any?) {
        removeEscMonitor()
        super.orderOut(sender)
    }

    /// Public wrapper — called when chat is not visible and we still want to expand (e.g. after open).
    func triggerExpand() {
        guard isVisible else { return }
        toggleExpand()
    }

    /// Mở rộng full (width + height, chừa lề) / thu về cỡ ban đầu.
    private func toggleExpand() {
        // Chọn màn hình chứa panel (robust hơn self.screen cho borderless panel).
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) }
            ?? self.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let gap: CGFloat = 8

        if !isExpanded {
            collapsedFrame = frame
            isExpanded = true
            // Full màn hình, chừa lề mỗi bên.
            let newFrame = NSRect(
                x: visible.minX + gap,
                y: visible.minY + gap,
                width: visible.width - gap * 2,
                height: visible.height - gap * 2
            )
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
        installEscMonitor()
    }
}

/// NSHostingView nhận kéo-thả file ảnh (SwiftUI .onDrop không hoạt động tin cậy
/// trên nonactivatingPanel). Lọc file ảnh, trả path qua onDropImages.
///
/// Cũng chống NHÁY TRẮNG khi click text có `.textSelection(.enabled)`:
/// textSelection tạo một NSTextView ẩn; click vào nó đổi firstResponder của
/// window. Với panel `isOpaque=false` + `backgroundColor=.clear`, AppKit xoá
/// backing store của window về clear trong chu kỳ redraw rồi mới composite lại
/// layer → lộ 1 frame trắng. Layer opaque + bỏ focus ring để cắt nguồn redraw.
final class DropHostingView: NSHostingView<AnyView> {
    var onDropImages: (([String]) -> Void)?
    private let imageExts: Set<String> = ["png","jpg","jpeg","gif","webp","heic","heif","bmp","tiff"]

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL])
    }
    @MainActor required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

    // Click vào hidden NSTextView (do `.textSelection` tạo) đổi first-responder
    // → AppKit vẽ focus ring quanh hosting view → kéo theo 1 lần redraw/erase
    // làm lộ nền clear của window (nháy trắng). Bỏ focus-ring ở đây để cắt
    // nguồn redraw đó. (NSTextView con tự quản selection, không cần ring này.)
    override func drawFocusRingMask() { /* no-op → no focus ring, no flash */ }
    override var focusRingMaskBounds: NSRect { .zero }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        imagePaths(from: sender).isEmpty ? [] : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = imagePaths(from: sender)
        guard !paths.isEmpty else { return false }
        onDropImages?(paths)
        return true
    }
    private func imagePaths(from sender: NSDraggingInfo) -> [String] {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        else { return [] }
        return urls.filter { imageExts.contains($0.pathExtension.lowercased()) }.map { $0.path }
    }
}
