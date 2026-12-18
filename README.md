# Cotlet (DeskBuddy)

Trợ lý AI dạng nhân vật nhỏ trên desktop macOS: theo dõi và điều phối các phiên Claude Code, đọc Teams (chat, lịch, phụ đề cuộc họp), quản lý task và nhắc việc.

Tên kỹ thuật: **DeskBuddy**. Tên hiển thị: **Cotlet** (đổi ở `Branding.swift`).

Tài liệu thiết kế ở `docs/`. Đọc `docs/DECISIONS.md` trước khi sửa AX, IPC, phụ đề, sprite.

## Yêu cầu

- macOS 14+, Swift 6 / Xcode 16+
- Claude Code CLI (`~/.local/bin/claude`, `/opt/homebrew/bin/claude` hoặc `/usr/local/bin/claude`)
- Microsoft Teams (bản mới, `com.microsoft.teams2`) cho các tính năng Teams
- Quyền Accessibility cho DeskBuddy (app tự hỏi)
- Apple Development certificate trong Keychain (để quyền Accessibility giữ được qua các lần build)

## Build và chạy

```sh
swift test               # unit test (parser Teams, phụ đề, quyền, hình học sprite…)
./scripts/build-app.sh   # build release, ký, cài vào ~/Applications/DeskBuddy.app, mở lại app
```

## Dùng hằng ngày

| Thao tác | Cách |
|---|---|
| Mở/đóng chat | ⌥Space |
| Gọi lại tin đã gửi | ↑ / ↓ trong ô nhập khi ô trống |
| Copy | Bôi đen chữ trong bong bóng rồi ⌘C, hoặc nút copy khi rê chuột vào tin |
| Ghi / dừng ghi phụ đề | ⌘⇧R, hoặc nút Ghi trên thanh cuộc họp, hoặc `/rec` `/stop` |
| Tóm tắt nhanh lúc đang họp | ⌘⇧K hoặc `/catchup [phút]` |
| Kiểm tra hệ thống | `/diag` hoặc menu Chẩn đoán > Kiểm tra hệ thống |
| Khởi động lại bộ não | `/restart` hoặc menu (giữ lịch sử chat) |

Lệnh khác: `/summary`, `/meetings`, `/actions`.

**Lịch và nhắc họp:** mở tab Calendar trong Teams một lần (để hiện tuần cần nhắc). App tự đọc và lưu lại (thử mỗi 5 phút, và mỗi lần bot đọc lịch), sau đó nhắc trước giờ họp 10 phút kể cả khi Teams Calendar đã đóng. Bot trả lời câu hỏi về lịch từ lịch đã lưu nếu tab Calendar không mở.

Khi bộ não cần quyền chạy một tool, thẻ **Cho phép / Luôn cho phép / Từ chối** hiện ngay trong chat. "Luôn cho phép" lưu ở `~/.deskbuddy/permissions.json`; xem hoặc xoá ở menu Cài đặt > Quyền đã cho phép.

## Khi có lỗi (gửi cho người phát triển)

1. Menu nhân vật > **Chẩn đoán > Kiểm tra hệ thống**: mỗi dòng ❌ có cách sửa.
2. **Chẩn đoán > Tạo gói chẩn đoán**: ra file `~/Desktop/deskbuddy-diag-<thời gian>.zip` gồm phiên bản, kết quả kiểm tra, log, cấu hình và cây AX của Teams **đã che chữ**. Chỉ khi tick "Kèm nội dung chữ" thì gói mới có thêm chữ trong Teams và ~300 dòng chat gần nhất với bot.
3. Gửi file zip. Teams đổi giao diện thì thường chỉ cần một file locator ghi đè (`~/.deskbuddy/locators/teams_locators.json`) rồi Chẩn đoán > Nạp lại locator, không cần build lại.

Menu Developer (bật trong Chẩn đoán) có thêm: Snapshot Teams AX, ghi snapshot phụ đề để replay, thử các hành vi của pet.

## Kiến trúc

```
DeskBuddy.app (giữ quyền AX)
 ├─ BrainSession: claude -p --input-format stream-json (bộ não, resume phiên)
 │    └─ DeskBuddyMCP (stdio) ── Unix socket ~/.deskbuddy/run/app.sock (token) ──┐
 ├─ AppSocketServer ◄──────────────────────────────────────────────────────────┘
 ├─ AXService (một serial queue) → AXNode → TeamsParse → TeamsReader
 ├─ MeetingMonitor → CaptionReader → CaptionTracker → MeetingStore (SQLite)
 ├─ TaskStore / ReminderScheduler / BehaviorEngine
 └─ MascotPanel / MascotFigure / ChatPanel
```

- Chỉ app giữ quyền Accessibility. MCP không đọc AX, chỉ gọi app qua socket.
- Tìm phần tử Teams bằng predicate trong `Resources/Meetings/teams_locators.json`, có giới hạn độ sâu/số node/thời gian, cache rồi kiểm tra lại. Không dùng path theo index, không quét cả cây.
- Phụ đề: căn cửa sổ trượt giữa hai lần đọc (500 ms), mỗi câu INSERT một lần rồi UPDATE theo rowid.
- Mỗi tin gửi bộ não kèm dòng `[now …+07:00 …]` để bộ não biết giờ và múi giờ địa phương.
- Không analytics, crash reporting hay auto-update; có test chặn SDK telemetry. Tính năng cần mạng thì gọi bình thường (xem `docs/DECISIONS.md` mục 2).

