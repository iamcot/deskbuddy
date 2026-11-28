# BEHAVIORS — Hành vi giúp pet có hồn

> Tài liệu cho Claude Code (CLI). **Đây là một Phase độc lập, làm SAU khi sprite cơ bản xong** (xem SPRITES / mục pet trong [PLAN.md](PLAN.md)). Mỗi hành vi là một module riêng, đều tắt/bật được trong Settings. Làm theo thứ tự mục 2 → 6, xong mỗi mục thì dừng cho người dùng xem.
>
> **Liên hệ với [PLAN.md](PLAN.md):**
> - Phụ thuộc hạ tầng Phase 1 (session state, `~/.claude/sessions/*.json`, hook) và Phase 1.5 (main session giao việc / nhận reply).
> - Mục 2.2 (ăn mừng merge/push) + mục 4 (mang giấy về) cần **thêm hook `PostToolUse` / dùng mốc `Stop`** vào bộ hook mô tả ở PLAN.md 3.1.
> - Mục 6 (phụ kiện khi sắp họp) cần dữ liệu lịch của **Phase 2 cũ — Outlook** (PLAN.md mục 5, đang HOÃN) → phần cà vạt-sắp-họp làm sau, các phụ kiện theo giờ khác làm được ngay.
> - Nhắc nghỉ / streak chia sẻ tinh thần "proactive, không phiền, có DND" với **Phase 2 mới — Task tracker + Nhắc chủ động** (PLAN.md mục 4). Dùng chung Do Not Disturb và nguyên tắc throttle.
>
> **Ảnh tham chiếu (đã có trong `docs/`):**
> - Sprite sheet con cua CRT: `Pixel-Art CRT Crab Animation Sprite Sheet.png` (5 hàng × 4 cột — idle/blink/talk/celebrate + biến thể màn hình).
> - Sprite sheet khác: `Pixel Terminal Cat Sprite Sheet.png`, `Pixel-Art Computer Crab Sprite Sheet.png`, `Pixel Hermit Crab Session Variants.png`.
> - Bộ phụ kiện: `Pixel Art Accessory Collection.png` (ly cà phê, mũ ngủ, cà vạt, cuộn giấy, chồng giấy / khăn quàng, mũ len, tai nghe, áo choàng, vương miện) — khớp bảng level mục 5.

## 0. Nguyên tắc chung
Pet không được phiền. Mọi hành vi tự phát (đi dạo, ngáp, ăn mừng) tạm dừng khi:
- đang ở state `attention` hoặc `error` (việc thật quan trọng hơn),
- app đang ở chế độ full screen, hoặc đang có cuộc họp theo lịch (nếu đã có Phase 2),
- bật Do Not Disturb.

Mọi nhắc nhở có nút **Snooze** (15 / 30 / 60 phút) và **Tắt hẳn** hành vi này.

Không có kết nối mạng mới. Mọi dữ liệu lấy từ máy (hooks, git local, lịch đã đọc ở Phase 2).

Thêm module **BehaviorEngine**: mỗi giây nhận trạng thái app (sessions, hoạt động người dùng, giờ, lịch) và quyết định hành vi hiện tại. Mỗi hành vi có **độ ưu tiên**, cái cao hơn thắng.

## 1. Sprite và phụ kiện cần thêm

### 1.1 Thêm hàng vào sprite sheet
Mở rộng `<skin>_sheet.png` (giữ 4 cột, các hàng cũ giữ nguyên vị trí) hoặc làm file `<skin>_extra.png` riêng, khai báo trong `<skin>_sheet.json`:

| Hàng | State | Frame |
|---|---|---|
| 7 | walk | 4 frame đi ngang sang phải (đi sang trái thì lật ngang ảnh, không cần vẽ thêm) |
| 8 | yawn | 4 frame ngáp |
| 9 | celebrate | 4 frame nhảy ăn mừng |
| 10 | fetch | 4 frame chạy đi rồi quay về ôm một tờ giấy |
| 11 | sit | 4 frame ngồi đung đưa chân (khi ngồi trên thanh tiêu đề cửa sổ) |

### 1.2 Phụ kiện là lớp riêng
Phụ kiện không vẽ chết vào sprite. Mỗi phụ kiện là một PNG nhỏ trong suốt trong `Resources/Accessories/`, vẽ đè lên sprite theo slot:

| Slot | Ví dụ |
|---|---|
| head | mũ ngủ, mũ len, vương miện |
| hand | ly cà phê, tờ giấy |
| body | cà vạt, khăn quàng |

