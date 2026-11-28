import AppKit
import Foundation

/// Theo dõi hoạt động người dùng, nhắc nghỉ, điều khiển đi dạo.
@MainActor
final class BehaviorEngine {
    private weak var appModel: AppModel?
    private weak var brainSession: BrainSession?
    weak var mascotPanel: NSPanel?

    // MARK: - Settings
    var workThresholdMinutes: Int = 120
    var restThresholdMinutes: Int = 5
    var walkEnabled: Bool = true
    var enabled: Bool = true

    // MARK: - State (break reminder)
    private var timer: DispatchSourceTimer?
    private var workStartedAt: Date?
    private var lastNudgeAt: Date?
    private var nudgeCount: Int = 0
    private let maxNudges = 3
    private var wasResting = false

    // MARK: - Walk state
    private var walkScheduleTimer: Timer?
    private var isWalking = false
    private var homePosition: NSPoint?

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

        scheduleNextWalk()
    }

    func stop() {
        timer?.cancel(); timer = nil
        walkScheduleTimer?.invalidate(); walkScheduleTimer = nil
        stopWalk()
    }

    // MARK: - Break reminder tick

    private func tick() {
        guard enabled, let model = appModel else { return }
        guard !model.isDND else { return }
        guard model.mood != .attention && model.mood != .error else { return }

        let idleSecs = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let isActive = idleSecs < Double(restThresholdMinutes * 60)
        let now = Date()

        if isActive {
            if workStartedAt == nil { workStartedAt = now }
            wasResting = false
            let workMins = Int(now.timeIntervalSince(workStartedAt!) / 60)
            guard workMins >= workThresholdMinutes else { return }
            guard nudgeCount < maxNudges else { return }
            if let last = lastNudgeAt, now.timeIntervalSince(last) < 20 * 60 { return }
            lastNudgeAt = now; nudgeCount += 1
            model.showBubble("⏰ \(workMins) phút rồi đó, đứng dậy vươn vai chút đi!")
        } else {
            if !wasResting && workStartedAt != nil { wasResting = true }
            if wasResting {
                let hadWork = workStartedAt != nil
                workStartedAt = nil; nudgeCount = 0; lastNudgeAt = nil
                if hadWork && idleSecs >= Double(restThresholdMinutes * 60) {
                    wasResting = false
                    model.showBubble("👋 Chào mừng trở lại!")
                }
            }
        }
    }

    // MARK: - Walk behavior

    private func scheduleNextWalk() {
        guard walkEnabled else { return }
        // 10–20 phút ngẫu nhiên
        let delay = Double.random(in: 600...1200)
        walkScheduleTimer?.invalidate()
        walkScheduleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.attemptWalk()
        }
    }

    private func attemptWalk() {
        guard walkEnabled, let model = appModel else { scheduleNextWalk(); return }
        // Chỉ đi khi idle, không DND, không có việc quan trọng
        guard model.mood == .idle || model.mood == .noSession else { scheduleNextWalk(); return }
        guard !model.isDND else { scheduleNextWalk(); return }
        guard !isWalking else { scheduleNextWalk(); return }

        guard let panel = mascotPanel else { scheduleNextWalk(); return }

        // Lưu home position
        if homePosition == nil { homePosition = panel.frame.origin }

        // Chọn điểm đến ngẫu nhiên
        let target = randomDestination(panel: panel)
        startWalk(to: target, panel: panel)
    }

    private func randomDestination(panel: NSPanel) -> NSPoint {
        guard let screen = NSScreen.main else { return panel.frame.origin }
        let visible = screen.visibleFrame
        let panelW = panel.frame.width
        let panelH = panel.frame.height

        // 50% về cạnh Dock, 30% về nhà, 20% random
        let roll = Double.random(in: 0...1)
        if roll < 0.5 {
            // Mép trên Dock (đáy visible frame)
            let x = CGFloat.random(in: visible.minX...(visible.maxX - panelW))
            return NSPoint(x: x, y: visible.minY + 4)
        } else if roll < 0.8, let home = homePosition {
            return home
        } else {
            let x = CGFloat.random(in: visible.minX...(visible.maxX - panelW))
            let y = CGFloat.random(in: visible.minY...(visible.maxY - panelH))
            return NSPoint(x: x, y: y)
        }
    }

    private func startWalk(to target: NSPoint, panel: NSPanel) {
        guard let model = appModel else { return }
        isWalking = true
        let goingLeft = target.x < panel.frame.origin.x
        model.behaviorState = .walk
        model.spriteFlipped = goingLeft

        // Di chuyển panel
        let speed: CGFloat = 40.0 / 30.0
        var walkTimer: Timer?
        walkTimer = Timer.scheduledTimer(withTimeInterval: 1/30.0, repeats: true) { [weak self, weak panel] t in
            guard let self, let panel, let model = self.appModel else { t.invalidate(); return }
            // Abort nếu có việc quan trọng
            if model.mood == .attention || model.mood == .error || model.isDND {
                self.stopWalk()
                self.goHome(panel: panel)
                t.invalidate(); return
            }
            let cur = panel.frame.origin
            let dx = target.x - cur.x, dy = target.y - cur.y
            let dist = sqrt(dx*dx + dy*dy)
            if dist <= speed {
                panel.setFrameOrigin(target)
                t.invalidate()
                self.stopWalk()
                self.scheduleNextWalk()
            } else {
                panel.setFrameOrigin(NSPoint(x: cur.x + dx/dist*speed, y: cur.y + dy/dist*speed))
            }
        }
        RunLoop.main.add(walkTimer!, forMode: .common)
    }

    private func stopWalk() {
        isWalking = false
        appModel?.behaviorState = nil
        appModel?.spriteFlipped = false
    }

    /// Về nhà ngay khi có việc quan trọng.
    private func goHome(panel: NSPanel) {
        guard let home = homePosition else { return }
        isWalking = true
        appModel?.behaviorState = .walk
        appModel?.spriteFlipped = home.x < panel.frame.origin.x

        var t: Timer?
        let speed: CGFloat = 80.0 / 30.0  // về nhanh hơn
        t = Timer.scheduledTimer(withTimeInterval: 1/30.0, repeats: true) { [weak self, weak panel] timer in
            guard let self, let panel else { timer.invalidate(); return }
            let cur = panel.frame.origin
            let dx = home.x - cur.x, dy = home.y - cur.y
            let dist = sqrt(dx*dx + dy*dy)
            if dist <= speed {
                panel.setFrameOrigin(home)
                timer.invalidate()
                self.stopWalk()
            } else {
                panel.setFrameOrigin(NSPoint(x: cur.x + dx/dist*speed, y: cur.y + dy/dist*speed))
            }
        }
        RunLoop.main.add(t!, forMode: .common)
    }

    /// Gọi khi có attention/error để về nhà ngay.
    func returnHome() {
        guard let panel = mascotPanel else { return }
        goHome(panel: panel)
        scheduleNextWalk()
    }
}
