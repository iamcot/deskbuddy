import SwiftUI
import AppKit

// MARK: - Gallery Window

final class GalleryWindowController: NSWindowController {
    static var shared: GalleryWindowController?

    static func show(accessories: AccessoryManager) {
        if let existing = shared {
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        win.title = "Sprite Gallery"
        win.center()
        win.contentView = NSHostingView(rootView: GalleryView(accessories: accessories))
        win.level = .floating
        let wc = GalleryWindowController(window: win)
        shared = wc
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - GalleryView

struct GalleryView: View {
    @ObservedObject var accessories: AccessoryManager
    @ObservedObject var store = SpriteConfigStore.shared

    @State private var selectedState: MascotSprites.State = .idle
    @State private var frameIdx: Int = 0
    @State private var paused: Bool = false
    @State private var flipped: Bool = false
    @State private var displaySize: CGFloat = 128
    @State private var showDebug: Bool = true
    @State private var selectedSlot: String? = nil
    @State private var applyScope: SlotScope = .currentState
    @FocusState private var focused: Bool

    @State private var skin: MascotSkin = .current
    @State private var previewCount: Int = 3
    /// Trạng thái mẫu cho giấy khi xem trước (lặp lại nếu nhiều session hơn).
    private let previewStates: [SessionState] = [.working, .waitingForUser, .idle, .stale]
    private let padding: CGFloat = 32

    var geo: MascotGeometry {
        MascotGeometry(size: displaySize, padding: padding, flipped: flipped)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Left: sprite canvas
            VStack(spacing: 10) {
                controls
                Divider()
                canvas
                legend
                actionButtons
                Spacer()
            }
            .frame(minWidth: 420)

            Divider()

            // Right: item panel
            itemPanel
                .frame(width: 220)
                .padding()
        }
        .padding(.top, 12)
        .focusable()
        .focused($focused)
        .onAppear { focused = true; store.setSkin(skin) }
        .onDisappear { store.setSkin(.current) }   // trả slot về skin pet đang dùng
        .onKeyPress(.leftArrow)  { nudge(dx: -0.01, dy: 0);    return .handled }
        .onKeyPress(.rightArrow) { nudge(dx:  0.01, dy: 0);    return .handled }
        .onKeyPress(.upArrow)    { nudge(dx: 0, dy: -0.01);    return .handled }
        .onKeyPress(.downArrow)  { nudge(dx: 0, dy:  0.01);    return .handled }
        .onKeyPress(.tab)        { selectNextSlot();             return .handled }
        .onReceive(Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()) { _ in
            guard !paused else { return }
            frameIdx = (frameIdx + 1) % 4
        }
    }

    // MARK: - Controls

    var controls: some View {
        VStack(spacing: 6) {
            HStack {
                Text("State").frame(width: 40, alignment: .trailing)
                Picker("", selection: $selectedState) {
                    ForEach(MascotSprites.State.allCases, id: \.self) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .frame(width: 150)
                Stepper("Frame \(frameIdx)", value: $frameIdx, in: 0...3)
                    .frame(width: 120)
                Toggle("Pause", isOn: $paused)
                Toggle("Flip", isOn: $flipped)
                Toggle("Debug", isOn: $showDebug)
            }
            HStack {
                Text("Skin").frame(width: 40, alignment: .trailing)
                Picker("", selection: $skin) {
                    ForEach(MascotSkin.allCases.filter { $0.isAvailable || $0 == skin }, id: \.self) { s in Text(s.displayName).tag(s) }
                }
                .frame(width: 150)
                .onChange(of: skin) { _, new in store.setSkin(new) }
                Stepper("Sessions \(previewCount)", value: $previewCount, in: 0...12)
                    .frame(width: 140)
            }
            HStack {
                Text("Size:").frame(width: 40, alignment: .trailing)
                Picker("", selection: $displaySize) {
                    Text("64").tag(CGFloat(64))
                    Text("96").tag(CGFloat(96))
                    Text("128").tag(CGFloat(128))
                }
                .pickerStyle(.segmented).frame(width: 150)
                Text("Apply to:")
                Picker("", selection: $applyScope) {
                    Text("Current state").tag(SlotScope.currentState)
                    Text("All states").tag(SlotScope.allStates)
                }
                .frame(width: 180)
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Canvas

    var canvas: some View {
        let totalSize = displaySize + padding * 2
        let meta = MascotSprites.meta(skin: skin)
        let items = accessories.placedItems(state: selectedState, frame: frameIdx,
                                             meta: meta, size: displaySize)

        return ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor)

            if let img = MascotSprites.frame(selectedState, frameIdx, skin: skin) {
                // Cùng view với cửa sổ pet (MascotFigure), có badge mẫu để chỉnh anchor.
                let raw = meta?.badgeAnchor(state: selectedState.rawValue, frame: frameIdx) ?? (0.574, 0.18)
                MascotFigure(image: img, items: items, size: displaySize, flipped: flipped,
                             badgeCount: previewCount, badgeColor: Color(red: 0.851, green: 0.467, blue: 0.337),
                             badgeAnchor: NormPoint(CGFloat(raw.0), CGFloat(raw.1)),
                             plate: PlateOverlay.make(meta: meta, skin: skin, state: selectedState.rawValue,
                                                      frame: frameIdx, count: previewCount, visible: true,
                                                      reserved: accessories.activeAccessories["hand"] == nil ? nil
                                                          : store.slotPoint("hand", state: selectedState, frame: frameIdx, meta: meta),
                                                      statuses: (0..<previewCount).map { previewStates[$0 % previewStates.count] }),
                             blinkOn: frameIdx % 2 == 0)
                    .position(x: padding + displaySize / 2, y: padding + displaySize / 2)
            }

            if showDebug {
                debugOverlay(meta: meta)
            }
        }
        .coordinateSpace(name: "mascot")
        .frame(width: totalSize, height: totalSize)
        .background(Color.gray.opacity(0.12))
        .cornerRadius(8)
        .padding(.horizontal)
    }

    // MARK: - Debug overlay

    @ViewBuilder
    func debugOverlay(meta: SpriteSheetMeta?) -> some View {
        // Sprite frame border
        Rectangle()
            .stroke(Color.blue.opacity(0.4), lineWidth: 1)
            .frame(width: displaySize, height: displaySize)
            .position(x: padding + displaySize / 2, y: padding + displaySize / 2)

        // Skin bạch tuộc: khung bảng tên (tím) + 8 đầu xúc tu (đỏ, số = thứ tự hiện giấy)
        if let meta, let plate = meta.plate(state: selectedState.rawValue, frame: frameIdx) {
            let r = geo.plateRect(plate)
            Rectangle()
                .stroke(Color.purple, lineWidth: 1)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
            let tips = meta.paperAnchors(state: selectedState.rawValue, frame: frameIdx)
            ForEach(Array(tips.enumerated()), id: \.offset) { i, t in
                let v = geo.toView(NormPoint(CGFloat(t.0), CGFloat(t.1)))
                Text("\(i)")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.red)
                    .position(x: v.x, y: v.y)
            }
        }

        // Slot handles
        let slotNames = ["head", "hand", "body"]
        ForEach(slotNames, id: \.self) { slot in
            let pt = store.slotPoint(slot, state: selectedState, frame: frameIdx, meta: meta)
            let vp = geo.toView(pt)
            let isSelected = selectedSlot == slot
            let hasStateOverride = store.slots[slot]?[selectedState.rawValue] != nil
            let color: Color = hasStateOverride ? .orange : .green

            // Handle
            ZStack {
                Circle().fill(color.opacity(0.2)).frame(width: 24, height: 24)
                Path { p in
                    p.move(to: CGPoint(x: -8, y: 0)); p.addLine(to: CGPoint(x: 8, y: 0))
                    p.move(to: CGPoint(x: 0, y: -8)); p.addLine(to: CGPoint(x: 0, y: 8))
                }
                .stroke(color, lineWidth: isSelected ? 2.5 : 1.5)
                .frame(width: 16, height: 16)
            }
            .contentShape(Rectangle())
            .position(x: vp.x, y: vp.y)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("mascot"))
                    .onChanged { g in
                        selectedSlot = slot
                        // Auto-pause + về frame 0 khi kéo — tránh lệch do độ lệch frame
                        if !paused { paused = true }
                        if frameIdx != 0 { frameIdx = 0 }
                        let n = geo.toNorm(g.location)
                        let clamped = NormPoint(max(-0.2, min(1.2, n.x)), max(-0.2, min(1.2, n.y)))
                        store.setSlotLive(slot, point: clamped, scope: applyScope, state: selectedState)
                    }
                    .onEnded { _ in store.commit() }
            )

            // Label with coords
            Text("\(slot) \(String(format: "%.2f,%.2f", pt.x, pt.y))")
                .font(.system(size: 9, weight: isSelected ? .bold : .regular))
                .foregroundColor(color)
                .position(x: vp.x + 20, y: vp.y)
        }

        // Item pivot dots + frames
        let registry = ItemRegistry.shared
        ForEach(Array(accessories.activeAccessories.keys), id: \.self) { slot in
            if let itemName = accessories.activeAccessories[slot],
               let def = store.items[itemName],
               let img = registry.image(for: itemName, def: def) {
                let slotPt = store.slotPoint(def.slot, state: selectedState, frame: frameIdx,
                                              meta: MascotSprites.meta(skin: skin))
                let w = def.scale * displaySize
                let h = w * (img.size.height / max(img.size.width, 1))
                let sv = geo.toView(slotPt)
                let cx = sv.x + (0.5 - def.pivot.x) * w
                let cy = sv.y + (0.5 - def.pivot.y) * h

                Rectangle()
                    .stroke(Color.orange.opacity(0.7), lineWidth: 1)
                    .frame(width: w, height: h)
                    .position(x: cx, y: cy)

                Circle().fill(Color.red).frame(width: 7, height: 7)
                    .position(x: sv.x, y: sv.y)
            }
        }
    }

    // MARK: - Legend

    var legend: some View {
        HStack(spacing: 16) {
            Label("Slot (kéo được)", systemImage: "plus").foregroundColor(.green)
            Label("Pivot", systemImage: "circle.fill").foregroundColor(.red)
            Label("Sprite", systemImage: "square").foregroundColor(.blue)
            Label("Item", systemImage: "square.dashed").foregroundColor(.orange)
            Label("State override", systemImage: "plus").foregroundColor(.orange)
        }
        .font(.caption)
        .padding(.horizontal)
    }

    // MARK: - Action buttons

    var actionButtons: some View {
        HStack {
            Button("⌘Z Undo") { store.undo() }
                .keyboardShortcut("z", modifiers: .command)
            Button("Export to project") {
                let root = "/Users/I762313/projects/personal/cotlet"
                store.exportToProject(projectRoot: root)
            }
            Button("Reset to bundle") {
                store.resetToBundle()
            }
            .foregroundColor(.red)
        }
        .padding(.horizontal)
    }

    // MARK: - Item panel

    var itemPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Item").font(.headline)

            if let slot = selectedSlot,
               let itemName = accessories.activeAccessories[slot],
               var def = store.items[itemName] {
                Text("Slot: \(slot)").font(.caption).foregroundColor(.secondary)
                Text("Item: \(itemName)").font(.caption2)

                Divider()

                // Scale
                HStack {
                    Text("Scale").frame(width: 55, alignment: .trailing)
                    Slider(value: Binding(
                        get: { store.items[itemName]?.scale ?? 0.3 },
                        set: { v in updateItem(itemName) { d in d = ItemDef(file: d.file, slot: d.slot, pivot: d.pivot, scale: v, layer: d.layer, rotation: d.rotation) } }
                    ), in: 0.05...1.0, step: 0.01)
                    Text(String(format: "%.2f", store.items[itemName]?.scale ?? 0))
                        .frame(width: 36)
                }

                // Rotation
                HStack {
                    Text("Rotation").frame(width: 55, alignment: .trailing)
                    Slider(value: Binding(
                        get: { store.items[itemName]?.rotation ?? 0 },
                        set: { v in updateItem(itemName) { $0 = ItemDef(file: $0.file, slot: $0.slot, pivot: $0.pivot, scale: $0.scale, layer: $0.layer, rotation: v) } }
                    ), in: -45...45, step: 1)
                    Text(String(format: "%.0f°", store.items[itemName]?.rotation ?? 0))
                        .frame(width: 36)
                }

                // Pivot x
                HStack {
                    Text("Pivot X").frame(width: 55, alignment: .trailing)
                    Slider(value: Binding(
                        get: { store.items[itemName]?.pivot.x ?? 0.5 },
                        set: { v in updateItem(itemName) { d in d = ItemDef(file: d.file, slot: d.slot, pivot: NormPoint(v, d.pivot.y), scale: d.scale, layer: d.layer, rotation: d.rotation) } }
                    ), in: 0...1, step: 0.01)
                    Text(String(format: "%.2f", store.items[itemName]?.pivot.x ?? 0.5))
                        .frame(width: 36)
                }

                // Pivot y
                HStack {
                    Text("Pivot Y").frame(width: 55, alignment: .trailing)
                    Slider(value: Binding(
                        get: { store.items[itemName]?.pivot.y ?? 0.5 },
                        set: { v in updateItem(itemName) { d in d = ItemDef(file: d.file, slot: d.slot, pivot: NormPoint(d.pivot.x, v), scale: d.scale, layer: d.layer, rotation: d.rotation) } }
                    ), in: 0...1, step: 0.01)
                    Text(String(format: "%.2f", store.items[itemName]?.pivot.y ?? 0.5))
                        .frame(width: 36)
                }

            } else {
                Text("Kéo một slot để chọn,\nhoặc bật item từ DEBUG menu")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
    }

    // MARK: - Helpers

    private func updateItem(_ name: String, modify: (inout ItemDef) -> Void) {
        guard var def = store.items[name] else { return }
        modify(&def)
        store.setItemDef(name, def: def)
        store.commit()
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        guard let slot = selectedSlot else { return }
        let meta = MascotSprites.meta(skin: skin)
        var pt = store.slotPoint(slot, state: selectedState, frame: 0, meta: nil)
        pt = NormPoint(pt.x + dx, pt.y + dy)
        store.setSlotLive(slot, point: pt, scope: applyScope, state: selectedState)
        store.commit()
    }

    private func selectNextSlot() {
        let slots = ["head", "hand", "body"]
        if let cur = selectedSlot, let idx = slots.firstIndex(of: cur) {
            selectedSlot = slots[(idx + 1) % slots.count]
        } else {
            selectedSlot = slots[0]
        }
    }
}
