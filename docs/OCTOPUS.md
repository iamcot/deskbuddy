# OCTOPUS: Skin bạch tuộc có số session động

> Skin thứ ba (sau crab, cat). Khác crab ở chỗ số session **không** nằm trên badge tròn ở ăng-ten, mà vẽ lên **bảng tên** trên ngực, và mỗi session là **một tờ giấy** cầm trên đầu xúc tu.

## 1. Tách lớp

Ảnh mẫu dạng sticker (mỗi hình một pose, số vẽ dính vào hình) không dùng làm sprite được. Phải tách thành 3 lớp:

| Lớp | Ở đâu | Ai vẽ |
|---|---|---|
| Thân | `octopus_<state>_<i>.png`, bảng tên **để trống**, **không** có giấy | ChatGPT (mục 3), cắt bằng `tools/prepare_octopus.py` |
| Số session | chữ pixel 3×5 trên bảng tên (`PixelText`), tại `plates[state][frame]` | App, không bị lật khi pet đi sang trái |
| Giấy | `octopus_paper_0..7.png`, đặt tại `paperAnchors[state][frame][i]` | ChatGPT (mục 3), app vẽ k tờ, lật cùng thân |

Quy tắc hiện:
- 0 session: bảng trống, không có giấy. DND cũng vậy (giống badge crab bị ẩn).
- 1–8 session: số đúng, n tờ giấy.
- Hơn 8: bảng ghi `8+`, 8 tờ giấy (`SessionDisplay`, có test).
- Màu số = màu badge cũ: cam (đang chạy/chờ), xanh (xong hết), đỏ (lỗi).
- Thứ tự giấy: ngoài cùng trái, ngoài cùng phải, rồi vào dần giữa (`fill_order` trong script).
- State nào không muốn cầm giấy (ví dụ `sleeping` cuộn tròn) thì chạy script với `--no-papers sleeping` → `paperAnchors.sleeping = []`.

## 2. Định dạng `octopus_sheet.json`

Toạ độ chuẩn hoá 0–1 trong ô, gốc trên trái, như mọi sprite khác (DECISIONS §6). Đổi sang pt chỉ qua `MascotGeometry` (`plateRect`, `itemCenter`).

```json
{
  "cell": 256,
  "badgeAnchors": { "idle": [[0.5, 0.62], ...] },          // = giữa cạnh trên bảng tên, để slot item nhún theo
  "plates":       { "idle": [[x, y, w, h], ... 4 frame] },   // phần trắng bên trong bảng tên
  "paperAnchors": { "idle": [[[x, y] × 8], ... 4 frame] },   // đầu xúc tu, đã xếp theo thứ tự hiện giấy
  "paper": { "scale": 0.16, "pivot": [0.5, 0.7] }            // bề rộng giấy (% ô) và điểm cầm trong ảnh giấy
}
```

State thiếu thì app dùng của `idle`; frame thiếu thì dùng frame gần nhất cùng state.

## 3. Prompt ChatGPT

Mỗi state **một ảnh 1024×1024, lưới 2×2 = 4 frame** (ChatGPT không vẽ được dải 11×4). Làm `idle` trước; các state sau **đính kèm ảnh idle** và nói "same character as the attached image".

### 3.1 Khối mô tả nhân vật (dán vào mọi prompt)

```
Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.
```

### 3.2 Khối luật bố cục (dán vào mọi prompt)

```
Layout rules (strict sprite sheet):
- Image 1024×1024 split into a 2×2 grid = 4 animation frames, read left-to-right, top-to-bottom.
- Same character, same size, same camera angle in all 4 frames. Character centered in each quadrant,
  feet/tentacle bottoms on the same baseline, generous empty margin, nothing crosses into another quadrant.
- Background: flat solid magenta #FF00FF everywhere. No gradient, no glow, no shadow, no floor, no checkerboard.
- The name tag must stay visible, facing the camera, and EMPTY in every frame (no number, no text).
- Do NOT draw any papers or documents. Keep the tips of all 8 tentacles visible and spread apart
  (the app adds papers to the tentacle tips later).
- No text, no labels, no frame borders, no UI.
```

### 3.3 Từng state (thay vào dòng `Animation:`)

