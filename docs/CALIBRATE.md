# CALIBRATE: Kéo thả để chỉnh slot và item trong Sprite Gallery

> Tài liệu cho Claude Code (CLI). Phần tính toạ độ (pivot trùng slot) **đã đúng, không sửa lại**. Việc của tài liệu này là làm công cụ để người dùng tự kéo slot và chỉnh item bằng mắt, rồi lưu vào json.
> Làm theo thứ tự mục 1 → 7. Xong mục 3 thì dừng cho người dùng thử kéo.

## 1. Điều kiện tiên quyết: Gallery và pet dùng chung MỘT view

- Tìm trong code: Gallery và cửa sổ pet ngoài desktop có đang dùng **cùng một** `MascotView` không. Nếu có hai đoạn code vẽ riêng → gộp lại, cả hai cùng gọi `MascotView`, cùng nhận dữ liệu từ `MascotViewModel`.
- Cấu hình (slot, item) đọc từ **một** `SpriteConfigStore` dạng `ObservableObject` / `@Observable`. Gallery sửa store → pet ngoài desktop đổi theo ngay, không cần restart.

## 2. Đổi toạ độ: một hàm duy nhất, có test

Tạo file `MascotGeometry.swift`. **Mọi chỗ** cần đổi toạ độ (vẽ item, vẽ debug, kéo thả) đều gọi hai hàm này, không tự viết lại công thức ở chỗ khác:

```swift
struct MascotGeometry {
    let size: CGFloat        // kích thước ô sprite (pt)
    let padding: CGFloat     // đệm quanh ô trong MascotView
    let flipped: Bool

    /// 0–1 trong ô (gốc trên trái) → pt trong không gian của MascotView
    func toView(_ p: NormPoint) -> CGPoint {
        let x = flipped ? 1 - p.x : p.x
        return CGPoint(x: padding + x * size, y: padding + p.y * size)
    }

    /// pt trong không gian của MascotView → 0–1 trong ô
    func toNorm(_ v: CGPoint) -> NormPoint {
        var x = (v.x - padding) / size
        let y = (v.y - padding) / size
        if flipped { x = 1 - x }
        return NormPoint(x: x, y: y)
    }
}
```

Unit test bắt buộc: với `size` 64 / 96 / 128 và `flipped` true / false, `toNorm(toView(p))` phải bằng `p` (sai số < 0.001).

## 3. Kéo slot trong Gallery

### 3.1 Cấu trúc view
```swift
ZStack(alignment: .topLeading) {
    MascotView(...)                       // đúng view mà pet dùng
    if debug {
        DebugOverlay(geometry: geo, ...)  // cùng frame: size + padding*2
    }
}
.coordinateSpace(name: "mascot")
.frame(width: geo.size + geo.padding * 2, height: geo.size + geo.padding * 2)
```
`DebugOverlay` và `MascotView` phải có **cùng kích thước và cùng gốc toạ độ**. Đây là chỗ hay sai nhất: nếu overlay nằm lệch đi vài pt so với MascotView thì kéo sẽ bị lệch.

### 3.2 Tay nắm (handle) cho mỗi slot
```swift
ForEach(slotNames, id: \.self) { name in
    let p = store.slotPoint(name, state: state, frame: frame)   // đã gồm độ lệch theo frame
    SlotHandle(name: name, selected: selectedSlot == name, label: String(format: "%.2f, %.2f", p.x, p.y))
        .frame(width: 24, height: 24)                           // vùng bấm 24pt dù dấu thập nhỏ
        .contentShape(Rectangle())
        .position(geo.toView(p))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("mascot"))
                .onChanged { g in
                    selectedSlot = name
                    let n = geo.toNorm(g.location)
                    store.setSlotLive(name, point: n.clamped(-0.2...1.2), scope: applyScope, state: state)
                }
                .onEnded { _ in store.commit() }                // ghi file khi thả chuột
        )
}
```
- `g.location` là vị trí ngón tay/chuột, dùng **trực tiếp** làm vị trí mới của slot (không cộng `translation` vào giá trị cũ, vì cách đó dễ cộng dồn sai).
- Slot lưu ở state hiện tại là điểm **ở frame 0**. Nếu đang xem frame khác, trước khi lưu phải **trừ đi độ lệch theo frame** (độ lệch ăng-ten, ITEMS.md mục 2.2), để lần sau cộng lại vẫn ra đúng.
- Trong lúc kéo, item gắn vào slot đó phải đi theo ngay (vì store thay đổi, MascotView vẽ lại).
- Cạnh dấu thập hiện toạ độ `x, y` (2 chữ số thập phân), hiện luôn trong lúc kéo.

