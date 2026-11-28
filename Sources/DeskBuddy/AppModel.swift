import SwiftUI
import Combine

/// Trạng thái chia sẻ giữa AppKit (monitor) và SwiftUI (nhân vật).
final class AppModel: ObservableObject {
    @Published var mood: MascotMood = .noSession
    @Published var sessions: [SessionInfo] = []
    @Published var isDND: Bool = false

    /// Bong bóng thoại hiện tại (nil = ẩn).
    @Published var bubble: String?

    /// Lịch sử chat với bộ não.
    @Published var chat: [ChatMessage] = []
    /// Tổng chi phí phiên bộ não (USD), nếu có.
    @Published var brainCostUsd: Double = 0
    /// Model bộ não đang chạy (alias: sonnet/opus/fable). Hiện trên chat header.
    @Published var brainModel: String = BrainSession.model
    /// Ảnh đang đính chờ gửi (đường dẫn file) — nút + hoặc kéo-thả vào chat.
    @Published var pendingImages: [String] = []
    /// Text dài đính kèm dưới dạng chip (≥ 500 ký tự paste vào input).
    @Published var pendingTexts: [String] = []

    /// Badge luôn hiện tổng số phiên đang mở; màu badge theo trạng thái trội (mood).
    var badgeCount: Int { sessions.count }

    /// Hiện bubble. KHÔNG tự tắt — người dùng bấm X, hoặc gọi dismissBubble()
    /// (vd khi mở chat).
    func showBubble(_ text: String) {
        guard !isDND else { return }
        bubble = text
    }

    /// Tắt bubble (nút X trên bubble, hoặc khi mở chat).
    func dismissBubble() {
        bubble = nil
    }
}
