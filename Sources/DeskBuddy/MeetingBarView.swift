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

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .waitingForCaptions(let title):
                waitingBar(title: title)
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
    }

    // MARK: - States

    private func waitingBar(title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "captions.bubble")
                .foregroundColor(.orange)
                .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("Bật Live captions trong Teams để ghi")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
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
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let secs = max(0, Int(context.date.timeIntervalSince(startedAt)))
            VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                    .opacity(secs % 2 == 0 ? 1 : 0.3)
                Text("CC")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.red)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("·")
                    .foregroundColor(.secondary)
                Text(formatDuration(secs))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                Text("· \(model.recordingLines) dòng")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Catch up") {
                    onSendPrompt?(BrainSession.catchupPrompt(meetingId: meetingId))
                }
                .buttonStyle(MeetingBarButtonStyle(color: .accentColor))
                Button("Hỏi mình?") {
                    model.askMeetingQuestion?()
                }
                .buttonStyle(MeetingBarButtonStyle(color: .orange))
                .help("Tìm câu hỏi hoặc mối lo chưa ai trả lời trong 5 phút gần nhất (⌘⇧J)")
                Button("Stop") {
                    onStop?()
                }
                .buttonStyle(MeetingBarButtonStyle(color: .red))
            }
            // Bug 2: trước đây im lặng khi không đọc được phụ đề. Giờ báo rõ sau 15s.
            if secs >= 15, !model.captionsVisible || model.recordingLines == 0 {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                        .font(.system(size: 10))
                    Text(model.captionsVisible ? "Thấy khung phụ đề nhưng chưa đọc được dòng nào"
                                               : "Không thấy phụ đề. Bật Live captions trong Teams")
                        .font(.system(size: 10))
                        .foregroundColor(.red)
                        .lineLimit(2)
                    Spacer()
                    Button("Gửi chẩn đoán") { model.exportDiagnostics?() }
                        .buttonStyle(MeetingBarButtonStyle(color: .secondary))
                }
            }
            }
        }
    }

    private func endedBar(title: String, meetingId: Int64, duration: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.system(size: 11))
            Text("\(duration) min")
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
