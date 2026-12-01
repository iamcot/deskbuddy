# Cotlet (DeskBuddy)

Trợ lý AI dạng nhân vật nhỏ trên desktop macOS — điều phối nhiều phiên Claude Code,
ghi transcript Teams meeting, nhắc lịch, và tóm tắt ngày làm việc.

Tên kỹ thuật: **DeskBuddy**. Tên hiển thị: **Cotlet** (đổi ở `Branding.swift`).

## Yêu cầu

- macOS 14+
- Swift 6 / Xcode 16+
- Claude Code CLI (`~/.local/bin/claude` hoặc `/opt/homebrew/bin/claude`)
- Microsoft Teams (cho tính năng meeting recording)
- Accessibility permission (tự động hỏi khi mở app)

## Build & chạy

```sh
./scripts/build-app.sh
```

Build release → ký với Apple Development identity → cài vào `~/Applications/DeskBuddy.app` → restart app. Cần Apple Development certificate trong Keychain (cho Accessibility permission).

## Tính năng

### Nhân vật & UI
- NSPanel nổi, không cướp focus, kéo thả, nhớ vị trí
- Right-click → ẩn nhân vật; hiện lại qua menu bar
- Sprite 7 trạng thái × 4 frame, badge, accessories (hat, headphones...)
- Speech bubble thông báo + nút action
- Chat panel (⌥Space) để nói chuyện với brain

### Claude Code orchestrator
- Đọc `~/.claude/sessions/*.json`, theo dõi trạng thái phiên: idle/working/waitingForUser/stale
- Hook duyệt-quyền: merge vào `~/.claude/settings.json`, ghi event ra `~/.deskbuddy/events/`
- Nhân vật đổi biểu cảm theo trạng thái tổng hợp

### Brain (Claude headless session)
- `BrainSession`: spawn `claude -p --input-format stream-json`, giữ stdin mở
- MCP server (`DeskBuddyMCP`) chạy cạnh app, expose tools cho brain
- Unix socket IPC (`~/.deskbuddy/run/app.sock`) để brain gọi AX code trong app process
- Morning brief đầu ngày, wrap-up 17:30, nhắc deadline theo rule

### Teams Meeting Recording
- `MeetingMonitor`: poll 5s, detect live captions qua Accessibility API
- Hỏi Ghi/Bỏ qua khi phát hiện caption; meeting bar hiển thị timer
- `CaptionReader`: track theo `CFHash(AXUIElement)` — INSERT ngay, UPDATE khi Teams sửa text
- Transcript lưu vào SQLite (`~/.deskbuddy/inbox.db`)
- Meeting kết thúc → brain tự summary + add_inbox + add_task action items
- Hotkey: ⌥R (record), ⌥S (stop), ⌥C (catchup)

### Teams AX Reader (qua Unix socket)
- `list_teams_chats`: đọc chat sidebar
- `read_teams_chat`: đọc messages chat đang mở (1-1, group)
- `list_teams_calendar`: đọc calendar events (spawn ax-dump subprocess)

### Task & Inbox
- `add_task`, `list_tasks`, `update_task`, `complete_task` — lưu vào `~/.deskbuddy/tasks.json`
- `add_inbox`, `search_inbox` — lưu vào SQLite với FTS5
- Recurring tasks với `nextFireAt`
- Reminder scheduler: tick 60s, rate limit 6 nudge/giờ, DND mode

## Dữ liệu

```
~/.deskbuddy/
  inbox.db          # SQLite: inbox, meetings, meeting_lines, meeting_actions
  tasks.json        # danh sách task
  run/app.sock      # Unix socket IPC
  run/token         # auth token (chmod 0600)
  daily/YYYY-MM-DD.md  # daily summary do brain ghi
  caption_reader.log   # debug log caption
```

## MCP Tools

Brain có access các tools sau qua `DeskBuddyMCP`:

| Tool | Mô tả |
|------|-------|
| `add_task` / `list_tasks` / `update_task` | Quản lý task |
| `complete_task` / `delete_task` / `log_progress` | |
| `read_ledger` | Đọc ledger hoạt động gần đây |
| `add_inbox` / `search_inbox` | Inbox notes |
| `list_meetings` / `get_transcript` | Transcript meeting |
| `search_meetings` / `get_meeting_actions` | |
| `save_meeting_summary` | Lưu summary + action items |
| `list_teams_chats` / `read_teams_chat` | Teams chat qua AX |
| `list_teams_calendar` | Teams calendar |
| `get_version` | Verify binary đang chạy |
| `debug_teams` / `debug_teams_nav` / `teams_find` | Debug AX |

## Cấu trúc source

```
Sources/DeskBuddy/
  AppDelegate.swift       # khởi động, socket handlers, meeting callbacks
  AppSocketServer.swift   # Unix socket server + token auth
  BrainSession.swift      # spawn claude -p, chat nhiều lượt
  MeetingMonitor.swift    # detect Teams caption, prompt ghi
  CaptionReader.swift     # đọc AX captions, element-based dedup
  MeetingStore.swift      # SQLite meeting/lines/actions
  MeetingBarView.swift    # UI bar: prompting/recording/ended
  TeamsReader.swift       # AX reader: chat, calendar
  ReminderScheduler.swift # morning brief, deadline nudge, wrap-up
  BehaviorEngine.swift    # walk, ngáp, break reminder
  TaskStore.swift         # tasks.json CRUD
  StatusMonitor.swift     # theo dõi sessions Claude Code
  MascotPanel.swift       # NSPanel nổi, kéo thả, right-click menu
  MascotView.swift        # sprite + ring + badge + accessories

Sources/DeskBuddyMCP/
  main.swift              # MCP stdio server, tất cả tools

scripts/
  build-app.sh            # build + sign + install
  dedup-meetings.py       # cleanup duplicate transcript data
```

## Nguyên tắc

- Không kết nối mạng ngoài Claude API (qua `claude` CLI)
- Tắt app → Claude Code sessions vẫn chạy bình thường
- Build phải dùng `./scripts/build-app.sh` — cần Apple Development signing cho AX permission
