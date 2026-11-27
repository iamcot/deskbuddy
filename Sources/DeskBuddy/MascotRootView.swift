import SwiftUI

/// View gốc đặt trong NSPanel: nhân vật + speech bubble.
struct MascotRootView: View {
    @ObservedObject var model: AppModel
    var onTap: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            // Speech bubble phía trên đầu
            if let text = model.bubble {
                SpeechBubble(text: text)
                    .onHover { hovering in
                        if hovering { model.cancelBubbleHide() }
                        else { model.scheduleBubbleHide() }
                    }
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

/// Bong bóng thoại pixel-ish đơn giản.
struct SpeechBubble: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundColor(.primary)
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 170)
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
