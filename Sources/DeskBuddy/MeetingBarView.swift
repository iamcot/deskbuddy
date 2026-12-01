import SwiftUI

struct MeetingBarView: View {
    let state: MeetingBarState
    @ObservedObject var model: AppModel
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onSendPrompt: ((String) -> Void)?

    private var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    @State private var elapsed: Int = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .prompting(let title):
                promptingBar(title: title)
            case .recording(let title, let meetingId, let startedAt):
                recordingBar(title: title, meetingId: meetingId, startedAt: startedAt)
            case .ended(let title, let meetingId, let duration):
                endedBar(title: title, meetingId: meetingId, duration: duration)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .onReceive(timer) { _ in
            if case .recording(_, _, let startedAt) = state {
                elapsed = Int(Date().timeIntervalSince(startedAt))
            }
        }
        .onAppear {
            if case .recording(_, _, let startedAt) = state {
                elapsed = Int(Date().timeIntervalSince(startedAt))
            }
        }
        .id("meetingbar-\(isRecording)")  // force recreate khi state thay đổi
    }

    // MARK: - States

    private func promptingBar(title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "video.circle")
                .foregroundColor(.orange)
                .font(.system(size: 12))
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Text("đang diễn ra")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer()
            Button("Ghi") {
                onStart?()
            }
            .buttonStyle(MeetingBarButtonStyle(color: .accentColor))
            Button("Bỏ qua") {
                model.meetingBar = nil
            }
            .buttonStyle(MeetingBarButtonStyle(color: .secondary))
        }
    }

    private func recordingBar(title: String, meetingId: Int64, startedAt: Date) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.red)
                .frame(width: 7, height: 7)
                .opacity(elapsed % 2 == 0 ? 1 : 0.3)
            Text("CC")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.red)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Text("·")
                .foregroundColor(.secondary)
            Text(formatDuration(elapsed))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
            Spacer()
            Button("Catch up") {
                onSendPrompt?("[catchup] Tóm tắt nhanh 10 phút gần nhất của cuộc họp #\(meetingId) đang diễn ra.")
            }
            .buttonStyle(MeetingBarButtonStyle(color: .accentColor))
            Button("Stop") {
                onStop?()
            }
            .buttonStyle(MeetingBarButtonStyle(color: .red))
        }
    }

    private func endedBar(title: String, meetingId: Int64, duration: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.system(size: 12))
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Text("· \(duration) min")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer()
            Button("Summary") {
                onSendPrompt?("[meeting-summary] Tóm tắt cuộc họp #\(meetingId). Dùng get_transcript rồi save_meeting_summary.")
            }
            .buttonStyle(MeetingBarButtonStyle(color: .accentColor))
            Button("Transcript") {
                onSendPrompt?("[meeting-transcript] Cho tôi xem transcript cuộc họp #\(meetingId). Dùng get_transcript(meeting_id:\(meetingId)).")
            }
            .buttonStyle(MeetingBarButtonStyle(color: .secondary))
            Button("Actions") {
                onSendPrompt?("[meeting-actions] Lấy action items từ cuộc họp #\(meetingId). Dùng get_meeting_actions(meeting_id:\(meetingId)).")
            }
            .buttonStyle(MeetingBarButtonStyle(color: .secondary))
            Button("✕") {
                model.meetingBar = nil
            }
            .buttonStyle(MeetingBarButtonStyle(color: .secondary))
        }
    }

    // MARK: - Helpers

    private func formatDuration(_ secs: Int) -> String {
        let m = secs / 60
        let s = secs % 60
        return String(format: "%d:%02d", m, s)
    }
}

struct MeetingBarButtonStyle: ButtonStyle {
    var color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(color == .secondary ? .secondary : .white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color == .secondary ? Color.secondary.opacity(0.15) : color)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
