import AppKit
import SwiftUI

/// NSTextView wrapped for SwiftUI — handles Enter (send), Shift+Enter (newline),
/// paste of long text, and auto-grows up to maxLines.
struct ChatInputView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var isFocused: Bool = false
    var maxLines: Int = 6
    var onSend: () -> Void = {}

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

        let scroll = NSScrollView()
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

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInputView
        let textView: NSTextView
        private var placeholderLabel: NSTextField?

        override init() { fatalError() }
        init(_ parent: ChatInputView) {
            self.parent = parent
            self.textView = NSTextView()
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            updatePlaceholder(tv)
            updateHeight(tv)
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
            return false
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
            guard let container = tv.textContainer, let lm = tv.layoutManager else { return }
            lm.ensureLayout(for: container)
            let used = lm.usedRect(for: container)
            let lineH = tv.font?.boundingRectForFont.height ?? 16
            let maxH = lineH * CGFloat(parent.maxLines) + tv.textContainerInset.height * 2
            let newH = min(max(used.height + tv.textContainerInset.height * 2, lineH + 4), maxH)

            if let scroll = tv.enclosingScrollView {
                // Chỉ update nếu thực sự đổi để tránh layout loop.
                if abs(scroll.frame.height - newH) > 0.5 {
                    scroll.frame.size.height = newH
                    // Báo SwiftUI cần layout lại.
                    scroll.invalidateIntrinsicContentSize()
                    scroll.superview?.needsLayout = true
                }
                // Bật scroll khi vượt max height.
                scroll.hasVerticalScroller = used.height + tv.textContainerInset.height * 2 > maxH
            }
        }
    }
}
