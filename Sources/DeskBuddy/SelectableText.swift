import AppKit
import SwiftUI

// MARK: - SelectableText
//
// Chữ chọn được để copy, dùng NSTextView chỉ đọc thay cho SwiftUI `.textSelection`.
// Lý do (DECISIONS §8): `.textSelection` trên Markdown/Text trong ScrollView của chat làm chữ
// nhấp nháy khi bấm vào và có lúc biến mất hẳn. NSTextView tự quản vùng chọn nên không re-render
// SwiftUI khi chọn. ⌘C đi qua responder chain (ChatPanel.performKeyEquivalent).

struct SelectableText: NSViewRepresentable {
    let text: String
    var font: NSFont = .systemFont(ofSize: 13)
    /// Markdown inline (đậm, nghiêng, `code`, link) → thuộc tính; giữ nguyên xuống dòng.
    var markdown: Bool = false

    /// Bề rộng khung chữ đi theo frame do SwiftUI đặt (không để NSTextView tự giữ bề rộng cũ).
    final class WrappingTextView: NSTextView {
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            textContainer?.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
    }

    func makeNSView(context: Context) -> NSTextView {
        let tv = WrappingTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.lineBreakMode = .byWordWrapping
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.setContentHuggingPriority(.required, for: .vertical)
        apply(tv)
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        if context.coordinator.lastText != text {
            apply(tv)
            context.coordinator.lastText = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(lastText: text) }
    final class Coordinator { var lastText: String; init(lastText: String) { self.lastText = lastText } }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        // Đề xuất nil/vô hạn (lượt đo kích thước lý tưởng) → chặn ở bề rộng hợp lý, không trả 600
        // cố định: bong bóng từng tràn ra ngoài khung chat và chữ không xuống dòng.
        var maxW = proposal.width ?? 360
        if !maxW.isFinite || maxW > 2000 { maxW = 360 }
        maxW = max(maxW, 40)
        // Đo bề rộng tự nhiên (cho bong bóng người dùng co theo chữ), rồi chặn theo maxW.
        tc.containerSize = NSSize(width: maxW, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let w = min(maxW, ceil(used.width) + 1)
        // Đo lại theo bề rộng thật để chiều cao khớp số dòng.
        tc.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        return CGSize(width: w, height: ceil(lm.usedRect(for: tc).height))
    }

    private func apply(_ tv: NSTextView) {
        tv.textStorage?.setAttributedString(Self.attributed(text, font: font, markdown: markdown))
    }

    static func attributed(_ text: String, font: NSFont, markdown: Bool) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(ChatTheme.foreground)]
        guard markdown,
              let a = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return NSAttributedString(string: text, attributes: base) }
        let m = NSMutableAttributedString(attributedString: NSAttributedString(a))
        m.addAttributes(base, range: NSRange(location: 0, length: m.length))
        // Giữ đậm/nghiêng/code từ markdown inline.
        m.enumerateAttribute(.inlinePresentationIntent, in: NSRange(location: 0, length: m.length)) { v, r, _ in
            guard let raw = v as? Int else { return }
            let intent = InlinePresentationIntent(rawValue: UInt(raw))
            var f = font
            if intent.contains(.code) { f = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular) }
            if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            m.addAttribute(.font, value: f, range: r)
        }
        return m
    }
}