Trong `<skin>_sheet.json`, khai báo toạ độ neo của từng slot theo state (mặc định dùng chung cho mọi frame, nếu cần thì khai báo riêng từng frame):
```json
"slots": {
  "head": { "default": { "x": 0.70, "y": 0.10 } },
  "hand": { "default": { "x": 0.22, "y": 0.78 }, "walk": { "x": 0.25, "y": 0.75 } },
  "body": { "default": { "x": 0.50, "y": 0.66 } }
}
```
- Với con cua: slot `head` đặt lệch sang cạnh ăng-ten để không đè lên badge.
- Mỗi slot chỉ đeo một phụ kiện tại một thời điểm.
- Mở rộng Sprite Gallery: chọn phụ kiện cho từng slot để xem trước, kéo thả để chỉnh toạ độ slot, thả ra thì ghi vào json.
- Trong lúc chưa có ảnh thật: vẽ placeholder bằng SwiftUI (hình chữ nhật nhỏ có màu) để làm logic trước.

## 2. Phản ứng theo tình hình

### 2.1 Làm liên tục quá lâu → ngáp, nhắc đứng dậy
- Đo hoạt động người dùng bằng `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)` (không cần quyền đặc biệt).
- "Đang làm việc" = có thao tác bàn phím hoặc chuột trong 2 phút gần nhất.
- "Nghỉ" = không thao tác liên tục ≥ 5 phút. Nghỉ thì đồng hồ làm việc liên tục quay về 0.
- Làm liên tục ≥ 120 phút (setting) → chạy `yawn` + bubble *"2 tiếng rồi đó, đứng dậy vươn vai chút đi"*. Nếu không nghỉ, nhắc lại sau 20 phút, tối đa 3 lần.
- Sau khi người dùng nghỉ xong và quay lại → bubble ngắn *"Chào mừng trở lại"* + chạy `done` một vòng.

### 2.2 Merge PR / push thành công → ăn mừng
Nguồn tín hiệu (không gọi mạng):
- **Hook `PostToolUse`** của Claude Code (thêm vào bộ hook ở PLAN.md 3.1): nếu tool là `Bash` và lệnh chứa `gh pr merge`, `git merge`, hoặc `git push` và kết quả không lỗi → ăn mừng. Đọc `tool_input` và `tool_response` trong payload; **kiểm tra lại tên field trên tài liệu hooks chính thức**.
- **Theo dõi git local** của các repo đã biết (từ danh sách session): mỗi 2 phút đọc `git log -1 --merges --format=%H%x09%an%x09%s` trên nhánh chính. Có merge commit mới mà tác giả là người dùng (`git config user.email`) → ăn mừng. Merge trên web thì chỉ phát hiện được sau khi `git pull`; chấp nhận được.
- **(Tuỳ chọn, mặc định TẮT)** `gh pr list --state merged --author @me`. Cái này gọi ra GitHub, nên phải hiện cảnh báo trong Settings và chỉ bật khi người dùng đồng ý.

Hành vi: `celebrate` 2 vòng + bubble *"Merged PR #128 vào web-app 🎉"* (bubble dùng text, không dùng emoji trong sprite). Nhiều sự kiện trong 1 phút thì gộp lại thành một lần ăn mừng.

## 3. Đi dạo trên màn hình
Chỉ đi dạo khi state là `idle` và người dùng không thao tác chuột trong vùng gần pet.

### 3.1 Điểm đến
- **Mép Dock:** lấy `NSScreen.main.frame` so với `visibleFrame` để biết Dock nằm cạnh nào, cao bao nhiêu (Dock ẩn tự động thì dùng mép dưới màn hình). Pet đi dọc mép trên Dock.
- **Thanh tiêu đề cửa sổ:** dùng `CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)`, lọc `kCGWindowLayer == 0`, lấy `kCGWindowBounds` của cửa sổ trước nhất (không phải cửa sổ của chính app). Pet đi lên mép trên rồi ngồi (`sit`) ở điểm ngẫu nhiên. Toạ độ CG gốc góc trên trái, AppKit gốc góc dưới trái: **nhớ đổi hệ toạ độ**.
- **Về nhà:** vị trí người dùng đã kéo pet tới (lưu trong settings).

### 3.2 Di chuyển
- Mỗi 10–20 phút idle, chọn ngẫu nhiên một điểm đến. Đi ~40 pt/giây, dùng sprite `walk`, đi sang trái thì lật ngang.
- Cập nhật vị trí cửa sổ pet (`NSPanel.setFrameOrigin`) ở 30 fps khi đi. Không đè lên con trỏ: con trỏ chắn đường thì dừng chờ.
- Ngồi trên cửa sổ: mỗi giây kiểm tra lại bounds cửa sổ đó. Cửa sổ di chuyển → pet đi theo. Cửa sổ đóng/thu nhỏ → pet "rơi" xuống (di chuyển xuống nhanh) rồi về nhà.
- Có việc mới (`attention`, `talking`, có tờ giấy cần giao) → dừng đi dạo, về nhà ngay để người dùng biết chỗ tìm.
- Người dùng kéo pet bằng tay → huỷ đi dạo, chỗ thả ra thành nhà mới.

