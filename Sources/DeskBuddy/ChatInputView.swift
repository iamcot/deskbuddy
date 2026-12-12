import AppKit
import SwiftUI

/// NSScrollView nhận intrinsicContentSize từ content height — SwiftUI dùng để sizing đúng.
private class IntrinsicScrollView: NSScrollView {
    override var intrinsicContentSize: NSSize {
        guard let tv = documentView as? NSTextView,
              let lm = tv.layoutManager,
              let container = tv.textContainer else {
            return NSSize(width: NSView.noIntrinsicMetric, height: 22)
        }
        lm.ensureLayout(for: container)
        let used = lm.usedRect(for: container)
        let h = max(used.height + tv.textContainerInset.height * 2, 22)
        return NSSize(width: NSView.noIntrinsicMetric, height: h)
    }
}


/// paste of long text, and auto-grows up to maxLines.
struct ChatInputView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var isFocused: Bool = false
    var maxLines: Int = 6
    var onSend: () -> Void = {}
    var onLongPaste: ((String) -> Void)?
    var onSlashQuery: ((String?) -> Void)?  // nil = ẩn menu, String = query sau "/"
    /// ↑ (-1) / ↓ (+1) / Tab (0 = chọn) khi menu lệnh "/" đang mở. Trả true nếu đã xử lý.
    var onSlashKey: ((Int) -> Bool)?
    /// Tin người dùng đã gửi, cũ → mới. ↑ khi ô trống gọi lại tin trước, ↓ đi tới / về bản nháp.
    var history: [String] = []

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = context.coordinator.textView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.isEditable = true
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 13)
        tv.textColor = NSColor(ChatTheme.foreground)
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]

        let scroll = IntrinsicScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = tv
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = context.coordinator.textView
        context.coordinator.parent = self

        // Sync text nếu khác (tránh vòng lặp).
        if tv.string != text {
            tv.string = text
            context.coordinator.updateHeight(tv)
        }

        // Focus
        if isFocused && tv.window?.firstResponder != tv {
            tv.window?.makeFirstResponder(tv)
        }

        // Placeholder
        context.coordinator.updatePlaceholder(tv)
    }

    // MARK: - Coordinator

    /// NSTextView subclass để intercept paste.
    final class ChatTextView: NSTextView {
        weak var coordinator: Coordinator?
        private let longPasteThreshold = 500
        private let imageExts: Set<String> = ["png","jpg","jpeg","gif","webp","heic","heif","bmp","tiff"]

        override func paste(_ sender: Any?) {
            let pb = NSPasteboard.general
            // Force plain text — tránh NSTextView tự chọn RTF/file từ iTerm hay app khác.
            guard let str = pb.string(forType: .string) else {
                super.paste(sender); return
            }
            if str.count >= longPasteThreshold {
                coordinator?.handleLongPaste(str)
            } else {
                insertText(str, replacementRange: selectedRange())
            }
        }

        // Drag ảnh vào ô input → chèn path text, không phải thumbnail/attachment.
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            imagePaths(from: sender).isEmpty ? super.draggingEntered(sender) : .copy
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let paths = imagePaths(from: sender)
            guard !paths.isEmpty else { return super.performDragOperation(sender) }
            insertText(paths.joined(separator: "\n"), replacementRange: selectedRange())
            return true
        }

        private func imagePaths(from sender: NSDraggingInfo) -> [String] {
            guard let urls = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            else { return [] }
            return urls.filter { imageExts.contains($0.pathExtension.lowercased()) }.map { $0.path }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInputView
        let textView: ChatTextView
        private var placeholderLabel: NSTextField?
        private var historyIndex: Int?
        private var draft = ""
        private var settingFromHistory = false

        override init() { fatalError() }
        init(_ parent: ChatInputView) {
            self.parent = parent
            self.textView = ChatTextView()
            super.init()
            self.textView.coordinator = self
        }

        func handleLongPaste(_ text: String) {
            parent.onLongPaste?(text)
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if !settingFromHistory { historyIndex = nil }   // người dùng sửa → thôi duyệt lịch sử
            parent.text = tv.string
            updatePlaceholder(tv)
            updateHeight(tv)
            // Slash command detection
            let str = tv.string
            if str.hasPrefix("/") {
                parent.onSlashQuery?(String(str.dropFirst()))
            } else {
                parent.onSlashQuery?(nil)
            }
        }

        // Enter → send; Shift+Enter → newline; Cmd+Enter → send.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                if shift {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSend()
                return true
            }
            if selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
                parent.onSend()
                return true
            }
            // Menu lệnh "/" đang mở (một dòng, bắt đầu bằng "/") → ↑↓ chọn lệnh, Tab chọn.
            let s = textView.string
            if s.hasPrefix("/"), !s.contains("\n"), let k = parent.onSlashKey {
                if selector == #selector(NSResponder.moveUp(_:)), k(-1) { return true }
                if selector == #selector(NSResponder.moveDown(_:)), k(1) { return true }
                if selector == #selector(NSResponder.insertTab(_:)), k(0) { return true }
            }
            if selector == #selector(NSResponder.moveUp(_:)) { return recallHistory(textView, older: true) }
            if selector == #selector(NSResponder.moveDown(_:)) { return recallHistory(textView, older: false) }
            // ↑↓ while slash menu is open → let ChatView handle via onSlashQuery
            return false
        }

        /// ↑: chỉ khi ô trống hoặc đang duyệt lịch sử, và con trỏ ở dòng đầu (để ↑ trong tin
        /// nhiều dòng vẫn di chuyển con trỏ bình thường). ↓: chỉ khi đang duyệt, con trỏ ở dòng cuối.
        func recallHistory(_ tv: NSTextView, older: Bool) -> Bool {
            let str = tv.string
            if str.hasPrefix("/") { return false }
            let history = parent.history
            guard !history.isEmpty else { return false }
            let caret = min(tv.selectedRange().location, (str as NSString).length)
            let ns = str as NSString
            if older {
                guard historyIndex != nil || str.isEmpty else { return false }
                guard ns.range(of: "\n", range: NSRange(location: 0, length: caret)).location == NSNotFound else { return false }
                let next: Int
                if let i = historyIndex { next = max(0, i - 1) } else { draft = str; next = history.count - 1 }
                setText(tv, history[next]); historyIndex = next
                return true
            } else {
                guard let i = historyIndex else { return false }
                guard ns.range(of: "\n", range: NSRange(location: caret, length: ns.length - caret)).location == NSNotFound else { return false }
                if i + 1 < history.count {
                    setText(tv, history[i + 1]); historyIndex = i + 1
                } else {
                    setText(tv, draft); historyIndex = nil
                }
                return true
            }
        }

        private func setText(_ tv: NSTextView, _ s: String) {
            settingFromHistory = true
            tv.string = s
            tv.setSelectedRange(NSRange(location: (s as NSString).length, length: 0))
            parent.text = s
            updatePlaceholder(tv)
            updateHeight(tv)
            settingFromHistory = false
        }

        func updatePlaceholder(_ tv: NSTextView) {
            if tv.string.isEmpty {
                if placeholderLabel == nil {
                    let lbl = NSTextField(labelWithString: "")
                    lbl.font = .systemFont(ofSize: 13)
                    lbl.textColor = .placeholderTextColor
                    lbl.isBezeled = false
                    lbl.drawsBackground = false
                    lbl.isEditable = false
                    lbl.isSelectable = false
                    tv.addSubview(lbl)
                    placeholderLabel = lbl
                }
                placeholderLabel?.stringValue = parent.placeholder
                placeholderLabel?.frame = NSRect(x: 0, y: 2, width: tv.bounds.width, height: 18)
                placeholderLabel?.isHidden = false
            } else {
                placeholderLabel?.isHidden = true
            }
        }

        func updateHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let container = tv.textContainer else { return }
            lm.ensureLayout(for: container)
            let used = lm.usedRect(for: container)
            let lineH = tv.font?.boundingRectForFont.height ?? 16
            let maxH = lineH * CGFloat(parent.maxLines) + tv.textContainerInset.height * 2
            let overMax = used.height + tv.textContainerInset.height * 2 > maxH

            if let scroll = tv.enclosingScrollView {
                scroll.hasVerticalScroller = overMax
                scroll.invalidateIntrinsicContentSize()
            }
        }
    }
}
