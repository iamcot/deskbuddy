import SwiftUI

/// Một lượt chat: bong bóng user (phải) / assistant (trái, markdown + tool calls).
struct ChatMessageView: View {
    let message: ChatMessage

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12)
                        .fill(ChatTheme.userBubble))
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !message.toolCalls.isEmpty {
                    ToolCallsBlock(calls: message.toolCalls)
                }
                if !message.text.isEmpty {
                    // Tách văn bản thành đoạn thường (markdown inline) + code block ```...```
                    ForEach(MessageSegment.parse(message.text)) { seg in
                        switch seg.kind {
                        case .text:
                            Text(rendered(seg.content))
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .code:
                            CodeBlock(code: seg.content, isDiff: seg.isDiff)
                        }
                    }
                } else if message.streaming && message.toolCalls.isEmpty {
                    // chưa có gì — hiện dấu ba chấm nhấp nháy
                    Text("…").foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Render markdown bằng Foundation (không thêm dependency). Fallback text thô.
    private func rendered(_ s: String) -> AttributedString {
        if let a = try? AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) { return a }
        return AttributedString(s)
    }
}

/// Khối "N tool calls" gập được, mỗi dòng một tool + trạng thái.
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
                        // Khối chi tiết: Write → nội dung file; Edit → diff.
                        switch c.detail {
                        case .code(let s):
                            CodeBlock(code: s, isDiff: false)
                        case .diff(let s):
                            CodeBlock(code: s, isDiff: true)
                        case .none:
                            EmptyView()
                        }
                    }
                    .padding(.leading, 12)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(ChatTheme.toolBlock))
    }

    @ViewBuilder private func statusDot(_ s: ToolCall.Status) -> some View {
        switch s {
        case .running:
            ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                .foregroundColor(.green)
        case .error:
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                .foregroundColor(.red)
        }
    }
}

// MARK: - Tách message thành đoạn text / code block

/// Một mẩu nội dung: văn bản thường, hoặc một khối code (```lang ... ```).
struct MessageSegment: Identifiable {
    enum Kind { case text, code }
    let id = UUID()
    let kind: Kind
    let content: String
    let isDiff: Bool

    /// Tách theo fence ```. Fence mở có thể kèm ngôn ngữ (``` hoặc ```swift / ```diff).
    /// Fence chưa đóng (đang stream) vẫn hiện như code block.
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
            } else {
                buf.append(line)
            }
        }
        if inCode { flushCode() } else { flushText() }
        return out.isEmpty ? [MessageSegment(kind: .text, content: text, isDiff: false)] : out
    }

    /// Đoán là diff nếu nhiều dòng bắt đầu bằng +/- hoặc có hunk header @@.
    private static func looksLikeDiff(_ s: String) -> Bool {
        let lines = s.components(separatedBy: "\n")
        let marked = lines.filter { $0.hasPrefix("+") || $0.hasPrefix("-") || $0.hasPrefix("@@") }
        return lines.contains { $0.hasPrefix("@@") } || marked.count >= 2
    }
}

/// Khối code mono, bo góc, cuộn ngang. Nếu là diff thì tô màu từng dòng +/-/@@.
struct CodeBlock: View {
    let code: String
    var isDiff: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(fg(line))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(bg(line))
                }
            }
            .padding(.vertical, 6)
        }
        .textSelection(.enabled)
        .background(RoundedRectangle(cornerRadius: 8).fill(ChatTheme.codeBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ChatTheme.divider, lineWidth: 1))
    }

    private var lines: [String] { code.components(separatedBy: "\n") }

    private func fg(_ line: String) -> Color {
        guard isDiff else { return ChatTheme.foreground }
        if line.hasPrefix("@@") { return ChatTheme.diffMeta }
        if line.hasPrefix("+") { return ChatTheme.diffAddFg }
        if line.hasPrefix("-") { return ChatTheme.diffDelFg }
        return ChatTheme.foreground
    }

    private func bg(_ line: String) -> Color {
        guard isDiff else { return .clear }
        if line.hasPrefix("@@") { return .clear }
        if line.hasPrefix("+") { return ChatTheme.diffAddBg }
        if line.hasPrefix("-") { return ChatTheme.diffDelBg }
        return .clear
    }
}
