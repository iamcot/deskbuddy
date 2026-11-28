import AppKit
import SwiftUI

/// Read-only NSTextView dùng để hiển thị + cho phép select/copy text,
/// mà không trigger focus-change redraw trên nonactivatingPanel.
struct SelectableText: NSViewRepresentable {
    let attributedString: AttributedString
    var font: NSFont = .systemFont(ofSize: 13)

    func makeNSView(context: Context) -> NSScrollView {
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
        tv.font = font

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let ns = try? NSAttributedString(attributedString, including: \.appKit)
        tv.textStorage?.setAttributedString(ns ?? NSAttributedString(string: String(attributedString.characters)))
        tv.font = font
        // Fit height to content.
        tv.sizeToFit()
        let h = tv.frame.height
        if abs(scroll.frame.height - h) > 0.5 {
            scroll.frame.size.height = h
            scroll.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let tv = nsView.documentView as? NSTextView else { return nil }
        tv.sizeToFit()
        return CGSize(width: proposal.width ?? tv.frame.width, height: tv.frame.height)
    }
}
