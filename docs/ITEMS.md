# ITEMS: Vẽ phụ kiện (item) lên sprite bằng SwiftUI

> Tài liệu cho Claude Code (CLI). Đã thử 2 lần chưa được, nên lần này **làm đúng theo cấu trúc và code mẫu dưới đây**, không tự nghĩ cách khác. Đọc hết mục 1 (các lỗi hay gặp) trước khi viết code.

## 1. Các lỗi hay gặp (kiểm tra code hiện tại có dính lỗi nào không)

1. **Đặt góc trên trái của item vào slot.** Sai. Mỗi item phải có **pivot**, tức là điểm "cầm nắm" trong ảnh item (ví dụ quai ly cà phê, đáy mũ). Pivot của item trùng với điểm slot.
2. **Trộn nhiều hệ toạ độ**: pixel của sheet 256×256, pt của SwiftUI, pixel Retina. Quy tắc: **mọi toạ độ lưu ở dạng chuẩn hoá 0–1 trong một ô**, chỉ đổi ra pt ở **một chỗ duy nhất** lúc vẽ.
3. **Trộn `.offset` và `.position`.** `.offset` dời từ vị trí hiện tại, `.position` đặt **tâm** view tại một điểm trong toạ độ của view cha. Chỉ dùng `.position`, trong một `ZStack` có `frame` cố định.
4. **Kích thước item lấy theo kích thước file ảnh.** Sai, vì item gen riêng (ô 128) có mật độ pixel khác sprite (ô 256). Kích thước item = `scale × chiều rộng sprite`, với `scale` khai báo trong json.
5. **Item và sprite chạy hai timer khác nhau** → item trễ một nhịp so với nhân vật. Phải dùng **chung một frame index**.
6. **Chỉ lật sprite khi đi sang trái, quên lật item.** Lật **cả nhóm** (sprite + item) bằng một `scaleEffect` duy nhất.
7. **`.resizable()` mà không có `frame` cố định** → ảnh bị kéo giãn sai tỷ lệ. Mọi layer phải có `frame(width:height:)` rõ ràng.
8. **Quên lớp nằm sau thân** (áo choàng, khăn quàng phía sau): item `back` vẽ **trước** sprite, item `front` vẽ **sau** sprite.
9. **Quên tắt nội suy**: thiếu `.interpolation(.none)` làm pixel bị mờ, nhìn như item bị lệch.

## 2. Dữ liệu

### 2.1 Item (`Resources/Accessories/items.json`)
```json
{
  "coffee":   { "file": "coffee.png",   "slot": "hand", "pivot": [0.35, 0.80], "scale": 0.30, "layer": "front" },
  "nightcap": { "file": "nightcap.png", "slot": "head", "pivot": [0.50, 0.90], "scale": 0.38, "layer": "front" },
  "tie":      { "file": "tie.png",      "slot": "body", "pivot": [0.50, 0.10], "scale": 0.16, "layer": "front" },
  "paper":    { "file": "paper.png",    "slot": "hand", "pivot": [0.30, 0.70], "scale": 0.26, "layer": "front" },
  "cape":     { "file": "cape.png",     "slot": "body", "pivot": [0.50, 0.05], "scale": 0.70, "layer": "back" }
}
```
- `pivot`: điểm cầm nắm trong ảnh item, chuẩn hoá 0–1, gốc trên trái.
- `scale`: chiều rộng item / chiều rộng ô sprite.
- Ảnh item cần được **trim** sát nhân vật (bỏ viền trong suốt thừa) bằng `tools/prepare_sprites` trước khi đo pivot, giống cách làm với sprite.

### 2.2 Slot (trong `<skin>_sheet.json`)
```json
"slots": {
  "head": { "default": [0.72, 0.14] },
  "hand": { "default": [0.20, 0.80], "walk": [0.24, 0.78], "celebrate": [0.18, 0.55] },
  "body": { "default": [0.50, 0.70] }
}
```
- Mỗi slot khai báo **một điểm cho mỗi state** (không có thì dùng `default`), đo ở **frame 0** của state đó.
- **Không** khai báo từng frame bằng tay. Chuyển động nhún nhảy giữa các frame lấy từ **độ lệch của anchor ăng-ten** (đã dò tự động ở SPRITES.md mục 5b):
  `slot(frame i) = slot(state) + (badgeAnchor(state, i) − badgeAnchor(state, 0))`
  Nhờ vậy item nhún theo nhân vật mà không phải đo 28+ điểm bằng tay.

## 3. Code mẫu (làm đúng cấu trúc này)