### 3.3 Phạm vi áp dụng
Picker **"Áp dụng cho"**: `State hiện tại` | `Tất cả state`.
- `State hiện tại` → ghi vào `slots.<slot>.<state>`.
- `Tất cả state` → ghi vào `slots.<slot>.default` **và xoá** mọi giá trị riêng `slots.<slot>.<state>` (hỏi xác nhận trước khi xoá, vì có thể mất phần đã chỉnh riêng).
- Slot đang dùng giá trị riêng của state thì vẽ dấu thập **màu khác** (ví dụ cam) để người dùng biết.

## 4. Chỉnh tinh bằng bàn phím

- Gallery `.focusable()`, dùng `.onKeyPress` (macOS 14+) cho phím mũi tên:
  - mũi tên: dịch slot đang chọn 0.01
  - Shift + mũi tên: dịch 0.05
  - Tab: chọn slot tiếp theo
- Mỗi lần nhấn phím đều gọi `commit()`.
- **Undo / Redo** (⌘Z / ⇧⌘Z): giữ lịch sử thay đổi trong store, tối đa 50 bước.

## 5. Chỉnh item

Panel bên phải Gallery, hiện item đang gắn vào slot đang chọn:
- **Item**: picker chọn item cho slot (hoặc "Không có").
- **Scale**: slider 0.05–1.0 (bước 0.01) + ô số.
- **Rotation**: slider −45…45 độ (bước 1) + ô số.
- **Pivot**: kéo chấm đỏ **bên trong khung cam của item** để đổi pivot. Đổi toạ độ chuột sang 0–1 trong ảnh item (tính cả rotation: xoay ngược điểm chuột quanh pivot cũ trước khi chia cho kích thước item). Khi đổi pivot, item phải dịch để pivot mới nằm trên slot.
- Mọi thay đổi ghi vào `items.json` khi thả chuột / rời ô nhập.

## 6. Lưu file đúng chỗ

Ảnh và json trong app bundle là **chỉ đọc** sau khi build. Vì vậy:
- Khi chạy, đọc json theo thứ tự: `~/Library/Application Support/DeskBuddy/Sprites/<file>.json` (bản người dùng đã chỉnh), không có thì đọc bản trong bundle.
- `commit()` ghi vào `~/Library/Application Support/DeskBuddy/Sprites/`, ghi **atomic** (ghi file tạm rồi đổi tên), giữ nguyên mọi key khác trong json, format đẹp (`.prettyPrinted`, `.sortedKeys`).
- Nút **"Export to project"** trong Gallery: copy các json đã chỉnh vào thư mục source `Resources/Sprites/` và `Resources/Accessories/` của project (đường dẫn project cấu hình trong Settings > Developer), để lần build sau dùng luôn giá trị mới và commit được vào git.
- Nút **"Reset to bundle"**: xoá bản đã chỉnh, quay về bản trong bundle (hỏi xác nhận).

## 7. Cập nhật giá trị mặc định ngay bây giờ

Ghi các giá trị này vào `crab_sheet.json` (key `default`) trước khi người dùng bắt đầu kéo:

| slot | x | y |
|---|---|---|
| head | 0.17 | 0.32 |
| hand | 0.31 | 0.80 |
| body | 0.58 | 0.87 |

Thêm `rotation` vào `items.json`: `beanie` −15, `sleep_cap` −20, `crown` −15, `scroll` −25, các item còn lại 0. Code vẽ item xoay quanh pivot:
```swift
.rotationEffect(.degrees(def.rotation ?? 0), anchor: UnitPoint(x: def.pivot.x, y: def.pivot.y))
```
(đặt sau `.frame(...)`, trước `.position(...)`).

## 8. Tiêu chí xong

- [ ] Test `MascotGeometry` pass.
- [ ] Kéo dấu thập: item đi theo đúng con trỏ, không trôi, không nhảy, ở cả 64 / 96 / 128 và khi bật Flip.
- [ ] Đang xem frame 2, kéo slot rồi chuyển về frame 0: slot vẫn đúng chỗ (đã trừ độ lệch theo frame).
- [ ] Phím mũi tên, Shift, Tab, ⌘Z hoạt động.
- [ ] Đổi scale / rotation / pivot thấy kết quả ngay.
- [ ] Thoát app mở lại: giá trị đã chỉnh vẫn còn.
- [ ] Pet ngoài desktop giống hệt Gallery.
- [ ] "Export to project" ghi đúng file vào source.
