import SwiftUI
import Combine

/// Skin hiện tại của nhân vật. Lưu vào UserDefaults.
enum MascotSkin: String, CaseIterable {
    case crab, cat, octopus
    var displayName: String {
        switch self {
        case .crab: return "Crab"
        case .cat: return "Cat"
        case .octopus: return "Octopus"
        }
    }
    /// Tên file frame: `<prefix><state>_<i>.png` trong Resources/mascot.
    var filePrefix: String {
        switch self {
        case .crab: return "crab_"
        case .cat: return ""
        case .octopus: return "octopus_"
        }
    }
    var jsonName: String { "\(rawValue)_sheet" }
    /// Đã có ảnh trong bundle chưa (octopus chỉ hiện trong menu khi đã chạy tools/prepare_octopus.py).
    var isAvailable: Bool {
        Bundle.module.url(forResource: "\(filePrefix)idle_0", withExtension: "png", subdirectory: "mascot") != nil
    }

    static var current: MascotSkin {
        get { MascotSkin(rawValue: UserDefaults.standard.string(forKey: "deskbuddy.skin") ?? "crab") ?? .crab }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "deskbuddy.skin") }
    }
}

// MARK: - SpriteSheet JSON

/// Bảng tên trên ngực (skin bạch tuộc): hình chữ nhật chuẩn hoá 0–1 trong ô, gốc trên trái.
struct PlateRect: Equatable {
    var x: Double, y: Double, w: Double, h: Double
}

struct SpriteSheetMeta {
    let cell: Int
    /// badgeAnchors[state][frame] = (x, y) normalized 0-1, origin top-left of cell
    let badgeAnchors: [String: [(Double, Double)]]
    /// Skin có bảng tên (octopus): plates[state][frame]. Rỗng = dùng badge tròn như crab.
    var plates: [String: [PlateRect]] = [:]
    /// Đầu xúc tu để gắn giấy: paperAnchors[state][frame][i], i theo thứ tự hiện giấy.
    var paperAnchors: [String: [[(Double, Double)]]] = [:]
    /// Chiều rộng tờ giấy theo % chiều rộng ô, và điểm cầm (pivot) trong ảnh giấy.
    var paperScale: Double = 0.16
    var paperPivot: (Double, Double) = (0.5, 0.85)

    var usesPlate: Bool { !plates.isEmpty }

    static func load(skin: MascotSkin) -> SpriteSheetMeta? {
        guard let url = Bundle.module.url(forResource: skin.jsonName, withExtension: "json",
                                          subdirectory: "mascot"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return parse(data)
    }

    /// Tách riêng để test được bằng json mẫu.
    static func parse(_ data: Data) -> SpriteSheetMeta? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let cell = json["cell"] as? Int ?? 237
        var anchors: [String: [(Double, Double)]] = [:]
        if let raw = json["badgeAnchors"] as? [String: [[Double]]] {
            for (k, v) in raw {
                anchors[k] = v.filter { $0.count >= 2 }.map { ($0[0], $0[1]) }
            }
        }
        var meta = SpriteSheetMeta(cell: cell, badgeAnchors: anchors)
        if let raw = json["plates"] as? [String: [[Double]]] {
            for (k, v) in raw {
                meta.plates[k] = v.filter { $0.count >= 4 }.map { PlateRect(x: $0[0], y: $0[1], w: $0[2], h: $0[3]) }
            }
        }
        if let raw = json["paperAnchors"] as? [String: [[[Double]]]] {
            for (k, frames) in raw {
                meta.paperAnchors[k] = frames.map { pts in pts.filter { $0.count >= 2 }.map { ($0[0], $0[1]) } }
            }
        }
        if let paper = json["paper"] as? [String: Any] {
            if let s = paper["scale"] as? Double { meta.paperScale = s }
            if let p = paper["pivot"] as? [Double], p.count >= 2 { meta.paperPivot = (p[0], p[1]) }
        }
        return meta
    }

