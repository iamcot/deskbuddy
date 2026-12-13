import AppKit
import SwiftUI
import MarkdownUI

// MARK: - CopyButton

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11))
                .foregroundColor(copied ? .green : .secondary)
        }
        .buttonStyle(.plain)
        .help("Copy")
    }
}

// MARK: - ChatMessageView

/// Một lượt chat. Cache rendered AttributedString để tránh re-run linkifyPaths
/// (FileManager.fileExists) mỗi lần SwiftUI re-render — đó là nguyên nhân nháy.
struct ChatMessageView: View {
    @State private var showBalances = true
    let message: ChatMessage

    struct CachedSeg: Identifiable {
        let id: String
        let kind: MessageSegment.Kind
        let content: String
        let isDiff: Bool
    }
    @State private var cached: [CachedSeg] = []
    @State private var hovering = false
    /// Bấm "Chọn chữ" → đổi Markdown sang SelectableText để bôi đen (Markdown không chọn được
    /// mà không nhấp nháy). Bấm lại hoặc copy xong thì về như cũ.
    @State private var selecting = false
    @State private var showRoute = false

    var body: some View {
        Group {
            if message.role == .user { userBubble } else { assistantBubble }
        }
        .onHover { hovering = $0 }
        .onAppear { rebuild() }
        .onChange(of: message.text) { _, _ in rebuild() }
        .onChange(of: message.toolCalls.count) { _, _ in rebuild() }
    }

    private func rebuild() {
        cached = MessageSegment.parse(message.text).map { seg in
            CachedSeg(id: seg.id.uuidString, kind: seg.kind, content: seg.content, isDiff: seg.isDiff)
        }
    }

