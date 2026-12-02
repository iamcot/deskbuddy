import SwiftUI

/// View gốc đặt trong NSPanel: nhân vật + speech bubble.
/// Tap/drag do MascotPanel xử ở tầng AppKit (phân biệt click vs kéo), nên view này
/// KHÔNG gắn gesture để không nuốt mất mouse event của panel.
struct MascotRootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let text = model.bubble {
                SpeechBubble(text: text, actions: model.bubbleActions) {
                    model.dismissBubble()
                } onAction: { action in
                    switch action.action {
                    case .done:
                        TaskStore.shared.completeOccurrence(id: action.taskId)
                        Ledger.shared.taskDone(id: action.taskId, title: action.label)
                        model.dismissBubble()
                    case .skip:
                        TaskStore.shared.skip(id: action.taskId)
                        Ledger.shared.taskSkipped(id: action.taskId, title: action.label)
                        model.dismissBubble()
                    case .custom(let fn):
                        fn()
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                .zIndex(1)
                .onAppear {
                    guard !model.bubbleSticky else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                        if model.bubble == text { model.dismissBubble() }
                    }
                }
            }

            MascotView(mood: model.mood, isDND: model.isDND, badgeCount: model.badgeCount,
                       sessionStates: model.sessions.map(\.state),
                       skin: model.skin, behaviorState: model.behaviorState, spriteFlipped: model.spriteFlipped,
                       accessories: model.accessories)
                .help(tooltip)
                .overlay(alignment: .topTrailing) {
                    if model.isRecording {
                        RecordingDot()
                            .padding(4)
                    }
                }
        }
        .frame(width: 180)
        .animation(.easeInOut(duration: 0.2), value: model.bubble != nil)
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

/// Bong bóng thoại pixel-ish, nền trắng viền đen, bo tròn đều.
struct SpeechBubble: View {
    var text: String
    var actions: [BubbleAction] = []
    var onDismiss: () -> Void
    var onAction: ((BubbleAction) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Text(text)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(.black)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.black.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
            if !actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(actions, id: \.label) { action in
                        Button(action.label) { onAction?(action) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 190)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.black, lineWidth: 2)
        )
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}

/// Chấm đỏ ● CC hiện trên pet khi đang ghi phụ đề.
struct RecordingDot: View {
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(Color.red)
                .frame(width: 7, height: 7)
                .opacity(pulsing ? 0.4 : 1.0)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulsing)
                .onAppear { pulsing = true }
            Text("CC")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.red)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(Color.white.opacity(0.85))
        .clipShape(Capsule())
    }
}
