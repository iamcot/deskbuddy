import SwiftUI
import Combine

/// Trạng thái chia sẻ giữa AppKit (monitor) và SwiftUI (nhân vật).
final class AppModel: ObservableObject {
    @Published var mood: MascotMood = .noSession
    @Published var sessions: [SessionInfo] = []
    @Published var isDND: Bool = false

    /// Bong bóng thoại hiện tại (nil = ẩn).
    @Published var bubble: String?

    private var bubbleHideWork: DispatchWorkItem?

    /// Số phiên tương ứng màu ring hiện tại (để badge đếm).
    var badgeCount: Int {
        switch mood {
        case .attention: return sessions.filter { $0.state == .waitingForUser }.count
        case .working:   return sessions.filter { $0.state == .working || $0.state == .stale }.count
        case .idle:      return sessions.count
        default:         return 0
        }
    }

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
