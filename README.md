# DeskBuddy

Trợ lý AI dạng nhân vật nhỏ trên desktop macOS — điều phối nhiều phiên Claude Code,
sau này đọc Outlook + dùng AI (xem `docs/PLAN.md`).

Tên kỹ thuật của app là **DeskBuddy**; tên **hiển thị** trên UI mặc định là
**Cotlet** (đổi ở `Sources/DeskBuddy/Branding.swift`, hoặc sau này cho người dùng
tự đặt — đã có sẵn `Branding.setDisplayName`).

Hiện đang ở **Phase 1 (MVP)**: nhân vật mèo-terminal + theo dõi các phiên Claude Code.

## Yêu cầu
- macOS 14+
- Swift 6 / Xcode 16+ (`swift --version`)
- Claude Code (dùng `~/.claude/sessions/*.json` làm nguồn trạng thái)

## Build & chạy

```sh
# Build + test
swift build
swift test

# Đóng gói .app, cài vào ~/Applications và mở lại (nhân vật + menu bar)
./scripts/build-app.sh
```

`build-app.sh` sẽ: build release → tạo `DeskBuddy.app` → copy vào
`~/Applications/` (không cần sudo) → **thoát bản đang chạy và mở lại bản mới**
(macOS không tự thay app đang chạy). Sau đó gọi qua Spotlight/Launchpad như app
thường. Thêm `NO_LAUNCH=1` phía trước nếu không muốn tự mở lại.

Chạy trực tiếp `swift run` cũng được nhưng nên chạy qua `.app` để nhân vật và
sprite hiển thị đúng.

## Nó làm gì (Phase 1)
- Đọc `~/.claude/sessions/*.json` (cơ chế có sẵn của Claude Code), lọc phiên còn
  sống theo `pid`, dựng state machine: `idle` / `working` / `waitingForUser` /
  `stale`.
- Hiện **nhân vật mèo-terminal** nổi trên màn hình (NSPanel, không cướp focus, kéo
  thả được, nhớ vị trí). Biểu cảm + vòng ring + badge đổi theo trạng thái gộp.
- **Menu bar**: chấm màu trạng thái, Ẩn/Hiện nhân vật, Do Not Disturb,
  Cài/Gỡ hook duyệt-quyền, Thoát.
- Click nhân vật → popover liệt kê các phiên (repo, state, message cuối).
- Speech bubble báo khi phiên **chờ duyệt quyền** / **vừa xong**, tự ẩn sau 6s.

## Hook duyệt-quyền (tuỳ chọn)
`sessions/*.json` chỉ có `busy`/`idle`, không phân biệt "đang chờ bạn duyệt quyền".
Để nhân vật báo việc đó, bấm **Cài hook duyệt-quyền** trong menu bar:
- Merge (không ghi đè) một hook `Notification` vào `~/.claude/settings.json`
  (backup `settings.json.deskbuddy-backup` trước khi sửa).
- Ghi script `~/.deskbuddy/deskbuddy-hook` — mỗi event ghi 1 file JSON vào
  `~/.deskbuddy/events/`, app đọc xong xoá.
- Chạy lại nhiều lần không nhân đôi; **Gỡ hook** trả `settings.json` về như cũ.
- Phiên Claude Code đang mở cần khởi động lại để nạp hook mới.

## Cấu trúc
```
Sources/DeskBuddy/
  StatusMonitor.swift     # đọc sessions/*.json + state machine (tái dùng từ ClaudeStatus)
  PermissionWatcher.swift # theo dõi ~/.deskbuddy/events/ (hook Notification)
  HookInstaller.swift     # merge/unmerge hook vào settings.json
  TokenReporter.swift     # token/chi phí (tái dùng từ ClaudeStatus)
  MascotView.swift        # nhân vật + sprite + ring + badge
  MascotPanel.swift       # NSPanel nổi
  AppModel.swift / *View  # state chia sẻ + UI
  AppDelegate.swift       # nối mọi thứ + menu bar
  Resources/mascot/       # 28 sprite (7 trạng thái × 4 frame)
Tests/DeskBuddyTests/     # state machine, merge settings.json, decode JSON, no-network
```

## Nguyên tắc
- **Không kết nối mạng** nào ngoài proxy AI (sẽ dùng ở phase sau). Có test
  `NoNetworkTests` grep URL trong source để bảo vệ.
- Tắt app → Claude Code vẫn chạy bình thường (app chỉ đọc file, không can thiệp).

## Tham khảo
- `docs/PLAN.md` — kế hoạch đầy đủ các phase (đã cập nhật theo Claude Code 2.1.332).
- Project `ClaudeStatus` — widget menu-bar gốc, nguồn tái dùng `StatusMonitor`/`TokenReporter`.