```swift
import SwiftUI

struct NormPoint: Codable { var x: CGFloat; var y: CGFloat }   // 0–1, gốc trên trái

struct ItemDef: Codable {
    let file: String
    let slot: String
    let pivot: NormPoint
    let scale: CGFloat
    let layer: Layer
    enum Layer: String, Codable { case back, front }
}

struct PlacedItem: Identifiable {
    let id: String
    let image: CGImage
    let def: ItemDef
    let slotPoint: NormPoint        // đã cộng độ lệch theo frame
    let aspect: CGFloat             // chiều cao / chiều rộng ảnh item
}

/// Một view duy nhất vẽ: item phía sau → sprite → item phía trước.
/// Badge KHÔNG nằm ở đây (xem mục 4), vì badge có chữ số, không được lật.
struct MascotBody: View {
    let frame: CGImage              // frame hiện tại của sprite, đã crop
    let items: [PlacedItem]
    let size: CGFloat               // kích thước hiển thị của ô sprite (pt), ví dụ 96

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(items.filter { $0.def.layer == .back }) { item in itemView(item) }

            Image(decorative: frame, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: size, height: size)
                .position(x: size / 2, y: size / 2)

            ForEach(items.filter { $0.def.layer == .front }) { item in itemView(item) }
        }
        .frame(width: size, height: size)   // hệ toạ độ: (0,0) = góc trên trái của ô
    }

    private func itemView(_ item: PlacedItem) -> some View {
        let w = item.def.scale * size
        let h = w * item.aspect
        // điểm slot trong pt
        let sx = item.slotPoint.x * size
        let sy = item.slotPoint.y * size
        // tâm item sao cho PIVOT của item trùng điểm slot
        let cx = sx + (0.5 - item.def.pivot.x) * w
        let cy = sy + (0.5 - item.def.pivot.y) * h
        return Image(decorative: item.image, scale: 1)
            .interpolation(.none)
            .resizable()
            .frame(width: w, height: h)
            .position(x: snap(cx), y: snap(cy))
    }

    /// Làm tròn theo lưới pixel của sprite để item không lệch nửa pixel.
    private func snap(_ v: CGFloat) -> CGFloat {
        let pixel = size / 64            // 64 = số "pixel art" theo chiều ngang của nhân vật; chỉnh cho đúng sheet
        return (v / pixel).rounded() * pixel
    }
}

/// Lớp ngoài: lật cả nhóm, đặt badge, chừa đệm cho badge và item nhô ra.
struct MascotView: View {
    let frame: CGImage
    let items: [PlacedItem]
    let badgeAnchor: NormPoint      // anchor ăng-ten của frame hiện tại
    let badgeCount: Int
    let badgeColor: Color
    let facingLeft: Bool
    let size: CGFloat
    let padding: CGFloat            // ví dụ size * 0.25

    var body: some View {
        ZStack(alignment: .topLeading) {
            MascotBody(frame: frame, items: items, size: size)
                .scaleEffect(x: facingLeft ? -1 : 1, y: 1, anchor: .center)   // lật cả sprite + item
                .position(x: padding + size / 2, y: padding + size / 2)

            if badgeCount > 0 {
                let ax = facingLeft ? 1 - badgeAnchor.x : badgeAnchor.x      // badge tự tính lại khi lật
                BadgeView(count: badgeCount, color: badgeColor, diameter: size * 0.3)
                    .position(x: padding + ax * size, y: padding + badgeAnchor.y * size)
            }
        }
        .frame(width: size + padding * 2, height: size + padding * 2)
    }
}
```

Lưu ý:
- `frame`, `items`, `badgeAnchor` đều được tính từ **cùng một frame index** ở một chỗ (ví dụ `MascotViewModel` nhận tick từ một `TimelineView` duy nhất), rồi truyền xuống.
- `NSPanel` chứa `MascotView` có kích thước `size + padding*2`. Khi pet đi dạo chỉ di chuyển panel.
- Con số `64` trong `snap` phải khớp với độ phân giải pixel art thật của nhân vật (đếm số "ô pixel" theo chiều ngang của một frame, hoặc tính bằng `cell / độ dày một pixel art`). Nếu chưa chắc, tạm tắt `snap` để kiểm tra vị trí đúng trước, rồi mới bật.

## 4. Thứ tự làm

1. Tạo một **item test** bằng code: ảnh 16×16 có **một chấm đỏ đúng tại pivot**. Đặt vào slot `hand`. Trong Gallery vẽ thêm dấu thập xanh tại điểm slot. Chấm đỏ phải nằm **đúng trên** dấu thập xanh ở cả 3 kích thước và khi lật ngang. Chưa đúng thì **không làm tiếp**.
2. Thay item test bằng ảnh item thật, chỉnh `pivot` và `scale` trong json cho vừa mắt.
3. Chỉnh toạ độ slot theo từng state trong Gallery: kéo thả item, thả ra thì ghi `slots.<slot>.<state>` vào json.
4. Bật cộng độ lệch theo frame (mục 2.2), kiểm tra item nhún theo nhân vật.
5. Nối với BehaviorEngine (BEHAVIORS.md mục 6: chọn item cho từng slot theo thứ tự ưu tiên).

## 5. Gallery cần có thêm

- Dấu thập xanh tại mọi slot của frame hiện tại; chấm đỏ tại pivot của item; khung viền mảnh quanh item.
- Chọn item cho từng slot, chọn state, nút tạm dừng animation và bước từng frame.
- Toggle lật ngang, đổi kích thước 64 / 96 / 128.

## 6. Tiêu chí xong

- [ ] Item test: chấm đỏ trùng dấu thập xanh ở mọi state, mọi kích thước, cả khi lật.
- [ ] Item thật không rung, không trễ nhịp so với nhân vật.
- [ ] Áo choàng (layer `back`) nằm sau thân, ly cà phê (layer `front`) nằm trước.
- [ ] Badge vẫn đúng vị trí và số không bị lật ngược khi pet quay sang trái.
