import SwiftUI

/// A one-shot decision. Never store the prompt or tool arguments in chat history.
@MainActor
final class ChatApproval: ObservableObject {
    static let shared = ChatApproval()

    struct Request: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let preview: String
        let action: String
    }

    @Published private(set) var pending: Request?
    private var reply: CheckedContinuation<Bool, Never>?

    func ask(_ title: String, detail: String, preview: String = "", action: String) async -> Bool {
        guard pending == nil, !Task.isCancelled else { return false }
        let request = Request(title: title, detail: detail, preview: preview, action: action)
        let id = request.id
        let allowed: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reply = continuation
                pending = request
            }
        } onCancel: {
            Task { @MainActor in self.decide(id, allow: false) }
        }
        return allowed && !Task.isCancelled
    }

    func decide(_ id: UUID, allow: Bool) {
        guard pending?.id == id, let continuation = reply else { return }
        reply = nil
        pending = nil
        continuation.resume(returning: allow)
    }

    func cancel() {
        if let pending { decide(pending.id, allow: false) }
    }
}

struct ChatApprovalCard: View {
    @ObservedObject var approval: ChatApproval

    var body: some View {
        if let request = approval.pending {
            VStack(alignment: .leading, spacing: 8) {
                Label(request.title, systemImage: "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: request.detail)
                            .foregroundStyle(.secondary)
                        if !request.preview.isEmpty {
                            Divider()
                            Text(verbatim: request.preview)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .privacySensitive()
                }
                .frame(height: request.preview.isEmpty ? 78 : 142)
                HStack {
                    Button("Hủy") { approval.decide(request.id, allow: false) }
                    Spacer()
                    Button(request.action) { approval.decide(request.id, allow: true) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(ChatTheme.toolBlock)
            .overlay(alignment: .top) { Rectangle().fill(ChatTheme.divider).frame(height: 1) }
            .id(request.id)
        }
    }
}
