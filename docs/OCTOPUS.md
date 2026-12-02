# OCTOPUS: Skin bạch tuộc có số session động

> Skin thứ ba (sau crab, cat). Khác crab ở chỗ số session **không** nằm trên badge tròn ở ăng-ten, mà vẽ lên **bảng tên** trên ngực, và mỗi session là **một tờ giấy** cầm trên đầu xúc tu.

## 1. Tách lớp

Ảnh mẫu dạng sticker (mỗi hình một pose, số vẽ dính vào hình) không dùng làm sprite được. Phải tách thành 3 lớp:

| Lớp | Ở đâu | Ai vẽ |
|---|---|---|
| Thân | `octopus_<state>_<i>.png`, bảng tên **để trống**, **không** có giấy | ChatGPT (mục 3), cắt bằng `tools/prepare_octopus.py` |
| Số session | thẻ tên pixel (`PixelTag`: nền trắng ngà, viền charcoal, chữ 3×5) đặt đè, tâm trùng tâm `plates[state][frame]` | App, không bị lật khi pet đi sang trái |
| Giấy | `octopus_paper_0..7.png`, đặt tại `paperAnchors[state][frame][i]` (gần đầu xúc tu: 92% quãng từ gốc dưới bảng tên tới đầu, `--grip`; giấy cầm ở 3/4 dưới, `paper.pivot`) | ChatGPT (mục 3), app vẽ k tờ, lật cùng thân |

Quy tắc hiện:
- 0 session: bảng trống, không có giấy. DND cũng vậy (giống badge crab bị ẩn).
- 1–8 session: số đúng, n tờ giấy.
- Hơn 8: bảng ghi `8+`, 8 tờ giấy (`SessionDisplay`, có test).
- Mỗi tờ giấy là một session và có dấu trạng thái 4×4 ô pixel ở góc trên (`PaperStatusMark`): vàng nhấp nháy = chờ bạn duyệt, đỏ = treo, cam = đang chạy, xanh = xong/idle. Session quan trọng hơn cầm ở xúc tu ngoài cùng (`SessionDisplay.paperOrder`: chờ duyệt → treo → đang chạy → idle).
- Màu số = màu badge cũ: cam (đang chạy/chờ), xanh (xong hết), đỏ (lỗi).
- Giấy gom thành **tối đa 2 xấp** ở đầu xúc tu ngoài cùng trái và phải (`SessionDisplay.stackPoints`/`stackLayout`), mỗi xấp tối đa 4 tờ, tờ sau lệch ra ngoài, lên trên và nghiêng thêm cho xoè ra. Rải mỗi xúc tu một tờ thì trông lộn xộn (người dùng góp ý 2026-12-02), và lúc `working` hai xúc tu trước đang gõ phím. Bên nào cầm ly cà phê thì chỉ còn một xấp (tối đa 4 tờ, số trên bảng tên vẫn đúng).
- Bảng tên trong ảnh chỉ khoảng 11×6 pt khi pet 104 pt, chữ 3×5 vẽ vào đó không đọc được. Vì vậy app vẽ đè một thẻ riêng, ô pixel = size/64 (1,5 pt ở 104 pt), thẻ "3" khoảng 10×10 pt, "8+" khoảng 16×10 pt.
- State nào không muốn cầm giấy (ví dụ `sleeping` cuộn tròn) thì chạy script với `--no-papers sleeping` → `paperAnchors.sleeping = []`.

## 2. Định dạng `octopus_sheet.json`

Toạ độ chuẩn hoá 0–1 trong ô, gốc trên trái, như mọi sprite khác (DECISIONS §6). Đổi sang pt chỉ qua `MascotGeometry` (`plateRect`, `itemCenter`).

```json
{
  "cell": 256,
  "badgeAnchors": { "idle": [[0.5, 0.62], ...] },          // = giữa cạnh trên bảng tên, để slot item nhún theo
  "plates":       { "idle": [[x, y, w, h], ... 4 frame] },   // phần trắng bên trong bảng tên
  "paperAnchors": { "idle": [[[x, y] × 8], ... 4 frame] },   // đầu xúc tu, đã xếp theo thứ tự hiện giấy
  "paper": { "scale": 0.12, "pivot": [0.5, 0.75] }            // bề rộng giấy (% ô) và điểm cầm trong ảnh giấy
}
```

State thiếu thì app dùng của `idle`; frame thiếu thì dùng frame gần nhất cùng state.

## 3. Prompt ChatGPT (copy nguyên khối)

Mỗi state **một ảnh 1024×1024, lưới 2×2 = 4 frame**. Làm `idle` trước. Từ state thứ hai, đính kèm ảnh `idle.png` đã tạo vào cùng tin nhắn để ChatGPT giữ đúng nhân vật (prompt đã có câu nhắc). Lưu ảnh đúng tên file ghi ở tiêu đề.

### 3.1 `idle.png` (không có việc)

