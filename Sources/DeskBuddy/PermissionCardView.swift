import SwiftUI

/// Thẻ xin quyền trong chat: tool + lệnh/đường dẫn + 3 nút.
/// Bấm nút → PermissionBroker trả lời claude ngay, không cần restart.
struct PermissionCardView: View {
    let ask: PermissionAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 11))
                Text("Claude xin quyền dùng \(ask.toolName)")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            if !ask.summary.isEmpty {
                Text(ask.summary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(ChatTheme.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Cho phép") { PermissionBroker.shared.decide(ask.id, .allowOnce) }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                Button("Luôn cho phép \(ask.rule.label)") { PermissionBroker.shared.decide(ask.id, .allowAlways) }
                    .buttonStyle(.bordered)
                Button("Từ chối") { PermissionBroker.shared.decide(ask.id, .deny) }
                    .buttonStyle(.bordered)
                    .tint(.red)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 1.0, green: 0.78, blue: 0.2).opacity(0.18))
        .overlay(alignment: .top) { Rectangle().fill(ChatTheme.divider).frame(height: 1) }
    }
}