    func badgeAnchor(state: String, frame: Int) -> (Double, Double) {
        guard let frames = badgeAnchors[state], frame < frames.count else { return (0.5, 0.08) }
        return frames[frame]
    }

    /// Frame thiếu thì lấy frame gần nhất cùng state, state thiếu thì lấy idle.
    func plate(state: String, frame: Int) -> PlateRect? {
        guard let frames = plates[state] ?? plates["idle"], !frames.isEmpty else { return nil }
        return frames[min(frame, frames.count - 1)]
    }

    func paperAnchors(state: String, frame: Int) -> [(Double, Double)] {
        guard let frames = paperAnchors[state] ?? paperAnchors["idle"], !frames.isEmpty else { return [] }
        return frames[min(frame, frames.count - 1)]
    }
}

/// Cách hiện số session trên bảng tên và số tờ giấy (skin bạch tuộc). Thuần, có test.
enum SessionDisplay {
    static let maxPapers = 8

    /// nil = không hiện gì (0 session). Quá 8 thì "8+".
    static func plateText(count: Int) -> String? {
        if count <= 0 { return nil }
        return count > maxPapers ? "\(maxPapers)+" : "\(count)"
    }

    /// Thứ tự session gắn vào giấy: chờ duyệt → treo → đang chạy → idle.
    static func paperOrder(_ states: [SessionState]) -> [SessionState] {
        func rank(_ s: SessionState) -> Int {
            switch s {
            case .waitingForUser: return 0
            case .stale: return 1
            case .working: return 2
            case .idle: return 3
            }
        }
        return states.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map { $0.element }
    }

    /// Bỏ các đầu xúc tu gần điểm đang cầm phụ kiện (khoảng cách chuẩn hoá < radius), giữ thứ tự.
    static func freeAnchors(_ anchors: [(Double, Double)], reserved: (Double, Double)?,
                            radius: Double = 0.15) -> [(Double, Double)] {
        guard let r = reserved else { return anchors }
        return anchors.filter { hypot($0.0 - r.0, $0.1 - r.1) >= radius }
    }

    static let perStack = 4

    /// Điểm cầm xấp giấy: đầu xúc tu ngoài cùng trái và phải. Hai điểm quá gần nhau (bị phụ kiện
    /// chiếm một bên) thì chỉ còn một xấp.
    static func stackPoints(_ anchors: [(Double, Double)]) -> [(Double, Double)] {
        guard let l = anchors.min(by: { $0.0 < $1.0 }), let r = anchors.max(by: { $0.0 < $1.0 }) else { return [] }
        return r.0 - l.0 < 0.2 ? [l] : [l, r]
    }

    /// Vị trí từng tờ: tờ i vào xấp i % số xấp, tờ sau lệch ra ngoài và lên trên, nghiêng thêm,
    /// mỗi xấp tối đa `perStack` tờ. Toạ độ chuẩn hoá 0–1, chưa lật.
    static func stackLayout(count: Int, stacks: [(Double, Double)])
        -> [(x: Double, y: Double, rotation: Double, depth: Int)] {
        guard !stacks.isEmpty else { return [] }
        let n = min(count, perStack * stacks.count)
        return (0..<max(0, n)).map { i in
            let s = stacks[i % stacks.count]
            let j = i / stacks.count
            let out: Double = s.0 < 0.5 ? -1 : 1
            return (x: s.0 + out * 0.02 * Double(j), y: s.1 - 0.03 * Double(j),
                    rotation: out * (6 + 7 * Double(j)), depth: j)
        }
    }