## Extensions

Thêm khả năng mà không sửa app: mỗi thư mục `~/.deskbuddy/extensions/<tên>/` có thể chứa (file nào cũng tuỳ chọn):

| File | Tác dụng |
|---|---|
| `mcp.json` | `{"mcpServers": {...}, "allowedTools": [...]}`: server được gộp vào cấu hình MCP của bộ não. Tool của extension mặc định hỏi quyền; chỉ tool trong `allowedTools` (tên ngắn hoặc `mcp__server__tool`) được cho phép sẵn. Tên server `deskbuddy` bị bảo lưu. |
| `prompt.md` | Nối vào system prompt của bộ não. |
| `schedules.json` | `[{"time": "08:30", "days": ["mon","tue"], "prompt": "..."}]`; `days` bỏ trống = mọi ngày. Mỗi mục gửi cho bộ não tối đa một lần/ngày (bỏ qua nếu trễ quá 2 giờ). |
| `notify.jsonl` | Thêm dòng `{"level","title","body"}` để hiện bong bóng (không tốn token; `level: "alert"` thì bong bóng giữ lại). |

Khởi động lại bộ não để nạp `mcp.json`/`prompt.md`; lịch và thông báo được đọc liên tục. Gói chẩn đoán không chứa thư mục `extensions/`.

Extension có thiết bị nói (mic, loa) gửi câu nói vào đúng phiên chat qua socket: `voice.ask {text, source?}` → `{turn}`, rồi hỏi `voice.turn {turn}` → `{text, done, failed, waiting_permission}` để đọc dần câu trả lời. Bộ não đang bận thì `voice.ask` trả lỗi `brain_busy`. Xem `docs/DECISIONS.md`.

## MCP tools

| Nhóm | Tool |
|---|---|
| Task | `add_task`, `list_tasks`, `update_task`, `complete_task`, `delete_task`, `log_progress` |
| Ghi nhớ | `read_ledger`, `add_inbox`, `search_inbox`, `delete_inbox` |
| Teams | `read_teams_today` (tổng hợp chat hôm nay), `read_teams_chat` (có `chat:` để tự mở chat khác, giữ unread), `list_teams_chats`, `list_teams_calendar`, `get_saved_calendar`, `get_saved_chat` |
| Cuộc họp | `list_meetings`, `get_transcript`, `search_meetings`, `get_meeting_actions`, `save_meeting_summary` |
| Chẩn đoán | `diagnose`, `debug_teams`, `teams_find`, `teams_snapshot`, `get_version` |
| Nội bộ | `permission_prompt` (dùng cho `--permission-prompt-tool`) |

Tool Teams đọc ngay, lỗi trả mã rõ ràng (`teams_not_running`, `no_chat_open`, `wrong_tab`…) để bộ não chỉ hỏi người dùng khi cần.

## Dữ liệu

```
~/.deskbuddy/
  inbox.db            # SQLite: tasks, inbox (FTS5), calendar_events, teams_messages, meetings, meeting_lines, meeting_actions
  permissions.json    # quy tắc "Luôn cho phép"
  ledger.jsonl        # nhật ký sự kiện dài hạn
  locators/           # locator Teams ghi đè (tuỳ chọn)
  logs/<nhóm>.log     # app, brain, mcp, ax, meeting, socket, permission, db… (2 MB, giữ 7 ngày)
  debug/              # snapshot AX, snapshot phụ đề (chế độ Developer)
  run/app.sock, run/token
  workspace/          # thư mục làm việc của bộ não
```

Transcript cuộc họp tự xoá sau 30 ngày (tóm tắt được giữ). `~/.deskbuddy` không được nằm trong thư mục đồng bộ cloud; app cảnh báo nếu có.

## Cấu trúc source chính

```
Sources/DeskBuddy/
  AppDelegate.swift          khởi động, menu, socket handlers, nối các thành phần
  BrainSession.swift         bộ não claude -p, system prompt, [now]
  PermissionBroker/Rules/CardView  thẻ xin quyền trong chat
  AXModel/AXService.swift    truy cập AX, locator, tìm có giới hạn
  TeamsParse/TeamsReader.swift  parser thuần + handler đọc Teams
  MeetingMonitor/CaptionReader/CaptionTracker.swift  phát hiện họp, ghi phụ đề
  MeetingStore.swift         SQLite, migration, dọn transcript
  TaskStore/ReminderScheduler.swift  task + nhắc
  Diagnostics.swift, DiagLog.swift   kiểm tra hệ thống, gói chẩn đoán, log
  MascotView/SpriteConfigStore/AccessorySystem/GalleryView  nhân vật, MascotGeometry
  ChatView/ChatInputView/ChatMessageView  chat
Sources/DeskBuddyMCP/main.swift  MCP stdio server
Tests/DeskBuddyTests/            unit test
```
