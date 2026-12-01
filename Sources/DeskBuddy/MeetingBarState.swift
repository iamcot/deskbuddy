import Foundation

// MARK: - Meeting bar state

enum MeetingBarState {
    case waitingForCaptions(title: String)                     // có cuộc họp, chưa thấy phụ đề
    case prompting(title: String)                              // hỏi có muốn ghi không
    case recording(title: String, meetingId: Int64, startedAt: Date)  // đang ghi
    case ended(title: String, meetingId: Int64, duration: Int) // vừa xong (< 2h)
}
