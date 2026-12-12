import AppKit
import Foundation

/// Theo dõi hoạt động người dùng, nhắc nghỉ, điều khiển đi dạo.
@MainActor
final class BehaviorEngine {
    private weak var appModel: AppModel?
    private weak var brainSession: BrainSession?
    weak var mascotPanel: NSPanel? {
        didSet {
            // Lưu home position ngay khi panel được gán
            if let p = mascotPanel, homePosition == nil {
                homePosition = p.frame.origin
            }
        }
    }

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
    private var movementTimer: Timer?

    func updateHome(_ point: NSPoint) {
        movementTimer?.invalidate()
        movementTimer = nil
        if isWalking { stopWalk() }
        homePosition = point
    }

    // MARK: - Papers state
    private var papersTimer: Timer?
    private let papersTimeout: TimeInterval = 30 * 60  // tự clear sau 30 phút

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
        movementTimer?.invalidate(); movementTimer = nil
        timer?.cancel(); timer = nil
        walkScheduleTimer?.invalidate(); walkScheduleTimer = nil
        papersTimer?.invalidate(); papersTimer = nil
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
        // 10–20 phút ngẫu nhiên (DEBUG: 5s)
        let delay = Double.random(in: 600...1200)
        walkScheduleTimer?.invalidate()
        walkScheduleTimer = MainRunLoopTimer.schedule(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.attemptWalk()
        }
    }

    private func attemptWalk() {
        guard walkEnabled, let model = appModel else { scheduleNextWalk(); return }
        // Chỉ đi khi idle, không DND, không có việc quan trọng
        guard model.mood == .idle || model.mood == .noSession else { scheduleNextWalk(); return }
        guard !model.isDND else { scheduleNextWalk(); return }
        guard !isWalking else { scheduleNextWalk(); return }

        // Chỉ đi khi user đang không thao tác (idle > 5 phút)
        let idleSecs = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idleSecs >= 5 * 60 else { scheduleNextWalk(); return }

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
        let home = homePosition ?? panel.frame.origin
        let panelW = panel.frame.width

        // Chỉ đi ngang, giữ nguyên y, trong bán kính 150pt
        let offset = CGFloat.random(in: 40...150) * (Bool.random() ? 1 : -1)
        let x = min(max(home.x + offset, visible.minX), visible.maxX - panelW)
        return NSPoint(x: x, y: panel.frame.origin.y)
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
        walkTimer = MainRunLoopTimer.schedule(withTimeInterval: 1/30.0, repeats: true) { [weak self, weak panel] t in
            guard let self, let panel, let model = self.appModel else { t.invalidate(); return }
            // Abort nếu có việc quan trọng hoặc user đang thao tác
            let idleSecs = CGEventSource.secondsSinceLastEventType(
                .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if model.mood == .attention || model.mood == .error || model.isDND || idleSecs < 30 {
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
        movementTimer?.invalidate()
        movementTimer = walkTimer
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
        t = MainRunLoopTimer.schedule(withTimeInterval: 1/30.0, repeats: true) { [weak self, weak panel] timer in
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
        movementTimer?.invalidate()
        movementTimer = t
        RunLoop.main.add(t!, forMode: .common)
    }

    /// Gọi từ AppKit để về nhà ngay.
    func returnHome() {
        guard let panel = mascotPanel, let home = homePosition else { return }
        // Nếu đã ở gần nhà rồi thì bỏ qua
        let cur = panel.frame.origin
        guard hypot(cur.x - home.x, cur.y - home.y) > 10 else { return }
        stopWalk()
        goHome(panel: panel)
        scheduleNextWalk()
    }

    func triggerFetch() {
        guard let model = appModel, !model.isDND else { return }
        stopWalk()
        model.behaviorState = .fetch
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, let model = self.appModel else { return }
            model.behaviorState = nil
            model.accessories.functionalOverrides["hand"] = "papers"
            self.schedulePapersClear()
        }
    }

    private func schedulePapersClear() {
        papersTimer?.invalidate()
        papersTimer = MainRunLoopTimer.schedule(withTimeInterval: papersTimeout, repeats: false) { [weak self] _ in
            self?.clearPapers()
        }
    }

    func clearPapers() {
        papersTimer?.invalidate(); papersTimer = nil
        appModel?.accessories.functionalOverrides["hand"] = nil
    }

    func debugTriggerWalk() {
        guard let panel = mascotPanel else { print("[BehaviorEngine] mascotPanel is nil"); return }
        print("[BehaviorEngine] debugTriggerWalk — panel at \(panel.frame.origin)")
        let target = randomDestination(panel: panel)
        print("[BehaviorEngine] walking to \(target)")
        startWalk(to: target, panel: panel)
    }
}
