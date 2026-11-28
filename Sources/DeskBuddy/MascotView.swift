import SwiftUI
import Combine

/// Skin hiện tại của nhân vật. Lưu vào UserDefaults.
enum MascotSkin: String, CaseIterable {
    case crab, cat
    var displayName: String { rawValue.capitalized }
    var filePrefix: String { self == .crab ? "crab_" : "" }
    var jsonName: String { rawValue == "crab" ? "crab_sheet" : "cat_sheet" }

    static var current: MascotSkin {
        get { MascotSkin(rawValue: UserDefaults.standard.string(forKey: "deskbuddy.skin") ?? "crab") ?? .crab }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "deskbuddy.skin") }
    }
}

// MARK: - SpriteSheet JSON

struct SpriteSheetMeta {
    let cell: Int
    /// badgeAnchors[state][frame] = (x, y) normalized 0-1, origin top-left of cell
    let badgeAnchors: [String: [(Double, Double)]]

    static func load(skin: MascotSkin) -> SpriteSheetMeta? {
        guard let url = Bundle.module.url(forResource: skin.jsonName, withExtension: "json",
                                          subdirectory: "mascot"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let cell = json["cell"] as? Int ?? 237
        var anchors: [String: [(Double, Double)]] = [:]
        if let raw = json["badgeAnchors"] as? [String: [[Double]]] {
            for (k, v) in raw {
                anchors[k] = v.map { ($0[0], $0[1]) }
            }
        }
        return SpriteSheetMeta(cell: cell, badgeAnchors: anchors)
    }

    func badgeAnchor(state: String, frame: Int) -> (Double, Double) {
        guard let frames = badgeAnchors[state], frame < frames.count else { return (0.5, 0.08) }
        return frames[frame]
    }
}

// MARK: - Sprites

@MainActor
enum MascotSprites {
    enum State: String, CaseIterable {
        case idle, working, attention, done, error, sleeping, talking
        // BEHAVIORS states (CRT sheet)
        case walk, celebrate, fetch, sit
    }
    private static var cache: [String: NSImage] = [:]
    private static var metaCache: [String: SpriteSheetMeta] = [:]

    static func frame(_ state: State, _ index: Int, skin: MascotSkin = .current) -> NSImage? {
        let name = "\(skin.filePrefix)\(state.rawValue)_\(index)"
        if let img = cache[name] { return img }
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "mascot"),
              let img = NSImage(contentsOf: url) else { return nil }
        cache[name] = img
        return img
    }

    static func meta(skin: MascotSkin = .current) -> SpriteSheetMeta? {
        if let m = metaCache[skin.rawValue] { return m }
        let m = SpriteSheetMeta.load(skin: skin)
        if let m { metaCache[skin.rawValue] = m }
        return m
    }
}

let mascotFrameCount = 4

// MARK: - MascotView

struct MascotView: View {
    var mood: MascotMood
    var isDND: Bool
    var badgeCount: Int
    var skin: MascotSkin = .current
    var behaviorState: MascotSprites.State? = nil
    var spriteFlipped: Bool = false

    private let spriteSize: CGFloat = 104

    @State private var frame = 0
    @State private var badgeBounce: CGFloat = 1.0
    @State private var prevBadgeCount = 0

    private var artState: MascotSprites.State {
        if let s = behaviorState { return s }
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
        case .working, .attention: return Color(red: 0.851, green: 0.467, blue: 0.337) // #D97757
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
                    .frame(width: spriteSize, height: spriteSize)
                    .scaleEffect(x: spriteFlipped ? -1 : 1, y: 1)
                    .overlay(alignment: .topLeading) { badgeOverlay }
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(badgeColor ?? .gray)
                    .frame(width: 90, height: 90)
            }
        }
        .frame(width: 140, height: 140)
        .onReceive(ticker) { _ in
            frame = (frame + 1) % mascotFrameCount
        }
        .onChange(of: artState) { _, _ in frame = 0 }
        .onChange(of: skin.rawValue) { _, _ in frame = 0 }
        .onChange(of: badgeCount) { _, new in
            if new != prevBadgeCount {
                prevBadgeCount = new
                withAnimation(.spring(response: 0.25, dampingFraction: 0.5)) { badgeBounce = 1.2 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    withAnimation(.spring(response: 0.15)) { badgeBounce = 1.0 }
                }
            }
        }
    }

    @ViewBuilder
    private var badgeOverlay: some View {
        if badgeCount >= 1, let color = badgeColor {
            let anchor = MascotSprites.meta(skin: skin)?.badgeAnchor(state: artState.rawValue, frame: frame) ?? (0.574, 0.18)
            let badgeSize: CGFloat = spriteSize * 0.26  // ~27pt at 104pt sprite
            // Vị trí tâm badge trong hệ toạ độ sprite (0,0 = top-left)
            let cx = CGFloat(anchor.0) * spriteSize
            let cy = CGFloat(anchor.1) * spriteSize
            // Offset từ topLeading để tâm badge nằm tại (cx, cy)
            let ox = cx - badgeSize / 2
            let oy = cy - badgeSize * 0.75  // lộ chân anten phía dưới badge

            Text(badgeCount > 9 ? "9+" : "\(badgeCount)")
                .font(.system(size: badgeSize * 0.52, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .frame(width: badgeSize, height: badgeSize)
                .background(Circle().fill(color))
                .overlay(Circle().stroke(Color(red: 0.122, green: 0.118, blue: 0.114), lineWidth: 1.5))
                .scaleEffect(badgeBounce)
                .offset(x: ox, y: oy)
        }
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
