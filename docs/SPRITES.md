# SPRITES: Đưa nhân vật pixel vào Desk Buddy

> Tài liệu cho Claude Code (CLI). Làm theo thứ tự, xong thì dừng lại cho người dùng xem bằng Sprite Gallery (bước 6).

## 1. Asset đầu vào

- File sprite sheet: `crab_sheet.png` (người dùng sẽ đưa đường dẫn). Có thể có thêm `cat_sheet.png`, dùng làm skin thứ hai.
- Bố cục: **7 hàng × 4 cột**, mỗi ô vuông bằng nhau (thường 256×256, cả sheet khoảng 1024×1792).
- Mỗi hàng là một trạng thái, 4 cột là 4 frame animation:

| Hàng | State | Ghi chú |
|---|---|---|
| 0 | `idle` | |
| 1 | `working` | |
| 2 | `attention` | |
| 3 | `done` | |
| 4 | `error` | |
| 5 | `sleeping` | |
| 6 | `talking` | |

## 2. Kiểm tra và làm sạch sheet (ảnh từ ChatGPT thường không chuẩn)

Viết một script nhỏ (Swift script dùng CoreGraphics/ImageIO, hoặc Python nếu máy có sẵn Pillow) `tools/prepare_sprites`:
1. **Kiểm tra alpha.** Nếu nền không trong suốt (trắng hoặc gần trắng), xoá nền bằng flood-fill từ 4 góc mỗi ô với ngưỡng màu, không xoá màu kem bên trong nhân vật (chỉ xoá vùng nền nối liền với góc).
2. **Kiểm tra lưới.** Tự dò bounding box của nhân vật trong từng ô. Nếu nhân vật bị lệch tâm hoặc lẹm sang ô bên cạnh, in cảnh báo kèm số hàng/cột.
3. **Căn đều.** Căn mỗi frame về cùng một **điểm neo đáy** (chân nhân vật chạm cùng một baseline) để khi chuyển frame nhân vật không bị giật lên xuống.
4. Xuất ra `Resources/Sprites/<skin>_sheet.png` đã làm sạch, kèm file `<skin>_sheet.json`:
   ```json
   { "cell": 256, "rows": 7, "cols": 4,
     "anchor": { "x": 0.5, "y": 0.92 },
     "badgeAnchor": { "x": 0.5, "y": 0.09 } }
   ```
   `badgeAnchor` = vị trí đầu ăng-ten (tâm bóng đèn), toạ độ chuẩn hoá 0–1 trong một ô. Script tự dò được thì tốt (tìm cụm pixel tròn cao nhất trong hàng `idle`), không thì để giá trị tạm, người dùng chỉnh ở bước 6.

Không cắt thành 28 file riêng. Giữ nguyên một sheet, lúc chạy thì crop bằng `CGImage.cropping(to:)` và cache lại.

## 3. SpriteView (SwiftUI)

```swift
enum MascotState: Int, CaseIterable { case idle, working, attention, done, error, sleeping, talking }
```

- `SpriteView(skin:, state:, size:)`: dùng `TimelineView(.animation)` hoặc `Timer` để đổi frame.
- Vẽ bằng `Image(cgImage).interpolation(.none)` để **giữ pixel sắc nét** (không bị mờ khi phóng to/thu nhỏ). Kích thước hiển thị mặc định 96pt, setting cho chọn 64 / 96 / 128.
- Tốc độ và kiểu lặp cho từng state:

| State | FPS | Kiểu lặp |
|---|---|---|
| `idle` | 4 | Lặp, sau mỗi vòng nghỉ ngẫu nhiên 2–5 giây ở frame 0 (cho tự nhiên, không nhấp nháy liên tục) |
| `working` | 8 | Lặp liên tục |
| `attention` | 6 | Lặp liên tục cho tới khi người dùng xử lý |
| `done` | 8 | Chạy 2 vòng rồi tự về `idle` sau 3 giây |
| `error` | 8 | Chạy 2 giây rồi giữ frame cuối |
| `sleeping` | 2 | Lặp chậm |
| `talking` | 6 | Lặp trong lúc main session đang stream câu trả lời |

- Chuyển state: đổi ngay ở frame 0 của state mới (không cần crossfade, pixel art chuyển cứng là đẹp).

## 4. Chọn state từ dữ liệu app

Ưu tiên từ cao xuống thấp, lấy cái đầu tiên đúng:
1. Có session hoặc main session bị lỗi → `error`
2. Có session `waitingForUser`, hoặc main session đang chờ duyệt quyền → `attention`
3. Main session đang stream câu trả lời → `talking`
4. Có session `working` → `working`
5. Có session vừa chuyển `done` trong 5 giây gần nhất → `done`
6. Bật Do Not Disturb, hoặc không có hoạt động nào hơn 30 phút → `sleeping`
7. Còn lại → `idle`

## 5. Badge số session (lớp riêng, vẽ đè lên sprite)

Badge **không nằm trong ảnh**. SwiftUI vẽ đè lên sprite tại `badgeAnchor`:
- Hình tròn, đường kính khoảng 30% chiều rộng sprite, viền 2pt màu charcoal `#1F1E1D`, số màu trắng, font bitmap/pixel (hoặc SF Mono Bold nếu chưa có font pixel; nếu có font pixel thì bundle vào app, không tải từ mạng).
- Số = số session đang mở (không tính main session). Lớn hơn 9 thì hiện `9+`.
- Màu:
  - **Cam** `#D97757`: có ít nhất một session `working` hoặc `waitingForUser`.
  - **Xanh** `#6FB37A`: có session mở nhưng tất cả đã `done` hoặc `idle`.
  - **Ẩn** khi 0 session.
