import SwiftUI
import Combine

/// Trạng thái chia sẻ giữa AppKit (monitor) và SwiftUI (nhân vật).
@MainActor
final class AppModel: ObservableObject {
    @Published var mood: MascotMood = .noSession
    @Published var sessions: [SessionInfo] = []
    @Published var meetingProposals: [MeetingProposal] = []
    @Published var isDND: Bool = false

    /// Bong bóng thoại hiện tại (nil = ẩn).
    @Published var bubble: String?
    /// Nút hành động kèm bubble. Empty = không có nút.
    @Published var bubbleActions: [BubbleAction] = []
    /// true = sticky (lời nhắc cần action), không tự ẩn.
    @Published var bubbleSticky: Bool = false

    /// Lịch sử chat với bộ não.
    @Published var chat: [ChatMessage] = []
    /// Tổng chi phí phiên bộ não (USD), nếu có.
    @Published var brainCostUsd: Double = 0
    /// Model bộ não đang chạy (alias: sonnet/opus/fable). Hiện trên chat header.
    var sendRouted: (@MainActor (ModelRoute, String, String, String?) async -> Bool)?
    var cancelLocal: (() -> Void)?
    /// Nút "Hỏi mình?" trên thanh họp.
    var askMeetingQuestion: (() -> Void)?
    @Published var brainModel: String = BrainSession.model
    /// Ảnh đang đính chờ gửi (đường dẫn file) — nút + hoặc kéo-thả vào chat.
    @Published var pendingImages: [String] = []
    /// Text dài đính kèm dưới dạng chip (≥ 500 ký tự paste vào input).
    @Published var pendingTexts: [String] = []
    /// File bất kỳ đính kèm (không phải ảnh) — brain nhận path tự Read.
    @Published var pendingFiles: [String] = []

    var badgeCount: Int { sessions.count }
    /// Skin nhân vật hiện tại.
    @Published var skin: MascotSkin = MascotSkin.current
    /// Override state từ BehaviorEngine (walk, celebrate...). Nil = dùng mood bình thường.
    @Published var behaviorState: MascotSprites.State? = nil
    /// Flip sprite ngang (walk sang trái).
    @Published var spriteFlipped: Bool = false
    /// Phụ kiện đang đeo theo slot.
    let accessories: AccessoryManager
    /// true khi đang ghi phụ đề cuộc họp.
    @Published var isRecording: Bool = false
    /// State meeting bar: nil = ẩn
    @Published var meetingBar: MeetingBarState? = nil
    /// Đang ghi: số dòng phụ đề đã lưu, và có đang thấy khung phụ đề không.
    @Published var recordingLines: Int = 0
    @Published var captionsVisible: Bool = false
    /// Tạo gói chẩn đoán (AppDelegate gán).
    var exportDiagnostics: (() -> Void)?
    /// Chạy tự kiểm tra (AppDelegate gán). Dùng cho /diag.
    var runSelfCheck: (() -> Void)?
    /// Yêu cầu quyền của bộ não đang chờ user (thẻ Allow trong chat).
    @Published var pendingPermissions: [PermissionAsk] = []
    /// Khởi động lại bộ não (AppDelegate gán). Dùng cho /restart.
    var restartBrain: (() -> Void)?

    init() {
        accessories = AccessoryManager()
    }

    /// Hiện bubble. sticky=true → không tự ắt (lời nhắc cần action).
    func showBubble(_ text: String, actions: [BubbleAction] = [], sticky: Bool = false) {
        guard !isDND else { return }
        bubble = text
        bubbleActions = actions
        bubbleSticky = sticky
    }

    func dismissBubble() {
        bubble = nil
        bubbleActions = []
        bubbleSticky = false
    }
}

extension AppModel {
    func loadProposals(_ id: Int64) {
        let existing = TaskStore.shared.all()
        for row in MeetingStore.shared.proposals(for: id) {
            if existing.contains(where: row.matches) {
                MeetingStore.shared.resolveProposal(row.id, accepted: true)
            } else if !meetingProposals.contains(where: { $0.id == row.id }) {
                meetingProposals.append(row)
            }
        }
    }

    func resolve(_ proposal: MeetingProposal, accept: Bool) {
        guard meetingProposals.first == proposal else { return }
        if accept && !TaskStore.shared.all().contains(where: proposal.matches) {
            let task = TaskItem.new(title: proposal.title, note: proposal.note)
            TaskStore.shared.add(task)
            guard TaskStore.shared.all().contains(where: { $0.id == task.id }) else {
                showBubble("Không lưu được việc. Hãy thử lại.")
                return
            }
        }
        MeetingStore.shared.resolveProposal(proposal.id, accepted: accept)
        meetingProposals.removeFirst()
    }
}