| File | App dùng khi | Dòng `Animation:` |
|---|---|---|
| `idle.png` | không có việc | `Animation "idle": floating calmly. Frame 1 neutral smile, frame 2 blink, frame 3 body bobs up 2 pixels with tentacles swaying, frame 4 back to neutral.` |
| `working.png` | có session đang chạy | `Animation "working": busy and focused, two front tentacles typing on a tiny pixel laptop held BELOW the name tag (the laptop must not cover the name tag), other tentacles wiggling; frame 3 adds a small sweat drop.` |
| `attention.png` | session chờ người dùng / xin quyền | `Animation "attention": waving one tentacle high to get attention, eager worried face, a small yellow exclamation symbol above the head in frames 1 and 3 only.` |
| `done.png` | session vừa xong | `Animation "done": happy closed-eye smile, tentacles bounce upward, a small green checkmark sparkle next to the head that grows across the frames.` |
| `error.png` | session lỗi / treo | `Animation "error": dizzy confused face with swirl eyes, a small red X symbol near the head, tentacles drooping, body shakes slightly left and right across the frames.` |
| `sleeping.png` | DND / lâu không hoạt động | `Animation "sleeping": curled up resting on a small mint cushion, eyes closed, calm breathing (body slightly bigger in frames 2 and 3), one small purple "z" rising per frame. Name tag still visible.` |
| `talking.png` | bộ não đang trả lời | `Animation "talking": speaking into the headset microphone, mouth open / half open / closed / open, one tentacle gesturing.` |
| `walk.png` | đi dạo (đi sang trái thì app tự lật) | `Animation "walk": crawling to the RIGHT on its tentacles, 3/4 view facing right, 4-step crawl cycle, body bobs slightly.` |
| `celebrate.png` | merge/push xong, lên level | `Animation "celebrate": jumping with joy with tentacles raised and a few confetti pixels. Frame 1 crouch, frame 2 jumping up, frame 3 top of the jump, frame 4 landing.` |
| `fetch.png` | mang kết quả về | `Animation "fetch": frame 1 crouch ready, frame 2 dashing to the right with speed lines, frame 3 coming back facing left, frame 4 standing proudly.` |
| `sit.png` | ngồi trên thanh tiêu đề cửa sổ | `Animation "sit": sitting on an invisible ledge at the bottom of the frame, tentacles dangling below the ledge and swinging gently left and right.` |

### 3.4 Giấy (`papers.png`)

```
8 separate small pixel-art paper sheets for the same octopus mascot style: each is a cream-white page with
3–4 short lavender text lines (just lines, no real letters), thin dark outline, a few with a folded corner,
each slightly differently tilted. Arrange them in a 4×2 grid on a 1536×1024 image with lots of empty space
between them. Flat solid magenta #FF00FF background, no shadow, no glow, no text.
```

## 4. Quy trình

1. Lưu 11 ảnh state + `papers.png` vào `Resources/octopus_raw/` (tên file như bảng 3.3).
2. `pip3 install pillow numpy` (một lần), rồi ở thư mục gốc repo:
   ```
   python3 tools/prepare_octopus.py Resources/octopus_raw --no-papers sleeping
   ```
   Script: xoá nền (màu viền ảnh, ưu tiên magenta), tự tìm 4 nhân vật dù không đúng lưới (dính nhau thì cắt theo lưới 2×2), gom hiệu ứng nhỏ (z, !, ✓) vào nhân vật gần nhất, chuẩn kích thước giữa các ảnh theo **bề rộng bảng tên**, đặt thân giữa ô và đáy thân ở baseline 0.95 (trừ `--keep-y celebrate` giữ độ cao lúc nhảy), dò bảng tên (vùng trắng hình chữ nhật dưới tâm thân) và 8 đầu xúc tu (cực đại khoảng cách tới tâm, nửa dưới thân).
3. Mở `Resources/octopus_raw/preview.png`: khung tím = bảng tên, số đỏ = thứ tự đầu xúc tu, 3 tờ giấy mẫu. Dòng `⚠` trong log là frame cần xem lại (không thấy bảng tên, ít hơn 8 đầu xúc tu, tràn ô). Sửa bằng cách vẽ lại ảnh đó hoặc sửa tay số trong json.
4. Build, chọn Cài đặt > Skin > Octopus (chỉ hiện khi đã có `octopus_idle_0.png`). Sprite Gallery có chọn skin và ô "Sessions" 0–12 để xem số và giấy, khung tím/số đỏ hiện khi bật Debug.

## 5. Chưa làm

- Slot phụ kiện (mũ, ly cà phê…) vẫn đọc từ `crab_sheet.json`, nên trên bạch tuộc có thể lệch. Bạch tuộc đã đeo tai nghe sẵn.
- Gallery chưa kéo thả được bảng tên / đầu xúc tu; sửa trong json.