    // MARK: User bubble

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .trailing, spacing: 6) {
                // layoutPriority: bong bóng nhận bề rộng còn lại trước Spacer, chữ xuống dòng trong đó.
                ForEach(message.imagePaths, id: \.self) { path in
                    if let img = NSImage(contentsOfFile: path) {
                        Image(nsImage: img).resizable().scaledToFit()
                            .frame(maxWidth: 220, maxHeight: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                            .help("Open image")
                    }
                }
                if !message.text.isEmpty {
                    // Bôi đen để copy một phần (⌘C / chuột phải > Copy). NSTextView chỉ đọc,
                    // không dùng .textSelection (nhấp nháy, có lúc mất chữ).
                    SelectableText(text: message.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(ChatTheme.userBubble))
                    CopyButton(text: message.text).opacity(hovering ? 1 : 0)
                }
            }
            .layoutPriority(1)
        }
    }

    // MARK: Assistant bubble

    private var assistantBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let route = message.route {
                Button(route.label) { showRoute.toggle() }
                    .font(.caption.monospaced()).buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .popover(isPresented: $showRoute) {
                        Text(route.reason + " · " + route.skill).padding()
                    }
            }
            if let source = message.investmentSourceLabel {
                Text(source)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !message.toolCalls.isEmpty {
                ToolCallsBlock(calls: message.toolCalls)
                if message.streaming && message.toolCalls.allSatisfy({ $0.status == .done }) {
                    Text("Đang tổng hợp…").font(.caption).foregroundStyle(.secondary)
                }
            } else if let source = message.localSourceLabel {
                Label(source, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !message.text.isEmpty {
                ForEach(cached) { seg in
                    switch seg.kind {
                    case .text:
                        if selecting {
                            SelectableText(text: seg.content, markdown: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Markdown(seg.content)
                                .markdownTheme(.cotlet)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .code:
                        CodeBlock(code: seg.content, isDiff: seg.isDiff)
                    }
                }
            } else if message.streaming && message.toolCalls.isEmpty {
                if let route = message.route, route.marketAccess == true {
                    Text("Đang chờ \(route.model.capitalized)…").foregroundColor(.secondary)
                } else {
                    Text("…").foregroundColor(.secondary)
                }
            }
            // Copy cả tin (markdown gốc) — hiện khi rê chuột, không chiếm chỗ khi đang stream.
            if let balances = message.sessionBalances {
                DisclosureGroup("Số dư tài khoản · VND", isExpanded: $showBalances) {
                    Text(verbatim: balances)
                        .monospacedDigit()
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .privacySensitive()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            if !message.text.isEmpty && !message.streaming {
                HStack(spacing: 10) {
                    CopyButton(text: message.text)
                    Button {
                        selecting.toggle()
                    } label: {
                        Image(systemName: selecting ? "text.badge.checkmark" : "selection.pin.in.out")
                            .font(.system(size: 11))
                            .foregroundColor(selecting ? .accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(selecting ? "Xong (về hiển thị đẹp)" : "Chọn chữ để copy một phần")
                }
                .opacity(hovering || selecting ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Markdown theme

extension Theme {
    @MainActor static let cotlet = Theme.gitHub
        .text { FontSize(13) }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(12)
            BackgroundColor(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        }
        .link { ForegroundColor(.accentColor) }
}

// MARK: - ToolCallsBlock

private struct ToolCallsBlock: View {
    let calls: [ToolCall]
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                    Text("\(calls.count) tool call\(calls.count > 1 ? "s" : "")")
                        .font(.system(size: 11, design: .monospaced))
                }
                .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)

            if expanded {
                ForEach(calls) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            statusDot(c.status)
                            Text(c.label)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        switch c.detail {
                        case .code(let s): CodeBlock(code: s, isDiff: false)
                        case .diff(let s): CodeBlock(code: s, isDiff: true)
                        case .none: EmptyView()
                        }
                    }
                    .padding(.leading, 12)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(ChatTheme.toolBlock))
    }

    @ViewBuilder private func statusDot(_ s: ToolCall.Status) -> some View {
        switch s {
        case .running:
            ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundColor(.green)
        case .error:
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundColor(.red)
        }
    }
}

// MARK: - MessageSegment

struct MessageSegment: Identifiable {
    enum Kind { case text, code }
    let id = UUID()
    let kind: Kind
    let content: String
    let isDiff: Bool

    static func parse(_ text: String) -> [MessageSegment] {
        var out: [MessageSegment] = []
        let lines = text.components(separatedBy: "\n")
        var buf: [String] = []
        var inCode = false
        var lang = ""

        func flushText() {
            let s = buf.joined(separator: "\n")
            if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(MessageSegment(kind: .text, content: s, isDiff: false))
            }
            buf.removeAll()
        }
        func flushCode() {
            let s = buf.joined(separator: "\n")
            let diff = lang.lowercased() == "diff" || looksLikeDiff(s)
            out.append(MessageSegment(kind: .code, content: s, isDiff: diff))
            buf.removeAll()
        }

        for line in lines {
            if line.hasPrefix("```") {
                if inCode { flushCode(); inCode = false; lang = "" }
                else { flushText(); inCode = true; lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
            } else { buf.append(line) }
        }
        if inCode { flushCode() } else { flushText() }
        return out.isEmpty ? [MessageSegment(kind: .text, content: text, isDiff: false)] : out
    }

    private static func looksLikeDiff(_ s: String) -> Bool {
        let lines = s.components(separatedBy: "\n")
        let marked = lines.filter { $0.hasPrefix("+") || $0.hasPrefix("-") || $0.hasPrefix("@@") }
        return lines.contains { $0.hasPrefix("@@") } || marked.count >= 2
    }
}

// MARK: - CodeBlock

struct CodeBlock: View {
    let code: String
    var isDiff: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 0) {
                        if isDiff {
                            Text(sign(line))
                                .frame(width: 16, alignment: .center)
                                .foregroundColor(signColor(line))
                        }
                        Text(bodyText(line).isEmpty ? " " : bodyText(line))
                            .foregroundColor(ChatTheme.foreground)
                            .padding(.leading, isDiff ? 2 : 10)
                            .padding(.trailing, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.vertical, 1)
                    .background(diffBackground(line))
                }
            }
            .padding(.vertical, 6)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(ChatTheme.codeBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ChatTheme.divider, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            CopyButton(text: copyText).padding(4)
        }
    }

    private var copyText: String {
        guard isDiff else { return code }
        return lines.map { bodyText($0) }.joined(separator: "\n")
    }

    private var lines: [String] { code.components(separatedBy: "\n") }

    private func sign(_ line: String) -> String {
        if line.hasPrefix("+") { return "+" }
        if line.hasPrefix("-") { return "–" }
        return ""
    }
    private func signColor(_ line: String) -> Color {
        if line.hasPrefix("+") { return ChatTheme.diffAddFg }
        if line.hasPrefix("-") { return ChatTheme.diffDelFg }
        return ChatTheme.foreground
    }
    private func bodyText(_ line: String) -> String {
        guard isDiff else { return line }
        if line.hasPrefix("+") || line.hasPrefix("-") { return String(line.dropFirst()) }
        return line
    }

    private func diffBackground(_ line: String) -> Color {
        guard isDiff else { return .clear }
        if line.hasPrefix("+") { return ChatTheme.diffAddBg }
        if line.hasPrefix("-") { return ChatTheme.diffDelBg }
        return .clear
    }
}
