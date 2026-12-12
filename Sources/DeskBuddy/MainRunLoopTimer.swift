import Foundation

/// Timer target and callback both live on the main run loop.
@MainActor
final class MainRunLoopTimer: NSObject {
    private let callback: (Timer) -> Void

    private init(_ callback: @escaping (Timer) -> Void) {
        self.callback = callback
        super.init()
    }

    @objc private func fire(_ timer: Timer) { callback(timer) }

    static func schedule(withTimeInterval interval: TimeInterval, repeats: Bool,
                         _ callback: @escaping (Timer) -> Void) -> Timer {
        let target = MainRunLoopTimer(callback)
        return Timer.scheduledTimer(timeInterval: interval, target: target,
                                    selector: #selector(fire(_:)), userInfo: nil, repeats: repeats)
    }
}