## 4. Mang việc về (tờ giấy)
Khi một session chuyển sang `done` (event `Stop`) sau khi được main session giao việc hoặc có câu trả lời mới:
- Pet chạy `fetch` (chạy ra mép rồi quay về).
- Phụ kiện slot `hand` = tờ giấy. Nhiều kết quả → hiện chồng giấy + số nhỏ (tối đa hiện 3 tờ, sau đó chỉ tăng số).
- Hover vào tờ giấy → tooltip: tên repo + một dòng tóm tắt.
- Click vào tờ giấy → mở panel chat, cuộn tới kết quả đó (main session tóm tắt sẵn câu trả lời của session). Đã xem thì lấy tờ đó ra khỏi chồng.
- Pet đang đi dạo mà có kết quả: chạy `fetch` xong thì về nhà luôn.

## 5. Chuỗi ngày (streak) và level
- **Ngày làm việc** = ngày có ≥ 60 phút "đang làm việc" (đo như 2.1) hoặc ≥ 1 session Claude chạy xong. Lưu theo ngày trong SQLite.

  > Lưu ý nhất quán với PLAN.md: phần task/ nhắc (Phase 2 mới) dùng JSON (`tasks.json`, `ledger.jsonl`), còn streak cần truy vấn theo ngày/khoảng → cân nhắc dùng SQLite riêng cho streak, HOẶC gộp vào ledger. Quyết định khi làm, nêu lý do cho người dùng.

- Mặc định T7, CN và ngày người dùng đánh dấu nghỉ **không làm đứt chuỗi** (setting được).
- Mốc level và phần thưởng (phụ kiện mở khoá, người dùng tự chọn đeo trong Settings):

| Chuỗi | Level | Mở khoá |
|---|---|---|
| 3 ngày | 1 | khăn quàng (body) |
| 7 ngày | 2 | mũ len (head) |
| 14 ngày | 3 | tai nghe (head) |
| 30 ngày | 4 | áo choàng (body) |
| 60 ngày | 5 | vương miện pixel (head) |
| 100 ngày | 6 | skin màu đặc biệt (đổi tông màu sprite bằng color filter) |

- Lên level → `celebrate` + bubble *"Chuỗi 7 ngày! Mở khoá mũ len"*.
- Đứt chuỗi → **không phạt**: phụ kiện đã mở khoá giữ nguyên, chỉ đếm lại từ đầu. Bubble nhẹ nhàng *"Bắt đầu chuỗi mới nha"*, không trách móc.
- Hiện chuỗi hiện tại + kỷ lục trong panel.

## 6. Theo giờ trong ngày
Phụ kiện tự đổi theo giờ (giờ local của máy), các khung giờ cấu hình được:

| Điều kiện | Slot | Phụ kiện |
|---|---|---|
| 07:00–10:00 | hand | ly cà phê |
| Sau 21:00 | head | mũ ngủ (và idle chậm lại một chút) |
| Còn ≤ 10 phút tới cuộc họp (cần Phase 2) | body | cà vạt |

### Thứ tự ưu tiên khi các phụ kiện tranh cùng slot
1. **Phụ kiện chức năng:** tờ giấy (hand), cà vạt khi sắp họp (body).
2. **Phụ kiện theo giờ:** ly cà phê, mũ ngủ.
3. **Phụ kiện streak** người dùng chọn đeo.

Ví dụ: 8h sáng có kết quả session về → tay cầm tờ giấy thay ly cà phê. Xem xong tờ giấy thì lại cầm ly cà phê.

## 7. Settings
Một tab **Behaviors**:
- Bật/tắt từng hành vi: ngáp nhắc nghỉ, ăn mừng, đi dạo, mang giấy về, streak, phụ kiện theo giờ.
- Ngưỡng làm liên tục (mặc định 120 phút), tần suất đi dạo (thưa / vừa / nhiều).
- Khung giờ cà phê và mũ ngủ.
- Chọn phụ kiện streak đang đeo.
- Nút **Thử hành vi** cho từng cái (chạy ngay để xem, không cần chờ điều kiện thật).

## 8. Tiêu chí xong
- [ ] Giả lập làm liên tục (setting ngưỡng 2 phút để test) → pet ngáp và nhắc; nghỉ 5 phút → reset.
- [ ] Claude chạy `git push` thành công trong một session → pet ăn mừng.
- [ ] Pet đi tới mép Dock, đi lên ngồi thanh tiêu đề cửa sổ; kéo cửa sổ đi thì pet đi theo; đóng cửa sổ thì pet rơi xuống.
- [ ] Có `attention` lúc đang đi dạo → pet về nhà ngay.
- [ ] Session xong → pet mang giấy về; click giấy mở đúng kết quả trong chat.
- [ ] Phụ kiện đổi đúng theo giờ và theo thứ tự ưu tiên.
- [ ] Tắt từng hành vi trong Settings thì hành vi đó dừng hẳn.
