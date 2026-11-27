import AppKit
import SwiftUI

/// Cửa sổ nhân vật: NSPanel nổi, không viền, không cướp focus, kéo thả được, nhớ vị trí.
final class MascotPanel: NSPanel {
    private let posKey = "deskbuddy.mascot.origin"

    init(model: AppModel, onTap: @escaping () -> Void) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true

        let root = MascotRootView(model: model, onTap: onTap)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 180, height: 180)
        contentView = hosting

        restorePosition()
    }

    // Không bao giờ thành key window chính (không cướp focus), nhưng vẫn nhận chuột.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show() {
        orderFrontRegardless()
    }

    // MARK: - Nhớ vị trí

    private func restorePosition() {
        if let s = UserDefaults.standard.string(forKey: posKey) {
            let p = NSPointFromString(s)
            setFrameOrigin(p)
        } else {
            // mặc định: góc phải dưới màn hình chính
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                setFrameOrigin(NSPoint(x: f.maxX - 200, y: f.minY + 80))
            }
        }
    }

    func savePosition() {
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: posKey)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        savePosition()
    }
}
