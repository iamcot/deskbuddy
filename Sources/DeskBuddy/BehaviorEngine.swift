import AppKit
import Foundation

/// Theo dõi hoạt động người dùng và nhắc nghỉ sau khi làm liên tục quá lâu.
/// Dùng CGEventSource.secondsSinceLastEventType — không cần quyền đặc biệt.
@MainActor
final class BehaviorEngine {
    private weak var appModel: AppModel?
    private weak var brainSession: BrainSession?

    // MARK: - Settings
    var workThresholdMinutes: Int = 120  // nhắc sau N phút làm liên tục
    var restThresholdMinutes: Int = 5    // nghỉ M phút = reset đồng hồ
    var enabled: Bool = true

    // MARK: - State
    private var timer: DispatchSourceTimer?
    private var workStartedAt: Date?
    private var lastNudgeAt: Date?
    private var nudgeCount: Int = 0
    private let maxNudges = 3
    private var wasResting = false

    init(appModel: AppModel, brainSession: BrainSession) {
        self.appModel = appModel
        self.brainSession = brainSession
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 30, repeating: 30)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil }

    private func tick() {
        guard enabled, let model = appModel else { return }
        guard !model.isDND else { return }
        // Không nhắc khi có việc quan trọng hơn
        guard model.mood != .attention && model.mood != .error else { return }

        let idleSecs = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)

        let isActive = idleSecs < Double(restThresholdMinutes * 60)
        let now = Date()

        if isActive {
            if workStartedAt == nil { workStartedAt = now }
            wasResting = false

            // Kiểm tra đã làm bao lâu
            let workMins = Int(now.timeIntervalSince(workStartedAt!) / 60)
            guard workMins >= workThresholdMinutes else { return }
            guard nudgeCount < maxNudges else { return }

            // Throttle: không nhắc lại trong 20 phút
            if let last = lastNudgeAt, now.timeIntervalSince(last) < 20 * 60 { return }

            lastNudgeAt = now
            nudgeCount += 1
            model.showBubble("⏰ \(workMins) phút rồi đó, đứng dậy vươn vai chút đi!")
        } else {
            // Đang nghỉ
            if !wasResting && workStartedAt != nil {
                // Vừa bắt đầu nghỉ
                wasResting = true
            }
            // Nghỉ đủ → reset
            if wasResting {
                let hadWork = workStartedAt != nil
                workStartedAt = nil
                nudgeCount = 0
                lastNudgeAt = nil
                if hadWork && idleSecs >= Double(restThresholdMinutes * 60) {
                    wasResting = false
                    model.showBubble("👋 Chào mừng trở lại!")
                }
            }
        }
    }
}
