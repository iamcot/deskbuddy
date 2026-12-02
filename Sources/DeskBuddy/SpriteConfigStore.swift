import Foundation
import SwiftUI

// MARK: - MascotGeometry

struct MascotGeometry {
    let size: CGFloat
    let padding: CGFloat
    let flipped: Bool

    func toView(_ p: NormPoint) -> CGPoint {
        let x = flipped ? 1 - p.x : p.x
        return CGPoint(x: padding + x * size, y: padding + p.y * size)
    }

    func toNorm(_ v: CGPoint) -> NormPoint {
        var x = (v.x - padding) / size
        let y = (v.y - padding) / size
        if flipped { x = 1 - x }
        return NormPoint(x, y)
    }

    /// Tâm item (pt) sao cho điểm pivot của item trùng điểm slot. DECISIONS §6:
    /// mọi chỗ đổi toạ độ chuẩn hoá → pt đều qua MascotGeometry.
    func itemCenter(slot: NormPoint, pivot: NormPoint, itemSize: CGSize) -> CGPoint {
        let s = toView(slot)
        return CGPoint(x: s.x + (0.5 - pivot.x) * itemSize.width,
                       y: s.y + (0.5 - pivot.y) * itemSize.height)
    }

    /// Góc trên trái của badge (pt) khi neo ở đầu ăng-ten: badge nằm giữa theo ngang,
    /// 3/4 badge nằm trên điểm neo.
    func badgeOrigin(anchor: NormPoint, badgeSize: CGFloat) -> CGPoint {
        let a = toView(anchor)
        return CGPoint(x: a.x - badgeSize / 2, y: a.y - badgeSize * 0.75)
    }

    /// Khung bảng tên (pt). Khi lật, gương cả khung để số vẫn nằm đúng trên bảng
    /// (bản thân số không bị lật vì vẽ ngoài nhóm sprite).
    func plateRect(_ r: PlateRect) -> CGRect {
        let x = flipped ? 1 - r.x - r.w : r.x
        return CGRect(x: padding + CGFloat(x) * size, y: padding + CGFloat(r.y) * size,
                      width: CGFloat(r.w) * size, height: CGFloat(r.h) * size)
    }
}

// MARK: - SpriteConfigStore

@MainActor
final class SpriteConfigStore: ObservableObject {
    static let shared = SpriteConfigStore()

    // slots: [slotName: [stateName: NormPoint]]
    @Published var slots: [String: [String: NormPoint]] = [:]
    // items: [itemName: ItemDef]
    @Published var items: [String: ItemDef] = [:]

