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
        if let cached = metaCache[skin.rawValue] { return cached }
        let result = SpriteSheetMeta.load(skin: skin)
        metaCache[skin.rawValue] = result
        return result
    }

    static func invalidateMetaCache() {
        metaCache.removeAll()
    }
}

let mascotFrameCount = 4

// MARK: - MascotFigure (dùng chung cho cửa sổ pet và Gallery — DECISIONS §6)

/// Sprite + item (một view, chung frame) + badge. Lật ngang cả nhóm sprite/item;
/// badge nằm ngoài nhóm để số không bị lật. Toạ độ đổi qua MascotGeometry.
struct MascotFigure: View {
    let image: NSImage?
    let items: [PlacedItem]
    let size: CGFloat
    let flipped: Bool
    let badgeCount: Int
    let badgeColor: Color?
    let badgeAnchor: NormPoint
    var badgeBounce: CGFloat = 1.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let img = image {
                MascotBody(spriteImage: img, items: items, size: size)
                    .scaleEffect(x: flipped ? -1 : 1, y: 1, anchor: .center)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(badgeColor ?? .gray)
                    .frame(width: size * 0.87, height: size * 0.87)
            }

            if badgeCount >= 1, let color = badgeColor {
                let badgeSize: CGFloat = size * 0.26
                let o = MascotGeometry(size: size, padding: 0, flipped: flipped)
                    .badgeOrigin(anchor: badgeAnchor, badgeSize: badgeSize)
                Text(badgeCount > 9 ? "9+" : "\(badgeCount)")
                    .font(.system(size: badgeSize * 0.52, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: badgeSize, height: badgeSize)
                    .background(Circle().fill(color))
                    .overlay(Circle().stroke(Color(red: 0.122, green: 0.118, blue: 0.114), lineWidth: 1.5))
                    .scaleEffect(badgeBounce)
                    .offset(x: o.x, y: o.y)
                    .zIndex(10)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - MascotView

struct MascotView: View {
    var mood: MascotMood
    var isDND: Bool
    var badgeCount: Int
    var skin: MascotSkin = .current
    var behaviorState: MascotSprites.State? = nil
    var spriteFlipped: Bool = false
    @ObservedObject var accessories: AccessoryManager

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
        let meta = MascotSprites.meta(skin: skin)
        let items = accessories.placedItems(state: artState, frame: frame, meta: meta, size: spriteSize)

        let rawAnchor = meta?.badgeAnchor(state: artState.rawValue, frame: frame) ?? (0.574, 0.18)
        MascotFigure(image: MascotSprites.frame(artState, frame, skin: skin),
                     items: items, size: spriteSize, flipped: spriteFlipped,
                     badgeCount: badgeCount, badgeColor: badgeColor,
                     badgeAnchor: NormPoint(CGFloat(rawAnchor.0), CGFloat(rawAnchor.1)),
                     badgeBounce: badgeBounce)
        .id(tickerInterval)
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

    private var tickerInterval: TimeInterval {
        if behaviorState == .walk || behaviorState == .celebrate { return 0.15 }
        switch mood {
        case .working:   return 0.22
        case .attention: return 0.3
        default:         return 0.5
        }
    }

    private var ticker: Publishers.Autoconnect<Timer.TimerPublisher> {
        return Timer.publish(every: tickerInterval, on: .main, in: .common).autoconnect()
    }
}
