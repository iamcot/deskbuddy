import AppKit

@MainActor
final class LocalTraceWindow: NSWindow {
    private let scroll = NSTextView.scrollableTextView()
    private let history: LocalTraceHistory

    init(history: LocalTraceHistory) {
        self.history = history
        super.init(contentRect: NSRect(x: 0, y: 0, width: 570, height: 520),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        title = "Trace · Chat chính"
        isReleasedWhenClosed = false
        minSize = NSSize(width: 340, height: 220)
        contentView = scroll
        scroll.hasVerticalScroller = true
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.textContainerInset = NSSize(width: 12, height: 12)
            view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            view.textContainer?.widthTracksTextView = true
        }
        center()
        setFrameAutosaveName("DeskBuddyLocalTrace")
        history.onChange = { [weak self] in
            guard let self, self.isVisible else { return }
            self.refresh()
        }
    }

    func present() {
        makeKeyAndOrderFront(nil)
        refresh()
    }

    private func refresh() {
        guard let view = scroll.documentView as? NSTextView, let storage = view.textStorage else { return }
        let log = history.text
        let next = log.isEmpty ? "Chưa có lượt chat nào trong lần mở app này." : log
        let old = view.string
        guard old != next else { return }
        let follow = old.isEmpty || (view.visibleRect.maxY >= view.bounds.maxY - 8 && view.selectedRange().length == 0)
        // Replace only the changing tail, keeping earlier text and selections intact.
        let offset = old.commonPrefix(with: next, options: .literal).utf16.count
        let tail = (next as NSString).substring(from: offset)
        let styled = NSAttributedString(string: tail, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.textColor
        ])
        storage.replaceCharacters(in: NSRange(location: offset, length: storage.length - offset), with: styled)
        if follow { view.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
    }

    // DeskBuddy runs without an Edit menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let view = scroll.documentView as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "c": view.copy(nil); return true
            case "a": view.selectAll(nil); return true
            case "w": performClose(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
