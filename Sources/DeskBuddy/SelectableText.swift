import AppKit
import SwiftUI

/// Read-only NSTextView — selectable, không trigger focus-change redraw trên nonactivatingPanel.
struct SelectableText: NSViewRepresentable {
    let attributedString: AttributedString
    var font: NSFont = .systemFont(ofSize: 13)

    func makeNSView(context: Context) -> NSTextView {
        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainerInset = .zero
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.autoresizingMask = [.width]
        // Cho phép click link mà không cần focus.
        tv.isAutomaticLinkDetectionEnabled = false
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        let ns = makeNSAttributedString()
        if tv.attributedString() != ns {
            tv.textStorage?.setAttributedString(ns)
        }
    }

    private func makeNSAttributedString() -> NSAttributedString {
        // Thử convert qua AppKit scope trước (giữ bold/italic/link).
        if let ns = try? NSAttributedString(attributedString, including: \.appKit) {
            // Inject font + color cho range nào chưa có.
            let m = NSMutableAttributedString(attributedString: ns)
            let full = NSRange(location: 0, length: m.length)
            m.enumerateAttributes(in: full) { attrs, range, _ in
                if attrs[.font] == nil { m.addAttribute(.font, value: font, range: range) }
                if attrs[.foregroundColor] == nil {
                    m.addAttribute(.foregroundColor, value: NSColor(ChatTheme.foreground), range: range)
                }
            }
            return m
        }
        // Fallback: plain text với font/color.
        let plain = String(attributedString.characters)
        return NSAttributedString(string: plain, attributes: [
            .font: font,
            .foregroundColor: NSColor(ChatTheme.foreground),
        ])
    }
}
