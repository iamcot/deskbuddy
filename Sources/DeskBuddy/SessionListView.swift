import SwiftUI

/// Panel chi tiết tối giản: danh sách phiên (repo, state, message cuối).
/// Theo plan 3.5 — không xem transcript/diff, chỉ liệt kê để điều phối.
struct SessionListView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Phiên Claude Code")
                    .font(.headline)
                Spacer()
                Text("\(model.sessions.count)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            if model.sessions.isEmpty {
                Text("Không có phiên nào đang chạy")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.sessions, id: \.sessionId) { s in
                            SessionRow(session: s)
                            if s.sessionId != model.sessions.last?.sessionId {
                                Divider().padding(.leading, 14)
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .frame(width: 320)
    }
}

private struct SessionRow: View {
    let session: SessionInfo

    private var dot: Color {
        switch session.state {
        case .working:        return Color(red: 1.0, green: 0.5, blue: 0.15)
        case .waitingForUser: return Color(red: 1.0, green: 0.78, blue: 0.2)
        case .idle:           return Color(red: 0.42, green: 0.82, blue: 0.35)
        case .stale:          return Color(red: 0.95, green: 0.35, blue: 0.33)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(dot).frame(width: 9, height: 9).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.name).font(.system(size: 13, weight: .semibold))
                    Text(session.state.label)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Text(session.displayCwd)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                if let msg = session.waitingMessage {
                    Text(msg).font(.system(size: 11)).foregroundColor(.orange)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