```
Create a pixel-art animation sprite sheet.

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "idle": floating calmly. Frame 1 neutral smile, frame 2 blink, frame 3 body bobs up 2 pixels with tentacles swaying, frame 4 back to neutral.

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

### 3.2 `working.png` (có session đang chạy)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "working": busy and focused, two front tentacles typing on a tiny pixel laptop held BELOW the name tag (the laptop must not cover the name tag), other tentacles wiggling; frame 3 adds a small sweat drop.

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

### 3.3 `attention.png` (session chờ người dùng / xin quyền)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "attention": waving one tentacle high to get attention, eager worried face, a small yellow exclamation symbol above the head in frames 1 and 3 only.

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

### 3.4 `done.png` (session vừa xong)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "done": happy closed-eye smile, tentacles bounce upward, a small green checkmark sparkle next to the head that grows across the frames.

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

### 3.5 `error.png` (session lỗi / treo)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "error": dizzy confused face with swirl eyes, a small red X symbol near the head, tentacles drooping, body shakes slightly left and right across the frames.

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

### 3.6 `sleeping.png` (DND / lâu không hoạt động)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "sleeping": curled up resting on a small mint cushion, eyes closed, calm breathing (body slightly bigger in frames 2 and 3), one small purple "z" rising per frame. Name tag still visible.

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

### 3.7 `talking.png` (bộ não đang trả lời)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "talking": speaking into the headset microphone, mouth open / half open / closed / open, one tentacle gesturing.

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

### 3.8 `walk.png` (đi dạo (đi sang trái thì app tự lật))

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "walk": crawling to the RIGHT on its tentacles, 3/4 view facing right, 4-step crawl cycle, body bobs slightly.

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

### 3.9 `celebrate.png` (merge/push xong, lên level)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "celebrate": jumping with joy with tentacles raised and a few confetti pixels. Frame 1 crouch, frame 2 jumping up, frame 3 top of the jump, frame 4 landing.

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

### 3.10 `fetch.png` (mang kết quả về)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "fetch": frame 1 crouch ready, frame 2 dashing to the right with speed lines, frame 3 coming back facing left, frame 4 standing proudly.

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

### 3.11 `sit.png` (ngồi trên thanh tiêu đề cửa sổ)

```
Create a pixel-art animation sprite sheet.

Use the attached image as the character reference: draw exactly the same octopus (same colors, proportions, headset, collar and blank name tag).

Character: cute chibi pixel-art octopus mascot. Lavender-purple body, mint-green underside on the tentacles,
big round glossy head with one white shine highlight, big dark-teal eyes with white highlights, pink blush cheeks,
mint-green over-ear headset with a small boom microphone, mint-green collar around the neck with a small
BLANK plain white rectangular name tag on the chest (thin dark outline, NOTHING written on it).
8 short curly tentacles. Chunky dark outline, limited palette, crisp pixel art, no anti-aliasing, no blur.

Animation "sit": sitting on an invisible ledge at the bottom of the frame, tentacles dangling below the ledge and swinging gently left and right.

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

### 3.12 `papers.png` (8 tờ giấy)

Đính kèm `idle.png` để giữ cùng style.

```
Use the attached image only as a style reference (outline thickness, palette, pixel size).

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
   Script: xoá nền (màu viền ảnh, ưu tiên magenta), tự tìm 4 nhân vật dù không đúng lưới (dính nhau thì cắt theo lưới 2×2), gom hiệu ứng nhỏ (z, !, ✓) vào nhân vật gần nhất, chuẩn kích thước giữa các ảnh theo **bề rộng bảng tên**, đặt thân giữa ô và đáy thân ở baseline 0.95 (trừ `--keep-y celebrate` giữ độ cao lúc nhảy), dò bảng tên (vùng trắng hình chữ nhật dưới tâm thân) và 8 đầu xúc tu (cực đại khoảng cách tới tâm, chỉ phần dưới bảng tên; xúc tu cuộn sát nhau thì bù bằng điểm viền xa tâm).
3. Mở `Resources/octopus_raw/preview.png`: khung tím = bảng tên, số đỏ = thứ tự đầu xúc tu, 3 tờ giấy mẫu. Dòng `⚠` trong log là frame cần xem lại (không thấy bảng tên, ít hơn 8 đầu xúc tu, tràn ô). Sửa bằng cách vẽ lại ảnh đó hoặc sửa tay số trong json.
4. Build, chọn Cài đặt > Skin > Octopus (chỉ hiện khi đã có `octopus_idle_0.png`). Sprite Gallery có chọn skin và ô "Sessions" 0–12 để xem số và giấy, khung tím/số đỏ hiện khi bật Debug.

## 5. Phụ kiện

- Slot phụ kiện đọc theo skin (`slots` trong `<skin>_sheet.json`, `SpriteConfigStore.setSkin`). Bạch tuộc: ly cà phê ở xúc tu bên phải (0.84, 0.80), mũ trên đỉnh đầu (0.5, 0.32), cà vạt ngay dưới bảng tên (0.5, 0.775), để không che số. Khi đang cầm phụ kiện ở slot `hand`, các đầu xúc tu cách slot đó < 0.15 không cầm giấy nữa (`SessionDisplay.freeAnchors`), tờ giấy chuyển sang xúc tu kế tiếp. Chạy lại script thì giữ nguyên `slots` đã có. Chỉnh thêm bằng kéo thả trong Gallery (chọn skin Octopus) rồi Export.

- `hiddenItems: ["headphones"]`: bạch tuộc đã đeo tai nghe trong ảnh nên lúc ghi phụ đề app không đội thêm tai nghe; dấu hiệu đang ghi là chấm đỏ CC (DECISIONS §2).

## 6. Chưa làm

- Gallery chưa kéo thả được bảng tên / đầu xúc tu; sửa trong json.
