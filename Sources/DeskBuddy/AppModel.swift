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

    private var bubbleHideWork: DispatchWorkItem?

    /// Badge luôn hiện tổng số phiên đang mở; màu badge theo trạng thái trội (mood).
    var badgeCount: Int { sessions.count }

    /// Hiện bubble, tự ẩn sau `seconds` (giữ lại nếu hover — xử lý ở view).
    func showBubble(_ text: String, seconds: TimeInterval = 6) {
        guard !isDND else { return }
        bubble = text
        bubbleHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.bubble = nil }
        bubbleHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func cancelBubbleHide() { bubbleHideWork?.cancel() }

    func scheduleBubbleHide(seconds: TimeInterval = 2) {
        bubbleHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.bubble = nil }
        bubbleHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