    /// Số tờ giấy cầm trên xúc tu: bằng số session, tối đa 8 (và tối đa số đầu xúc tu có).
    static func paperCount(count: Int, anchors: Int) -> Int {
        max(0, min(count, maxPapers, anchors))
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

    /// Tờ giấy thứ i (0–7) của skin có bảng tên: `<prefix>paper_<i>.png`.
    static func paper(_ index: Int, skin: MascotSkin = .current) -> NSImage? {
        let name = "\(skin.filePrefix)paper_\(index)"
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

/// Một tờ giấy cầm trên đầu xúc tu (skin bạch tuộc). Toạ độ chuẩn hoá trong ô, chưa lật.
struct PlacedPaper: Identifiable {
    let id: Int
    let image: NSImage
    let anchor: NormPoint
    /// Trạng thái session mà tờ giấy này đại diện (nil = không biết, không vẽ dấu).
    var status: SessionState? = nil
    /// Nghiêng (độ) quanh tâm tờ giấy; xấp giấy xoè ra ngoài.
    var rotation: Double = 0
    /// Thứ tự trong xấp: 0 = tờ trước nhất (vẽ sau cùng).
    var depth: Int = 0
}

/// Lớp số session + giấy của skin có bảng tên. nil = skin dùng badge tròn.
struct PlateOverlay {
    let plate: PlateRect
    let text: String?          // nil = bảng trống
    let papers: [PlacedPaper]
    let paperScale: CGFloat
    let paperPivot: NormPoint

    @MainActor
    static func make(meta: SpriteSheetMeta?, skin: MascotSkin, state: String, frame: Int,
                     count: Int, visible: Bool, reserved: NormPoint? = nil,
                     statuses: [SessionState] = []) -> PlateOverlay? {
        guard let meta, meta.usesPlate, let plate = meta.plate(state: state, frame: frame) else { return nil }
        let n = visible ? count : 0
        // Xúc tu đang cầm phụ kiện (ly cà phê ở slot hand) thì không cầm giấy.
        let anchors = SessionDisplay.freeAnchors(meta.paperAnchors(state: state, frame: frame),
                                                 reserved: reserved.map { (Double($0.x), Double($0.y)) })
        // Giấy gom thành tối đa 2 xấp ở xúc tu ngoài cùng trái/phải (không rải mỗi xúc tu một tờ):
        // gọn mắt, và lúc working hai xúc tu trước gõ phím thì hai xúc tu bên vẫn rảnh.
        let stacks = SessionDisplay.stackPoints(anchors)
        let layout = SessionDisplay.stackLayout(count: min(n, SessionDisplay.maxPapers), stacks: stacks)
        // Session quan trọng nhất (chờ duyệt, treo) là tờ trước nhất của xấp.
        let ordered = SessionDisplay.paperOrder(statuses)
        var papers: [PlacedPaper] = []
        for (i, l) in layout.enumerated() {
            guard let img = MascotSprites.paper(i, skin: skin) else { continue }
            papers.append(PlacedPaper(id: i, image: img,
                                      anchor: NormPoint(CGFloat(l.x), CGFloat(l.y)),
                                      status: i < ordered.count ? ordered[i] : nil,
                                      rotation: l.rotation, depth: l.depth))
        }
        return PlateOverlay(plate: plate, text: SessionDisplay.plateText(count: n), papers: papers,
                            paperScale: CGFloat(meta.paperScale),
                            paperPivot: NormPoint(CGFloat(meta.paperPivot.0), CGFloat(meta.paperPivot.1)))
    }
}

/// Sprite + item (một view, chung frame) + badge. Lật ngang cả nhóm sprite/item/giấy;
/// badge và số trên bảng tên nằm ngoài nhóm để số không bị lật. Toạ độ đổi qua MascotGeometry.
struct MascotFigure: View {
    let image: NSImage?
    let items: [PlacedItem]
    let size: CGFloat
    let flipped: Bool
    let badgeCount: Int
    let badgeColor: Color?
    let badgeAnchor: NormPoint
    var badgeBounce: CGFloat = 1.0
    var plate: PlateOverlay? = nil
    var blinkOn: Bool = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let img = image {
                ZStack(alignment: .topLeading) {
                    MascotBody(spriteImage: img, items: items, size: size)
                    if let plate { PaperLayer(overlay: plate, size: size, blinkOn: blinkOn) }
                }
                .frame(width: size, height: size)
                .scaleEffect(x: flipped ? -1 : 1, y: 1, anchor: .center)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(badgeColor ?? .gray)
                    .frame(width: size * 0.87, height: size * 0.87)
            }

            if let plate {
                if let text = plate.text, let color = badgeColor {
                    let r = MascotGeometry(size: size, padding: 0, flipped: flipped).plateRect(plate.plate)
                    // Bảng tên trong ảnh chỉ ~11×6 pt ở 104 pt: vẽ đè một thẻ pixel riêng,
                    // ô pixel ≈ size/64 (làm tròn 0.5 pt), tâm trùng tâm bảng tên.
                    let px = max(1, (size / 64 * 2).rounded() / 2)
                    let tag = PixelTag.size(text: text, px: px)
                    PixelTag(text: text, color: color, px: px)
                        .frame(width: tag.width, height: tag.height)
                        .scaleEffect(badgeBounce)
                        .offset(x: ((r.midX - tag.width / 2) * 2).rounded() / 2,   // bám lưới 0.5 pt (Retina)
                                y: ((r.midY - tag.height / 2) * 2).rounded() / 2)
                        .zIndex(10)
                }
            } else if badgeCount >= 1, let color = badgeColor {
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

/// Giấy trên đầu xúc tu. Nằm trong nhóm bị lật nên dùng geometry không lật.
struct PaperLayer: View {
    let overlay: PlateOverlay
    let size: CGFloat
    /// Dấu "chờ duyệt" nhấp nháy theo frame sprite (cùng một frame index, DECISIONS §6).
    var blinkOn: Bool = true

    var body: some View {
        let g = MascotGeometry(size: size, padding: 0, flipped: false)
        ZStack(alignment: .topLeading) {
            // tờ sau vẽ trước, tờ trước nhất (depth 0) nằm trên cùng
            ForEach(overlay.papers.sorted { $0.depth > $1.depth }) { p in
                let w = overlay.paperScale * size
                let h = w * p.image.size.height / max(p.image.size.width, 1)
                let c = g.itemCenter(slot: p.anchor, pivot: overlay.paperPivot, itemSize: CGSize(width: w, height: h))
                let px = max(1, (size / 64 * 2).rounded() / 2)
                ZStack(alignment: .topTrailing) {
                    Image(nsImage: p.image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: w, height: h)
                    // Dấu trạng thái ở góc trên phía ngoài tờ giấy (lật cùng nhóm).
                    if let st = p.status, !(st == .waitingForUser && !blinkOn) {
                        PaperStatusMark(status: st, px: px)
                            .frame(width: px * 4, height: px * 4)
                            .offset(x: px, y: -px)
                    }
                }
                .frame(width: w, height: h)
                .rotationEffect(.degrees(p.rotation))
                .position(x: c.x, y: c.y)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Dấu trạng thái 4×4 ô pixel trên tờ giấy: viền charcoal, ruột màu theo trạng thái.
/// Vàng = chờ bạn duyệt (nhấp nháy), cam = đang chạy, đỏ = treo, xanh = xong/idle.
struct PaperStatusMark: View {
    let status: SessionState
    let px: CGFloat

    static func color(_ s: SessionState) -> Color {
        switch s {
        case .waitingForUser: return Color(red: 0.98, green: 0.80, blue: 0.20)
        case .working:        return Color(red: 0.851, green: 0.467, blue: 0.337) // #D97757
        case .stale:          return Color(red: 0.95, green: 0.35, blue: 0.33)
        case .idle:           return Color(red: 0.435, green: 0.702, blue: 0.478) // #6FB37A
        }
    }

    var body: some View {
        Canvas { ctx, sz in
            let full = CGRect(origin: .zero, size: sz)
            // bo góc kiểu pixel: bỏ 4 ô góc
            var outer = Path()
            outer.addRect(CGRect(x: px, y: 0, width: sz.width - 2 * px, height: sz.height))
            outer.addRect(CGRect(x: 0, y: px, width: sz.width, height: sz.height - 2 * px))
            ctx.fill(outer, with: .color(Color(red: 0.122, green: 0.118, blue: 0.114)))
            ctx.fill(Path(full.insetBy(dx: px, dy: px)), with: .color(Self.color(status)))
        }
        .allowsHitTesting(false)
    }
}

/// Font pixel 3×5 vẽ bằng Canvas (không bundle font, không tải mạng). Mỗi glyph là 5 hàng bit.
enum PixelFont {
    static let glyphs: [Character: [UInt8]] = [
        "0": [0b111, 0b101, 0b101, 0b101, 0b111],
        "1": [0b010, 0b110, 0b010, 0b010, 0b111],
        "2": [0b111, 0b001, 0b111, 0b100, 0b111],
        "3": [0b111, 0b001, 0b111, 0b001, 0b111],
        "4": [0b101, 0b101, 0b111, 0b001, 0b001],
        "5": [0b111, 0b100, 0b111, 0b001, 0b111],
        "6": [0b111, 0b100, 0b111, 0b101, 0b111],
        "7": [0b111, 0b001, 0b010, 0b010, 0b010],
        "8": [0b111, 0b101, 0b111, 0b101, 0b111],
        "9": [0b111, 0b101, 0b111, 0b001, 0b111],
        "+": [0b000, 0b010, 0b111, 0b010, 0b000],
    ]
    /// Độ rộng chuỗi theo đơn vị pixel font (3 cột mỗi chữ, cách 1 cột).
    static func width(of text: String) -> Int { max(0, text.count * 4 - 1) }
}

/// Thẻ tên pixel: nền trắng ngà, viền charcoal 1 ô, số màu trạng thái ở giữa
/// (cách viền 1 ô theo ngang, sát viền theo dọc cho thẻ thấp gọn).
struct PixelTag: View {
    let text: String
    let color: Color
    let px: CGFloat

    /// Kích thước thẻ (pt): ngang = chữ + 1 ô lề + 1 ô viền mỗi bên; dọc = 5 + 1 ô viền mỗi bên.
    static func size(text: String, px: CGFloat) -> CGSize {
        CGSize(width: CGFloat(PixelFont.width(of: text) + 4) * px, height: CGFloat(5 + 2) * px)
    }

    var body: some View {
        Canvas { ctx, sz in
            let full = CGRect(origin: .zero, size: sz)
            ctx.fill(Path(full), with: .color(Color(red: 0.122, green: 0.118, blue: 0.114)))
            ctx.fill(Path(full.insetBy(dx: px, dy: px)), with: .color(Color(red: 0.99, green: 0.98, blue: 0.95)))
            var path = Path()
            for (i, ch) in text.enumerated() {
                guard let rows = PixelFont.glyphs[ch] else { continue }
                for (r, bits) in rows.enumerated() {
                    for c in 0..<3 where (bits >> (2 - c)) & 1 == 1 {
                        path.addRect(CGRect(x: CGFloat(2 + i * 4 + c) * px, y: CGFloat(1 + r) * px,
                                            width: px, height: px))
                    }
                }
            }
            ctx.fill(path, with: .color(color))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - MascotView

struct MascotView: View {
    var mood: MascotMood
    var isDND: Bool
    var badgeCount: Int
    /// Trạng thái từng session (skin bạch tuộc: mỗi tờ giấy một dấu màu).
    var sessionStates: [SessionState] = []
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
                     badgeBounce: badgeBounce,
                     plate: PlateOverlay.make(meta: meta, skin: skin, state: artState.rawValue, frame: frame,
                                              count: badgeCount, visible: badgeColor != nil,
                                              reserved: accessories.activeAccessories["hand"] == nil ? nil
                                                  : resolveSlotPoint(slot: "hand", state: artState, frame: frame, meta: meta),
                                              statuses: sessionStates),
                     blinkOn: frame % 2 == 0)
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