- Khi số thay đổi: badge nảy nhẹ (scale 1.0 → 1.2 → 1.0 trong 0.25 giây).
- Badge bám theo `badgeAnchor` của **từng frame** nếu nhân vật có nhún nhảy. Nếu sheet đã căn đều ở bước 2 thì dùng một anchor chung là đủ.

## 5b. Gắn badge chính xác vào ăng-ten (bắt buộc làm đúng cách này)

Không được hardcode vị trí badge bằng pt trong cửa sổ. Làm theo cách sau:

### Dò anchor tự động cho TỪNG frame
- Trong `tools/prepare_sprites`, **sau khi đã làm sạch và căn frame** (đo trên đúng ảnh cuối cùng mà app dùng, không đo trên ảnh gốc):
  1. Ở hàng `idle` frame 0: tìm pixel không trong suốt **cao nhất** của nhân vật. Với con cua đó là đầu ăng-ten. Lấy cụm pixel nối liền quanh điểm đó (flood-fill theo alpha, giới hạn khoảng 12% chiều rộng ô) → tâm cụm = tâm bóng đèn. Lưu `refX`.
  2. Với mọi frame khác: chỉ tìm trong **cột hẹp quanh `refX`** (± 10% chiều rộng ô), để không nhầm sang các vạch sóng, dấu "!" hay chữ "z" bay phía trên.
  3. Ghi anchor từng frame vào json, toạ độ **chuẩn hoá 0–1 trong ô, gốc ở góc trên trái**:
     ```json
     "badgeAnchors": { "idle": [[0.62,0.08],[0.62,0.09],[0.62,0.08],[0.62,0.07]], "working": [...], ... }
     ```
  4. Frame nào không dò được (ví dụ `sleeping` khi cua chui vào vỏ, ăng-ten bị che) → dùng anchor của frame gần nhất cùng state, và in cảnh báo.
- Sprite Gallery vẽ một **dấu thập đỏ** tại anchor của từng frame để kiểm tra bằng mắt. Kéo badge vẫn được, nhưng chỉ để sửa frame bị dò sai (ghi đè đúng frame đó).

### Vẽ badge cùng hệ toạ độ với sprite
- Sprite và badge nằm trong **cùng một view** (`ZStack`/`overlay` của `SpriteView`), cùng nhận **một frame index** từ cùng một timeline. Không dùng hai timer riêng.
- Vị trí badge = `anchor × kích thước ô thực tế đang vẽ` + `gốc toạ độ của ô`. Nếu sprite vẽ bằng `.aspectRatio(.fit)` trong khung lớn hơn, phải cộng thêm phần lề do fit tạo ra. Tốt nhất: cho `SpriteView` có kích thước **đúng bằng ô** (không fit, không lề) để gốc toạ độ luôn là (0,0).
- **Làm tròn** vị trí theo lưới pixel của sprite (`round(x / pixelSize) * pixelSize`, với `pixelSize = kích thước hiển thị / kích thước ô gốc × kích thước pixel art`) để badge không rung lệch nửa pixel so với ăng-ten.
- **Lật ngang** khi đi sang trái: `x = 1 - x`.
- Kích thước badge tính theo **% kích thước sprite**, không dùng pt cố định, để đổi 64/96/128 vẫn đúng.
- Badge thường nhô lên trên ô: cửa sổ `NSPanel` phải chừa **khoảng đệm phía trên và hai bên** (ví dụ thêm 20% kích thước sprite), sprite đặt cố định ở đáy panel. Không được để badge bị cắt khi nằm sát mép panel.
- Khi pet di chuyển (BEHAVIORS.md mục 3), chỉ di chuyển **cả panel**. Không di chuyển sprite hay badge bên trong panel, nhờ vậy badge không bao giờ lệch khỏi ăng-ten.

### Kiểm tra
- Unit test: với một sheet giả lập (ảnh vẽ sẵn có chấm ở vị trí biết trước), script phải trả đúng anchor ±1 pixel.
- Trong Gallery: cả 7 state × 3 kích thước × lật/không lật, badge đều nằm trên dấu thập đỏ.

## 6. Sprite Gallery (công cụ debug)

Thêm một cửa sổ debug (menu bar → Debug → Sprite Gallery):
- Hiện cả 7 state đang chạy animation cạnh nhau, ở 3 kích thước 64 / 96 / 128.
- Ô nhập số session (0–12) và chọn màu badge để xem trước.
- **Kéo thả badge** để chỉnh vị trí, thả ra thì ghi `badgeAnchor` mới vào `<skin>_sheet.json`.
- Dropdown đổi skin (crab / cat).

## 7. Skin

- Setting chọn skin: `crab` (mặc định), `cat`, `octopus` (số session vẽ trên bảng tên + giấy trên xúc tu, xem `OCTOPUS.md`).
- Thêm skin mới chỉ cần thả `<skin>_sheet.png` + `.json` vào `Resources/Sprites/`, không phải sửa code.

## 8. Tiêu chí xong

- [ ] 7 state chạy đúng FPS, pixel sắc nét ở mọi kích thước.
- [ ] Nhân vật không bị giật lên xuống khi đổi frame.
- [ ] Badge đúng số, đúng màu, nằm đúng đầu ăng-ten ở cả 3 kích thước.
- [ ] State đổi đúng theo dữ liệu thật (thử: mở 2 session, cho một session xin quyền → `attention` + badge cam "2").
- [ ] Đổi skin không cần restart app.
