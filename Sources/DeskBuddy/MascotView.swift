import SwiftUI
import Combine

/// Skin hiện tại của nhân vật. Lưu vào UserDefaults.
enum MascotSkin: String, CaseIterable {
    case crab, cat
    var displayName: String { rawValue.capitalized }
    /// Prefix tên file. Cat dùng file cũ (không prefix), crab dùng "crab_".
    var filePrefix: String { self == .crab ? "crab_" : "" }

    static var current: MascotSkin {
        get { MascotSkin(rawValue: UserDefaults.standard.string(forKey: "deskbuddy.skin") ?? "crab") ?? .crab }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "deskbuddy.skin") }
    }
}

/// Bộ sprite: load 4 frame / trạng thái từ Resources/mascot.
@MainActor
enum MascotSprites {
    enum State: String, CaseIterable {
        case idle, working, attention, done, error, sleeping, talking
    }

    private static var cache: [String: NSImage] = [:]

    static func frame(_ state: State, _ index: Int, skin: MascotSkin = .current) -> NSImage? {
        let name = "\(skin.filePrefix)\(state.rawValue)_\(index)"
        if let img = cache[name] { return img }
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "mascot"),
              let img = NSImage(contentsOf: url)
        else { return nil }
        cache[name] = img
        return img
    }
}

let mascotFrameCount = 4

/// Nhân vật pixel, animate qua 4 frame, hỗ trợ đổi skin.
struct MascotView: View {
    var mood: MascotMood
    var isDND: Bool
    var badgeCount: Int
    var skin: MascotSkin = .current

    @State private var frame = 0

    private var artState: MascotSprites.State {
        if isDND { return .sleeping }
        switch mood {
        case .noSession: return .idle
        case .idle:      return .idle
        case .working:   return .working
        case .attention: return .attention
        case .error:     return .error
        }
    }

    private var badgeColor: Color? {
        if isDND { return nil }
        switch mood {
        case .noSession: return nil
        case .working:   return Color(red: 0.851, green: 0.467, blue: 0.337) // #D97757
        case .attention: return Color(red: 0.851, green: 0.467, blue: 0.337)
        case .error:     return Color(red: 0.95, green: 0.35, blue: 0.33)
        case .idle:      return Color(red: 0.435, green: 0.702, blue: 0.478) // #6FB37A
        }
    }

    var body: some View {
        ZStack {
            if let img = MascotSprites.frame(artState, frame, skin: skin) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 104, height: 104)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(badgeColor ?? .gray)
                    .frame(width: 90, height: 90)
            }

            if badgeCount >= 1, let color = badgeColor {
                Text(badgeCount > 9 ? "9+" : "\(badgeCount)")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(color))
                    .overlay(Circle().stroke(Color(red: 0.122, green: 0.118, blue: 0.114), lineWidth: 1.5))
                    .offset(x: 34, y: -34) // ăng-ten crab ở trên đầu
                    .scaleEffect(badgeCount != frame ? 1.0 : 1.0) // bounce placeholder
            }
        }
        .frame(width: 140, height: 140)
        .onReceive(ticker) { _ in
            frame = (frame + 1) % mascotFrameCount
        }
        .onChange(of: artState) { _, _ in frame = 0 }
        .onChange(of: skin.rawValue) { _, _ in frame = 0 }
    }

    private var ticker: Publishers.Autoconnect<Timer.TimerPublisher> {
        let interval: TimeInterval
        switch mood {
        case .working:   interval = 0.22
        case .attention: interval = 0.3
        default:         interval = 0.5
        }
        return Timer.publish(every: interval, on: .main, in: .common).autoconnect()
    }
}