    private let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("DeskBuddy/Sprites", isDirectory: true)
    }()
    private var slotHistory: [[String: [String: NormPoint]]] = []
    private var itemHistory: [[String: ItemDef]] = []

    /// Slot đọc theo skin: mỗi skin có `slots` riêng trong `<skin>_sheet.json`
    /// (bạch tuộc cầm ly ở xúc tu, không đè lên bảng tên như khi dùng slot của cua).
    private(set) var skin: MascotSkin = .current

    private init() { load() }

    func setSkin(_ s: MascotSkin) {
        guard s != skin else { return }
        skin = s
        slotHistory.removeAll()
        slots = loadSlots()
        hiddenItems = loadHiddenItems()
    }

    /// Phụ kiện skin đã vẽ sẵn trong ảnh (bạch tuộc có tai nghe) → không vẽ đè thêm.
    /// Khai báo `"hiddenItems": ["headphones"]` trong `<skin>_sheet.json`.
    @Published private(set) var hiddenItems: Set<String> = []

    private func loadHiddenItems() -> Set<String> {
        guard let url = Bundle.module.url(forResource: skin.jsonName, withExtension: "json", subdirectory: "mascot"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["hiddenItems"] as? [String] else { return [] }
        return Set(list)
    }

    // MARK: - Load

    func load() {
        slots = loadSlots()
        hiddenItems = loadHiddenItems()
        items = loadItems()
    }

    private func loadSlots() -> [String: [String: NormPoint]] {
        // Try user override first, then bundle
        if let url = userSlotURL(), let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = json["slots"] as? [String: [String: [Double]]] {
            return parseSlots(raw)
        }
        // Bundle fallback
        if let url = Bundle.module.url(forResource: skin.jsonName, withExtension: "json", subdirectory: "mascot"),
           let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = json["slots"] as? [String: [String: [Double]]] {
            return parseSlots(raw)
        }
        return [:]
    }

    private func loadItems() -> [String: ItemDef] {
        let decoder = JSONDecoder()
        // Try user override first
        if let url = userItemURL(), let data = try? Data(contentsOf: url),
           let decoded = try? decoder.decode([String: ItemDef].self, from: data) {
            return decoded
        }
        // Bundle fallback
        if let url = Bundle.module.url(forResource: "items", withExtension: "json", subdirectory: "accessories"),
           let data = try? Data(contentsOf: url),
           let decoded = try? decoder.decode([String: ItemDef].self, from: data) {
            return decoded
        }
        return [:]
    }

    private func parseSlots(_ raw: [String: [String: [Double]]]) -> [String: [String: NormPoint]] {
        var result: [String: [String: NormPoint]] = [:]
        for (slot, states) in raw {
            var stateMap: [String: NormPoint] = [:]
            for (state, arr) in states where arr.count >= 2 {
                stateMap[state] = NormPoint(CGFloat(arr[0]), CGFloat(arr[1]))
            }
            result[slot] = stateMap
        }
        return result
    }

    // MARK: - Slot access

    func slotPoint(_ slot: String, state: MascotSprites.State, frame: Int,
                   meta: SpriteSheetMeta?) -> NormPoint {
        let stateMap = slots[slot] ?? [:]
        let base = stateMap[state.rawValue] ?? stateMap["default"] ?? NormPoint(0.5, 0.5)
        // Cộng độ lệch badge anchor theo frame
        guard let meta else { return base }
        let a0 = meta.badgeAnchor(state: state.rawValue, frame: 0)
        let aN = meta.badgeAnchor(state: state.rawValue, frame: frame)
        return NormPoint(base.x + CGFloat(aN.0 - a0.0), base.y + CGFloat(aN.1 - a0.1))
    }

    // MARK: - Live edit (kéo thả)

    func setSlotLive(_ slot: String, point: NormPoint, scope: SlotScope, state: MascotSprites.State) {
        var stateMap = slots[slot] ?? [:]
        switch scope {
        case .currentState:
            stateMap[state.rawValue] = point
        case .allStates:
            // Ghi vào default, xóa state riêng
            stateMap = ["default": point]
        }
        slots[slot] = stateMap
    }

    func setItemDef(_ name: String, def: ItemDef) {
        items[name] = def
    }

    // MARK: - Commit (ghi file)

    func commit() {
        slotHistory.append(slots)
        itemHistory.append(items)
        if slotHistory.count > 50 { slotHistory.removeFirst() }
        if itemHistory.count > 50 { itemHistory.removeFirst() }
        writeSlots()
        writeItems()
        MascotSprites.invalidateMetaCache()
        SpriteSheetMeta.invalidateSlotsCache()
    }

    func undo() {
        guard slotHistory.count > 1 else { return }
        slotHistory.removeLast()
        slots = slotHistory.last!
        itemHistory.removeLast()
        items = itemHistory.last ?? items
        writeSlots(); writeItems()
    }

    // MARK: - Write

    private func writeSlots() {
        guard let url = userSlotURL() else { return }
        // Đọc json gốc để giữ nguyên các key khác (badgeAnchors, cell, v.v.)
        var json: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = existing
        } else if let bundleURL = Bundle.module.url(forResource: skin.jsonName, withExtension: "json", subdirectory: "mascot"),
                  let data = try? Data(contentsOf: bundleURL),
                  let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = existing
        }
        // Ghi slots mới
        var rawSlots: [String: [String: [Double]]] = [:]
        for (slot, stateMap) in slots {
            rawSlots[slot] = stateMap.mapValues { [$0.x, $0.y] }
        }
        json["slots"] = rawSlots
        writeJSON(json, to: url)
    }

    private func writeItems() {
        guard let url = userItemURL() else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        writeAtomic(data, to: url)
    }

    private func writeJSON(_ obj: Any, to url: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                                      options: [.prettyPrinted, .sortedKeys]) else { return }
        writeAtomic(data, to: url)
    }

    private func writeAtomic(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".tmp")
        guard (try? data.write(to: tmp)) != nil else { return }
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    // MARK: - Export to project

    func exportToProject(projectRoot: String) {
        let fm = FileManager.default
        let slotDst = URL(fileURLWithPath: projectRoot)
            .appendingPathComponent("Sources/DeskBuddy/Resources/mascot/\(skin.jsonName).json")
        let itemDst = URL(fileURLWithPath: projectRoot)
            .appendingPathComponent("Sources/DeskBuddy/Resources/accessories/items.json")
        if let url = userSlotURL(), fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: slotDst)
            try? fm.copyItem(at: url, to: slotDst)
        }
        if let url = userItemURL(), fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: itemDst)
            try? fm.copyItem(at: url, to: itemDst)
        }
    }

    func resetToBundle() {
        if let url = userSlotURL() { try? FileManager.default.removeItem(at: url) }
        if let url = userItemURL() { try? FileManager.default.removeItem(at: url) }
        load()
    }

    // MARK: - URLs

    private func userSlotURL() -> URL? {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        return supportDir.appendingPathComponent("\(skin.jsonName).json")
    }

    private func userItemURL() -> URL? {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        return supportDir.appendingPathComponent("items.json")
    }
}

enum SlotScope { case currentState, allStates }
