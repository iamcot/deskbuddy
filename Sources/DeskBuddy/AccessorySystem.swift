import SwiftUI

// MARK: - Data model

struct NormPoint: Codable {
    var x: CGFloat
    var y: CGFloat
    init(_ x: CGFloat, _ y: CGFloat) { self.x = x; self.y = y }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(CGFloat.self)
        y = try c.decode(CGFloat.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x); try c.encode(y)
    }
}

struct ItemDef: Codable {
    let file: String
    let slot: String
    let pivot: NormPoint
    let scale: CGFloat
    let layer: Layer
    let rotation: CGFloat?
    enum Layer: String, Codable { case back, front }
}

struct PlacedItem: Identifiable {
    let id: String          // item name
    let image: NSImage
    let def: ItemDef
    let slotPoint: NormPoint
}

// MARK: - Item registry

@MainActor
final class ItemRegistry {
    static let shared = ItemRegistry()
    private(set) var defs: [String: ItemDef] = [:]
    private var imageCache: [String: NSImage] = [:]

    private init() { load() }

    private func load() {
        guard let url = Bundle.module.url(forResource: "items", withExtension: "json",
                                          subdirectory: "accessories"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: ItemDef].self, from: data)
        else { print("[ItemRegistry] failed to load items.json"); return }
        defs = decoded
    }

    func image(for item: String, def: ItemDef) -> NSImage? {
        if let img = imageCache[item] { return img }
        guard let url = Bundle.module.url(forResource: def.file.replacingOccurrences(of: ".png", with: ""),
                                          withExtension: "png", subdirectory: "accessories"),
              let img = NSImage(contentsOf: url)
        else { return nil }
        imageCache[item] = img
        return img
    }
}

// MARK: - Slot resolver (dùng SpriteConfigStore)

@MainActor
func resolveSlotPoint(slot: String, state: MascotSprites.State, frame: Int,
                      meta: SpriteSheetMeta?) -> NormPoint {
    return SpriteConfigStore.shared.slotPoint(slot, state: state, frame: frame, meta: meta)
}

// MARK: - SpriteSheetMeta extension for slots

nonisolated(unsafe) private var _slotsCache: [String: [String: NormPoint]]? = nil

extension SpriteSheetMeta {
    var slots: [String: [String: NormPoint]]? {
        if let cached = _slotsCache { return cached }
        guard let url = Bundle.module.url(forResource: "crab_sheet", withExtension: "json",
                                          subdirectory: "mascot"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawSlots = json["slots"] as? [String: [String: [Double]]]
        else { return nil }
        var result: [String: [String: NormPoint]] = [:]
        for (slot, states) in rawSlots {
            var stateMap: [String: NormPoint] = [:]
            for (state, arr) in states where arr.count >= 2 {
                stateMap[state] = NormPoint(CGFloat(arr[0]), CGFloat(arr[1]))
            }
            result[slot] = stateMap
        }
        _slotsCache = result
        return result
    }

    static func invalidateSlotsCache() { _slotsCache = nil }
}

// MARK: - MascotBody

struct MascotBody: View {
    let spriteImage: NSImage
    let items: [PlacedItem]
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            // back items (áo choàng, khăn quàng phía sau)
            ForEach(items.filter { $0.def.layer == .back }) { itemView($0) }

            // sprite
            Image(nsImage: spriteImage)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .position(x: size / 2, y: size / 2)

            // front items
            ForEach(items.filter { $0.def.layer == .front }) { itemView($0) }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func itemView(_ item: PlacedItem) -> some View {
        let imgSize = item.image.size
        let aspect = imgSize.height / max(imgSize.width, 1)
        let w = item.def.scale * size
        let h = w * aspect
        // tâm item sao cho pivot trùng điểm slot (cả nhóm đã được lật ở ngoài → flipped: false)
        let c = MascotGeometry(size: size, padding: 0, flipped: false)
            .itemCenter(slot: item.slotPoint, pivot: item.def.pivot, itemSize: CGSize(width: w, height: h))
        let cx = c.x
        let cy = c.y

        Image(nsImage: item.image)
            .interpolation(.none)
            .resizable()
            .frame(width: w, height: h)
            .rotationEffect(.degrees(item.def.rotation ?? 0),
                            anchor: UnitPoint(x: item.def.pivot.x, y: item.def.pivot.y))
            .position(x: snap(cx, size: size), y: snap(cy, size: size))
    }

    private func snap(_ v: CGFloat, size: CGFloat) -> CGFloat {
        let pixel = size / 24   // ~24 pixel-art pixels ngang cho crab sprite
        return (v / pixel).rounded() * pixel
    }
}

// MARK: - AccessorySlot enum (kept for compatibility)

enum AccessorySlot: String, CaseIterable { case head, hand, body }

// MARK: - AccessoryManager

@MainActor
final class AccessoryManager: ObservableObject {
    // Active accessories theo slot: slot name → item name
    @Published var activeAccessories: [String: String] = [:]

    // External override (BehaviorEngine, debug menu...)
    var functionalOverrides: [String: String?] = [:] {
        didSet { update() }
    }

    private var timer: Timer?

    func start() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func update() {
        let hour = Calendar.current.component(.hour, from: Date())
        var byTime: [String: String] = [:]
        if hour >= 7 && hour < 10 { byTime["hand"] = "coffee" }
        if hour >= 21 || hour < 2 { byTime["head"] = "sleep_cap" }

        var result = byTime
        for (slot, item) in functionalOverrides {
            if let item { result[slot] = item } else { result.removeValue(forKey: slot) }
        }
        activeAccessories = result
    }

    func placedItems(state: MascotSprites.State, frame: Int,
                     meta: SpriteSheetMeta?, size: CGFloat) -> [PlacedItem] {
        let store = SpriteConfigStore.shared
        let registry = ItemRegistry.shared
        var result: [PlacedItem] = []
        for (slot, itemName) in activeAccessories where !store.hiddenItems.contains(itemName) {
            guard let def = store.items[itemName],
                  let img = registry.image(for: itemName, def: def)
            else { continue }
            let slotPt = resolveSlotPoint(slot: slot, state: state, frame: frame, meta: meta)
            result.append(PlacedItem(id: itemName, image: img, def: def, slotPoint: slotPt))
        }
        return result
    }
}
