import SwiftUI

/// View gốc đặt trong NSPanel: nhân vật + speech bubble.
struct MascotRootView: View {
    @ObservedObject var model: AppModel
    var onTap: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            // Speech bubble phía trên đầu — không tự tắt, có nút X.
            if let text = model.bubble {
                SpeechBubble(text: text) { model.dismissBubble() }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .offset(y: -6)
                    .zIndex(1)
            }

            MascotView(mood: model.mood, isDND: model.isDND, badgeCount: model.badgeCount)
                .offset(y: 34)
                .onTapGesture { onTap() }
                .help(tooltip)
        }
        .frame(width: 180, height: 180)
        .animation(.easeInOut(duration: 0.2), value: model.bubble)
    }

    private var tooltip: String {
        switch model.mood {
        case .noSession: return "No Claude sessions"
        case .idle:      return "\(model.sessions.count) session(s) — all idle"
        case .working:   return "\(model.badgeCount) session(s) working"
        case .attention: return "\(model.badgeCount) session(s) waiting for you"
        case .error:     return "A session is stale"
        }
    }
}

/// Bong bóng thoại pixel-ish đơn giản, có nút X để tắt.
struct SpeechBubble: View {
    var text: String
    var onDismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 180)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }
}
