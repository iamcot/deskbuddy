import SwiftUI

/// Copy text vào clipboard (dùng chung cho nút copy message/code).
@MainActor func copyToClipboard(_ s: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(s, forType: .string)
}

/// Nút copy nhỏ, mờ, hiện rõ khi hover.
struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            copyToClipboard(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10))
                .foregroundColor(ChatTheme.secondary)
                .padding(4)
        }
        .buttonStyle(.plain)
        .help("Copy")
    }
}

/// Một lượt chat: bong bóng user (phải) / assistant (trái, markdown + tool calls).
struct ChatMessageView: View {
    let message: ChatMessage

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 6) {
                    // Ảnh đính kèm (nếu có). Click để mở bằng Preview.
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
                        Text(message.text)
                            .font(.system(size: 13))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 12)
                                .fill(ChatTheme.userBubble))
                            .textSelection(.enabled)
                    }
                }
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
    /// Sau đó dò các đường dẫn file trần → gắn link file:// (gạch chân nét đứt, click mở).
    private func rendered(_ s: String) -> AttributedString {
        var attr: AttributedString
        if let a = try? AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) { attr = a } else { attr = AttributedString(s) }
        linkifyPaths(&attr)
        return attr
    }

    /// Tìm chuỗi trông như đường dẫn file (tuyệt đối /…, ~/…, hoặc a/b.ext) và biến
    /// thành link file:// để click mở trong Finder/editor. Chỉ gắn nếu chưa là link.
    private func linkifyPaths(_ attr: inout AttributedString) {
        let plain = String(attr.characters)
        // /abs/path.ext | ~/path.ext | rel/dir/file.ext — có ít nhất 1 "/" và đuôi mở rộng.
        let pattern = #"(~?/?[\w.\-]+/[\w./\-]+\.[A-Za-z0-9]{1,8})"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return }
        let ns = plain as NSString
        for m in re.matches(in: plain, range: NSRange(location: 0, length: ns.length)).reversed() {
            let pathStr = ns.substring(with: m.range)
            guard let r = Range(m.range, in: attr) else { continue }
            if attr[r].link != nil { continue }  // đã là link markdown → bỏ qua
            let expanded = (pathStr as NSString).expandingTildeInPath
            guard let url = URL(string: "file://" + expanded
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!) else { continue }
            attr[r].link = url
            attr[r].underlineStyle = Text.LineStyle(pattern: .dot)
            attr[r].foregroundColor = .accentColor
        }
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
    @State private var hovering = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                    HStack(alignment: .top, spacing: 0) {
                        if isDiff {
                            // Gutter: dấu +/- (kiểu iTerm), tách khỏi code.
                            Text(sign(line))
                                .frame(width: 16, alignment: .center)
                                .foregroundColor(signColor(line))
                        }
                        Text(bodyText(line).isEmpty ? " " : bodyText(line))
                            .foregroundColor(isDiff ? signColor(line) : ChatTheme.foreground)
                            .padding(.leading, isDiff ? 2 : 10)
                            .padding(.trailing, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.vertical, 1)
                    .background(bg(line))
                }
            }
            .padding(.vertical, 6)
        }
        .textSelection(.enabled)
        .background(RoundedRectangle(cornerRadius: 8).fill(ChatTheme.codeBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ChatTheme.divider, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if hovering {
                CopyButton(text: copyText)
                    .background(RoundedRectangle(cornerRadius: 5).fill(ChatTheme.codeBackground))
                    .padding(4)
            }
        }
        .onHover { hovering = $0 }
    }

    /// Text để copy: với diff, bỏ ký tự +/- đầu dòng để copy ra code sạch.
    private var copyText: String {
        guard isDiff else { return code }
        return lines.map { bodyText($0) }.joined(separator: "\n")
    }

    private var lines: [String] { code.components(separatedBy: "\n") }

    /// Dấu gutter cho dòng diff.
    private func sign(_ line: String) -> String {
        if line.hasPrefix("+") { return "+" }
        if line.hasPrefix("-") { return "–" }
        return ""
    }
    private func signColor(_ line: String) -> Color {
        if line.hasPrefix("+") { return ChatTheme.diffAddFg }
        if line.hasPrefix("-") { return ChatTheme.diffDelFg }
        return ChatTheme.foreground   // dòng context/không đổi → chữ thường
    }
    /// Phần code (bỏ ký tự +/- đầu dòng khi là diff, để nó chỉ nằm ở gutter).
    private func bodyText(_ line: String) -> String {
        guard isDiff else { return line }
        if line.hasPrefix("+") || line.hasPrefix("-") { return String(line.dropFirst()) }
        return line
    }

    private func bg(_ line: String) -> Color {
        guard isDiff else { return .clear }
        if line.hasPrefix("@@") { return .clear }
        if line.hasPrefix("+") { return ChatTheme.diffAddBg }
        if line.hasPrefix("-") { return ChatTheme.diffDelBg }
        return .clear
    }
}
