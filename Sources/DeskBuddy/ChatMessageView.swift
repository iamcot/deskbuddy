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
                        .fill(Color(nsColor: .controlBackgroundColor)))
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !message.toolCalls.isEmpty {
                    ToolCallsBlock(calls: message.toolCalls)
                }
                if !message.text.isEmpty {
                    Text(rendered(message.text))
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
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
                    HStack(spacing: 6) {
                        statusDot(c.status)
                        Text(c.label)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 12)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(Color.secondary.opacity(0.08)))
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
