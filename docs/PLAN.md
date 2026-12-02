# PLAN: Desk Buddy — Trợ lý AI điều phối công việc trên desktop (macOS, Swift)

> Tài liệu này dành cho Claude Code (CLI). Hãy đọc hết, rồi làm **lần lượt từng phase**. Hết mỗi phase thì dừng lại cho người dùng test trước khi làm tiếp.

> **Cập nhật 2026-11-27 — sau khi đọc code app sẵn có + kiểm tra dữ liệu Claude Code thật trên máy (bản 2.1.332):**
> Claude Code hiện đại đã tự lo sẵn nhiều thứ plan gốc giả định phải tự dựng. Các quyết định đã chốt với người dùng:
> 1. **App riêng**, dùng lại nguyên khối `StatusMonitor.swift` + `TokenReporter.swift` từ project tham khảo `ClaudeStatus` (`~/projects/personal/xcode-projects/ClaudeStatus`). App đó giữ nguyên, chạy độc lập.
> 2. **Nguồn trạng thái session = `~/.claude/sessions/*.json`** (mỗi file 1 session: `pid`, `sessionId`, `cwd`, `status` busy/idle, `name`, `startedAt`, `updatedAt`, `messagingSocketPath`, `peerFeatures`...). Đây là cơ chế có sẵn của Claude Code — **không cần dựng hệ thống 5-hook ghi vào `~/.deskbuddy/events/`** như plan gốc mô tả ở mục 3.1.
> 3. **Phase 1.5 nhắn tin qua peer socket** (`messagingSocketPath` + `peerFeatures: notify_idle`) của chính Claude Code, **không dùng tmux/iTerm2 send-keys**. Giao thức socket chưa có tài liệu công khai → sẽ dò khi tới Phase 1.5; Phase 1 không đụng tới.
> 4. **Hook là nguồn BỔ SUNG, không phải nguồn chính của "waiting".** _(Cập nhật 2026-11-28 sau khi quan sát payload thật, Claude Code 2.1.332.)_ Hoá ra `sessions/*.json` CÓ phân biệt chờ user: ngoài `busy`/`idle` còn có `status: "waiting"` + `waitingFor` (vd `"input needed"`), và `"shell"` (user chạy lệnh `!`). Nên trạng thái waiting lấy thẳng từ `status` — tự clear khi Claude đổi status, không treo. Hook (`PermissionRequest` + `Notification` matcher `idle_prompt|agent_needs_input`) chỉ còn 2 vai trò hẹp: (a) phân biệt LÝ DO chờ (permission vs input) để hiện đúng bong bóng; (b) bắt tín hiệu chờ-input SỚM hơn khi `status` chưa kịp chuyển (payload `idle_prompt` bắn lúc status vẫn idle/busy). `busy` luôn thắng cờ hook → không bao giờ treo.
>
> Các mô tả bên dưới về hook đầy đủ và tmux giữ lại để tham khảo, nhưng **ưu tiên theo 4 điểm trên**.

## Tiến độ (cập nhật 2026-12-01)

| Phần | Trạng thái |
|---|---|
| Phase 1 (nhân vật + theo dõi session) | Xong |
| Phase 1.5 (nhắn session, bộ não) | Xong |
| Phase 2 (task, nhắc chủ động) | Đang dùng thử; tiêu chí 4.9 chưa tick hết |
| Teams: đọc chat, danh sách chat, lịch | Chạy trên máy thật (đọc 42 tin trong 30 ms, có `weekday`/`date_iso` cho lịch) |
| Teams: ghi phụ đề | Đã ghi được một cuộc họp thật; còn chờ kiểm tra chất lượng transcript (MEETINGS B) |
| Quyền của bộ não | Thẻ Cho phép / Luôn cho phép trong chat, `/restart` |
| Chẩn đoán | `/diag`, Tạo gói chẩn đoán (kèm chat với bot khi tick), log theo nhóm |
| Outlook | Hoãn (mục 5) |

Đợt sửa 2026-12-01 sau khi phát cho đồng nghiệp: vòng lặp xin quyền MCP, phụ đề không có nút ghi, bot hỏi trước khi đọc chat Teams, 26 điểm lệch `DECISIONS.md`, bot sai múi giờ và sai thứ trong tuần. Chi tiết quyết định ở `DECISIONS.md`.

## 0. Bối cảnh & mục tiêu

- Máy: **macOS**, máy công ty. Người dùng có quyền admin.
- Người dùng **đã có sẵn một app Swift** thu thập các phiên Claude Code trên máy (trạng thái, token, chi phí). **Bước đầu tiên: hỏi người dùng đường dẫn tới project đó, đọc kỹ code, rồi quyết định** nên tích hợp Desk Buddy vào app đó (module hoặc target mới) hay làm app riêng dùng lại code. Ưu tiên tái sử dụng: không viết lại thứ app đã làm được.

App chạy nền, hiện ra như **một nhân vật nhỏ trên màn hình**, có các việc:
1. **Điều phối nhiều phiên Claude Code** chạy ở các repo khác nhau: phiên nào đang chạy, đang chờ người dùng, xong hay lỗi.
2. **Đọc Outlook** (email + calendar) bằng chụp cửa sổ + AI vision, không cần Microsoft Graph API.
3. **Dùng AI** (qua proxy Claude của công ty) để tóm tắt, rút ra việc cần làm, soạn brief.

Nguyên tắc:
- **Đơn giản**: thuần Swift + SwiftUI/AppKit. Không server, không mở cổng mạng, hạn chế tối đa dependency.
- **Local-first**: dữ liệu nằm trên máy; gọi mạng chỉ khi tính năng cần, không telemetry.
- **Ít làm phiền**: nhân vật chỉ lên tiếng khi thật sự quan trọng.
- **Chỉ đọc**: không tự gửi email, không tự sửa lịch.

## 1. Tech stack

| Thành phần | Lựa chọn |
|---|---|
| Ngôn ngữ / UI | Swift, SwiftUI (host trong `NSPanel` cho cửa sổ nhân vật) |
| Nhận event Claude Code | Claude Code hooks → ghi file JSON vào thư mục → app theo dõi thư mục (`DispatchSource` / FSEvents) |
| Lưu trữ | Dùng lại cách app hiện tại đang lưu. Nếu chưa có: SwiftData hoặc SQLite (C API sẵn có) |
| Chụp cửa sổ | ScreenCaptureKit (`SCScreenshotManager` + `SCContentFilter(desktopIndependentWindow:)`) |
| Đọc text UI | Accessibility API (`AXUIElement`) |
| AI | Một phiên `claude` headless (stream-json) làm bộ não, dùng cấu hình Claude CLI sẵn có (đã qua **proxy công ty**) + MCP server nhỏ cho các tool điều phối |
| Thông báo hệ thống (phụ) | `UserNotifications` |

## 2. Kiến trúc

```
Claude Code sessions (nhiều repo)
   │
   ├─ ~/.claude/sessions/<pid>.json   (có sẵn: status busy/idle, cwd, name, token key, messagingSocketPath)
   │     └─ Desk Buddy watch thư mục này (DispatchSource + poll), lọc pid còn sống
   │
   └─ hook Notification  →  ghi 1 file JSON vào ~/.deskbuddy/events/   (chỉ để bắt "chờ duyệt quyền")
         └─ Desk Buddy watch thư mục này, đọc xong xoá file
   ▼
Desk Buddy.app (Swift)
   ├─ SessionStore      (gộp sessions/*.json + event hook quyền)
   ├─ OutlookReader     (ScreenCaptureKit / AX → AI → JSON)        [Phase 2]
   ├─ Scheduler         (nhắc họp, brief sáng, follow-up)          [Phase 3]
   ├─ AIClient          (main session headless, proxy công ty)     [Phase 1.5+]
   └─ UI: MascotPanel + Bubble + Panel chi tiết + menu bar item
```

Lý do mỗi event hook ghi thành **một file riêng** (không ghi chung một file `.jsonl`): nhiều phiên Claude có thể bắn hook cùng lúc, ghi chung một file dễ bị lẫn dòng. Một file / event thì không bao giờ xung đột.

> Lưu ý: trạng thái session chính lấy từ `~/.claude/sessions/*.json`, KHÔNG qua hook. Hook chỉ còn một nhiệm vụ hẹp là bắt sự kiện `Notification` (chờ duyệt quyền).

## 3. Phase 1 — Nhân vật + điều phối Claude Code sessions (MVP)

### 3.1 Hook (chỉ `Notification`)

> **Thu hẹp so với plan gốc:** trạng thái session đã lấy từ `~/.claude/sessions/*.json`, nên KHÔNG cài 5 hook. Chỉ cài **một** hook `Notification` để biết phiên nào đang chờ duyệt quyền (sessions.json không phân biệt được). Nếu sau này thấy cần mốc "vừa xong" chính xác hơn `busy→idle`, có thể thêm `Stop`.

Claude Code hỗ trợ hooks, cấu hình trong `~/.claude/settings.json`. Hook nhận JSON qua **stdin** (có `session_id`, `cwd`, `hook_event_name`, `transcript_path`, với `Notification` thì có thêm `message`). **Kiểm tra lại schema hooks trên tài liệu chính thức (https://docs.claude.com) trước khi viết**, vì format có thể đã đổi.

- `deskbuddy-hook`: một shell script nhỏ (hoặc Swift CLI nhỏ đi kèm app):
  ```sh
  #!/bin/sh
  dir="$HOME/.deskbuddy/events"
  mkdir -p "$dir"
  tmp="$dir/.$$.tmp"
  # bọc payload kèm thông tin terminal để Phase 1.5 biết gửi message vào đâu
  { printf '{"tmuxPane":"%s","itermSession":"%s","termProgram":"%s","payload":' \
      "$TMUX_PANE" "$ITERM_SESSION_ID" "$TERM_PROGRAM"
    cat
    printf '}'
  } > "$tmp" && mv "$tmp" "$dir/$(date +%s)-$$.json"
  exit 0
  ```
  (ghi vào file tạm rồi `mv` để app không đọc phải file đang ghi dở; macOS `date` không có `%N`, nên hãy dùng cách khác để lấy timestamp ms, ví dụ `perl -MTime::HiRes=time -e 'printf "%d", time*1000'` hoặc Swift CLI.)
- Script **luôn exit 0, chạy dưới 50ms**, kể cả khi app không chạy (không bao giờ làm chậm hay làm hỏng Claude Code).
- Trong app có nút **Install hook / Uninstall hook**: merge (không ghi đè) đoạn sau vào `~/.claude/settings.json`, **backup trước khi sửa**, chạy hai lần không bị nhân đôi:
  ```json
  {
    "hooks": {
      "Notification": [{ "hooks": [{ "type": "command", "command": "<path>/deskbuddy-hook" }] }]
    }
  }
  ```
- `sessions/*.json` cho token, chi phí, cwd, busy/idle; hook `Notification` cho tín hiệu "chờ duyệt quyền".

### 3.2 Session state machine

Nguồn chính là `~/.claude/sessions/<pid>.json` (field `status`), gộp thêm hook để biết lý do/bắt sớm.

| Tín hiệu | State hiển thị |
|---|---|
| Không có file / pid chết | (ẩn session) |
| `status: "idle"` | `idle` |
| `status: "busy"` | `working` (busy LUÔN thắng cờ hook) |
| `status: "waiting"` (hoặc hook báo chờ, khi status≠busy) | `waitingForUser` — lý do từ hook (`PermissionRequest`→"needs your permission", `idle_prompt`→"waiting for your input") hoặc suy từ `waitingFor`. Tự hết khi status rời waiting/đổi sang busy. |
| `busy` liên tục > 30 phút không đổi `updatedAt` | `stale` |

- Đã BỎ TTL 5 phút đoán mò (bug cũ): waiting giờ tự clear theo `status`, không treo.

- "done" của plan gốc nay map vào `idle` (session xong một lượt sẽ trở lại idle). Nếu cần phân biệt "vừa xong" để chúc mừng, dùng chuyển `busy → idle` làm mốc.
- Desk Buddy **tự loại chính mình** (và process `claude -p` main session của nó) khỏi danh sách bằng `sessionId` / `pid`.
- Tên hiển thị: ưu tiên field `name` trong sessions.json (Claude Code tự đặt, ví dụ `cotlet-32`); fallback tên git root của `cwd`.

### 3.3 Cửa sổ nhân vật
- `NSPanel` với: `styleMask: [.borderless, .nonactivatingPanel]`, `level = .floating`, `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`. Nội dung là SwiftUI view (`NSHostingView`).
- Kích thước khoảng 140×140, kéo thả được (`isMovableByWindowBackground = true`), nhớ vị trí.
- Không cướp focus của app đang dùng (nonactivating).
- Trạng thái animation: `idle`, `working`, `attention`, `happy`, `error`. MVP dùng hình vẽ đơn giản bằng SwiftUI (khối tròn có mắt, đổi màu và nhún nhảy theo trạng thái). Người dùng sẽ thay art sau.
- Speech bubble tự ẩn sau 6 giây, hover vào thì giữ lại.
- Click nhân vật → mở/đóng panel chi tiết (popover hoặc cửa sổ nhỏ cạnh nhân vật).
- Menu bar item: Show/Hide nhân vật, Do Not Disturb, Settings, Quit.

### 3.4 Hành vi
- Session chuyển sang `waitingForUser` → `attention` + bubble: *"repo-b đang chờ bạn duyệt"*.
- Session `done` → `happy` + bubble *"repo-a xong rồi (12 phút)"*.
- Nhiều thông báo dồn lại → gom thành một bubble: *"2 phiên đang chờ, 1 phiên xong"*.
- Bật Do Not Disturb → chỉ đổi animation, không hiện bubble.

### 3.5 Panel (tối giản)
Người dùng **không cần xem nội dung session** trong app, vì họ tự chuyển qua lại giữa các terminal. Panel chỉ cần một danh sách gọn: repo, branch, state, message cuối. Danh sách này để người dùng (và AI điều phối ở Phase 1.5) biết đang có những session nào. Không làm phần xem diff hay xem transcript.

### 3.6 Tiêu chí xong Phase 1
- [x] Mở 3 phiên Claude Code ở 3 repo → panel hiện đủ, state đúng realtime.
- [x] Phiên hỏi quyền → nhân vật báo trong vòng 2 giây.
- [x] Tắt app → Claude Code vẫn chạy bình thường, không lỗi, không chậm.
- [x] Install hooks hai lần không bị nhân đôi; uninstall trả về như cũ.

## 3.7 Phase 1.5 — Điều phối: gửi message vào session và nhận câu trả lời

Mục tiêu: người dùng chat với nhân vật, ví dụ *"Bảo web-app chạy lại test rồi báo kết quả"*. Nhân vật **gửi message vào đúng phiên Claude Code đang mở** của repo đó, chờ phiên trả lời xong, rồi tóm tắt lại cho người dùng. Người dùng vẫn thấy toàn bộ cuộc trao đổi trong terminal của phiên đó như bình thường.

### Cách gửi message — qua CLI `claude` (cách chính)

> **Cập nhật 2026-11-28 (đã dò thực tế, Claude Code 2.1.332):** KHÔNG cần reverse-engineer framing byte của peer socket — CLI `claude` đã bọc sẵn mọi thứ. Giao tiếp phiên↔phiên đã chạy ngon qua tool `SendMessage` built-in (bộ não đang dùng) và bộ lệnh `claude` dưới đây. Hướng "dò protocol UDS" ở bản plan cũ bị bỏ (xâm lấn, thừa); tmux send-keys cũng bỏ.

Mỗi phiên vẫn lắng nghe trên UDS `messagingSocketPath` (`/tmp/cc-socks/<pid>.sock`), nhưng app/bộ não không nói trực tiếp với socket — dùng CLI:

| Việc | Lệnh |
|---|---|
| Liệt kê phiên + trạng thái (JSON) | `claude agents --json` → mảng `{pid, sessionId, id?, cwd, kind, name, status, state?}` |
| Tạo phiên nền chạy một việc | `claude --bg "<prompt>"` → in id ngắn (vd `dd052996`); id tự quản, `--session-id` bị bỏ qua |
| Xem / dừng / xoá phiên nền | `claude logs <id>` · `claude stop <id>` · `claude rm <id>` |
| Nhắn vào phiên đang mở | bộ não (một tiến trình `claude -p`) gọi tool `SendMessage` (đã chạy: gửi tới phiên theo tên, nhận reply, dùng `notify_when_idle`) |

- Phiên `--bg` vẫn có `messagingSocketPath` + `peerFeatures: notify_idle, reply_across_default_dirs, artifact_yield` → nhận được `SendMessage` như phiên interactive.
- Lưu ý trust: `claude --bg` trong thư mục chưa "trusted" sẽ từ chối ("Workspace not trusted"); chạy cần ở dir đã tin.

### Cách nhận câu trả lời
- Qua `SendMessage` + `notify_when_idle` (reply tự về khung chat của bộ não) — đã hoạt động.
- Hoặc watch `status` trong `sessions/<pid>.json` / `claude agents --json` (`status: busy→idle`, hoặc `state: done` cho phiên bg).
- Đọc `transcript_path` (JSONL) của đúng `session_id`, lấy **message assistant cuối** sau thời điểm gửi (TranscriptLoader đã có sẵn).
- Nếu trong lúc chờ phiên chuyển `waiting` (hỏi quyền / chờ input) → báo người dùng, **không tự duyệt**.

### Quy tắc an toàn (bắt buộc)
- **Chỉ gửi khi session ở state `idle` hoặc `done`.** Không bao giờ gửi khi đang `working` hoặc `waitingForUser`, vì phím gõ vào có thể vô tình trả lời một prompt xin quyền.
- Mặc định **hiện message sắp gửi và tên repo đích, người dùng bấm Gửi** mới gửi. Có setting để bỏ bước xác nhận này.
- Ghi log mọi message đã gửi (thời gian, repo, nội dung).

### Bộ não của nhân vật = một phiên Claude Code thực thụ
Nhân vật **không phải** chatbot nhỏ chỉ biết điều phối. Nó là **một phiên Claude Code đầy đủ** (gọi là *main session*), làm được mọi việc như Claude CLI bình thường (đọc/ghi file, chạy lệnh, tra cứu, viết code...), và có **thêm** các tool để quản lý các session khác.

- App Swift chạy main session ở chế độ headless:
  `claude -p --input-format stream-json --output-format stream-json --verbose`
  trong thư mục làm việc riêng `~/.deskbuddy/workspace/` (có `CLAUDE.md` riêng mô tả vai trò trợ lý). Giữ process sống để chat nhiều lượt, lưu `session_id` để `--resume` khi mở lại app. Kiểm tra lại các flag này bằng `claude --help` và tài liệu chính thức.
- **Dùng luôn cấu hình Claude CLI hiện có của người dùng** (đã trỏ qua proxy công ty). Không cần AIClient riêng, không cần lưu key riêng.
- Các tool điều phối được cung cấp qua **một MCP server nhỏ** (stdio) đi kèm app, đăng ký cho main session bằng `--mcp-config`. MCP server đọc dữ liệu từ app (qua file trong `~/.deskbuddy/`):
  - `list_sessions()` → repo, branch, state
  - `send_to_session(repo, message)` → gửi theo quy tắc an toàn ở trên, chờ và trả về câu trả lời của session
  - `get_last_reply(repo)`
  - `session_report(since)` → tổng hợp hoạt động các session (dùng cho báo cáo cuối ngày)
  - (Phase 2) `today_calendar()`, `recent_emails()`, `email_body(id)`
- Main session tự quyết định khi nào gọi tool nào. Ví dụ *"hỏi cả api-server và web-app đang dùng version nào của lib X rồi so sánh"* → gọi `send_to_session` cho hai repo, chờ đủ, rồi tổng hợp.
- Main session **tự loại mình ra** khỏi `list_sessions` (lọc theo `session_id`).
- Quyền: dùng `--permission-mode` / `--allowedTools` cho main session. Khi nó cần xin quyền, hiện thẻ Allow/Deny ngay trong khung chat của nhân vật (dùng `--permission-prompt-tool` trỏ vào một tool của MCP server ở trên, tool này hỏi người dùng qua UI).

### Đính kèm vào chat GUI (input)
Khung chat của nhân vật nhận đính kèm để brain xử lý:
- **Ảnh:** nút `+` hoặc drag vào vùng chat GUI → thumbnail (đã làm). Drag thẳng vào ô input → chèn string đường dẫn (đã làm).
- **File bất kỳ — KHÔNG giới hạn extension:** cho attach mọi loại file (pdf, code, doc, csv, log...). App truyền **đường dẫn** file cho brain (brain tự `Read`), không encode nội dung vào message. Không chặn theo đuôi file. Nhiều file → nhiều chip/đường dẫn.
- Chip ảnh và chip file hiển thị phân biệt (thumbnail cho ảnh, icon + tên cho file).

### Tiêu chí xong Phase 1.5
- [x] Gửi message từ chat của nhân vật → hiện đúng trong terminal của session đích.
- [x] Session trả lời xong → nhân vật tóm tắt lại trong khung chat.
- [x] Session đang bận hoặc đang xin quyền → nhân vật từ chối gửi và nói rõ lý do.

## 4. Phase 2 — Task tracker + Nhắc chủ động (proactive)

> **Thay thế cho Outlook (2026-11-28).** Đọc Outlook bằng screenshot/vision hay kẹt, lợi ích/công sức không xứng ở giai đoạn này → hoãn, chuyển xuống Phase 5 (cũ). Giá trị trợ lý thực tế hơn nằm ở: nhớ việc giùm người dùng và **chủ động** nhắc. Phần này không cần tích hợp ngoài, chỉ dùng dữ liệu app đã có + một scheduler chạy ngầm.

### 4.1 Vì sao cần app chạy ngầm
Main session (brain, `BrainSession.swift`) là một process `claude -p` **chỉ phản ứng khi app ghi vào stdin** (`BrainSession.send`). Nó không tự thức dậy. Proactive = app Swift làm "đồng hồ báo thức": một scheduler tick định kỳ, tới điều kiện thì (tuỳ loại) tự dựng câu nhắc **hoặc** đánh thức brain. App đã có sẵn 2 poller hạ tầng (`StatusMonitor`, `PermissionWatcher`) dùng `DispatchSourceTimer` — scheduler mới theo đúng pattern đó.

### 4.2 Hai tầng nhắc (quyết định token nằm ở đây)
Nguyên tắc cốt lõi: **đa số lời nhắc KHÔNG gọi AI.**

- **Tầng app (0 token)** — app tự đọc rule trong task store, tự dựng câu theo template, hiện thẳng bong bóng. Dùng cho: tới/gần deadline, focus timer, nhắc nghỉ, session Claude kẹt `waiting` quá lâu. Y hệt cách Phase 1 đã dựng bong bóng trạng thái session mà không tốn token.
- **Tầng brain (tốn token, vài lần/ngày)** — chỉ dùng khi cần tổng hợp/suy luận: morning brief, gom+ưu tiên nhiều việc thành một câu khôn, draft standup. Đi qua **brain chính** (xem 4.5), không phải session rời.

### 4.3 Task store (nền tảng)
- ~~Lưu JSON tại `~/.deskbuddy/tasks.json`~~ **Đổi 2026-12-01:** task nằm ở bảng `tasks` trong `~/.deskbuddy/inbox.db` (app và MCP ghi từng hàng, không ghi đè nhau; `tasks.json` cũ được nhập một lần). Xem DECISIONS §2. `~/.deskbuddy/` không nằm trong thư mục sync cloud.
- Mỗi task: `{ id, title, note, deadline?, priority, kind: task|project|incident, status, progressLog[], reminderRule, lastNudgedAt?, createdAt }`.
  - `reminderRule`: khi nào nhắc + nhắc kiểu gì (vd `{ offsets: ["-1h","-15m"], template: "...", needsBrain: false }`). `needsBrain=false` → tầng app dựng câu; `true` → đánh thức brain.
  - `recurrence?`: lịch lặp (xem 4.3a). Null = task một lần.
- **Add qua brain + tool, không phải form.** Người dùng chat "nhắc tôi gửi báo cáo 5h chiều mai" → brain chính gọi tool MCP `add_task` → ghi tasks.json kèm rule. Tốn token một lần, ngay lúc đang chat sẵn.
- Tool MCP cho brain: `add_task`, `list_tasks`, `update_task`, `log_progress`, `complete_task`, `delete_task`, `read_ledger`.

### 4.3a Task lặp lại (recurring) — quan trọng, công việc thật dùng nhiều
Công việc thật đầy task lặp (standup mỗi sáng, báo cáo mỗi thứ 6, review cuối sprint, ăn trưa 12h...). Recurring là phần CỐT LÕI của task store, không phải add-on.

- **Field `recurrence`** trên task: mô tả lịch lặp. Hỗ trợ tối thiểu:
  - `daily` (mỗi ngày lúc giờ X), `weekly` (thứ mấy trong tuần + giờ), `monthly` (ngày mấy), và `weekdays` (thứ 2–6) vì rất hay dùng cho việc công sở.
  - `interval` — nhắc theo khoảng thời gian ngắn, dùng cho nhắc-nhanh trong ngày (uống nước, nghỉ mắt...): `{ freq: "interval", every: 2, unit: "minutes"|"hours" }`. Tùy chọn `maxOccurrences: N` để tự dừng sau N lần (vd test 5 lần rồi thôi); không có `maxOccurrences` hoặc `maxOccurrences: 0` → lặp mãi tới khi người dùng huỷ.
  - Lưu dạng gọn, vd `{ freq: "daily", at: "12:00" }` / `{ freq: "weekly", days: ["fri"], at: "17:00" }` / `{ freq: "interval", every: 30, unit: "minutes", maxOccurrences: 8 }`. Giờ theo **local timezone của user** (xem lại bài học timezone: lưu có offset hoặc hiểu là local, đừng ép UTC).
- **Cơ chế "mốc kế tiếp" (next occurrence):** task recurring KHÔNG tạo sẵn 365 bản. Mỗi task recurring giữ **một `nextFireAt`** (mốc sắp tới). ReminderScheduler tới `nextFireAt` thì: (1) bắn nhắc, (2) **tính `nextFireAt` kế tiếp** từ `recurrence` rồi ghi lại. Vậy một task lặp mãi mà file chỉ giữ một dòng.
- **Hoàn thành một lần lặp:** bấm ✓ cho lần hôm nay → ghi ledger "đã làm occurrence ngày X" NHƯNG task vẫn active với `nextFireAt` của ngày mai. Khác task một lần (✓ là xong hẳn). Skip một occurrence cũng chỉ bỏ lần đó, không huỷ cả chuỗi.
- **Dừng hẳn task recurring:** cần hành động riêng ("huỷ nhắc ăn trưa") → `update_task` set `recurrence=null` + đóng, hoặc `delete_task`.
- **Brain hiểu ngôn ngữ lặp:** "mỗi sáng", "thứ 6 hằng tuần", "ngày 1 mỗi tháng" → brain quy ra `recurrence` rồi `add_task`. Đây là việc của brain, không phải app.

### 4.4 Scheduler (trái tim proactive)
- `ReminderScheduler` — `DispatchSourceTimer` tick ~60s. **Tick chỉ là code Swift đọc JSON + so deadline → 0 token.** Chỉ khi thật sự có điều kiện mới sinh nhắc.
- Điều kiện đánh giá mỗi tick:
  - Task tới/gần deadline theo `reminderRule.offsets`.
  - Project lớn / incident chưa cập nhật tiến độ trong N giờ → nhắc cập nhật.
  - Cuối ngày (vd 17h30) → wrap-up + nhắc cập nhật tiến độ (tầng brain).
  - Session Claude `waiting` quá lâu mà người dùng quên (dữ liệu từ `StatusMonitor`).
- **Chống spam (ở Swift, không ở AI):**
  - `lastNudgedAt` mỗi task: không nhắc lại trong X phút.
  - Trần toàn cục: tối đa N lần nhắc/giờ.
  - Tôn trọng Do Not Disturb (đã có Phase 1): DND → chỉ đổi animation, không bong bóng.
  - Nhiều nhắc dồn trong một tick → gom thành **một** bong bóng.

### 4.5 Nhắc cần-AI đi qua brain chính (không tạo session rời)
- Khi `needsBrain=true` hoặc brief/standup: scheduler gọi `BrainSession.send(...)` với **context tối giản** (vd `"[nhắc] task X hạn 17h, giờ 16h45, nói với người dùng"`). Brain tự soạn + tự phát → message vào **cả UI lẫn transcript** của brain.
- Lý do chọn brain chính (không spawn `claude -p` one-shot rời): **một nguồn sự thật**. Message nằm trong lịch sử brain → mở chat GUI thấy liền mạch, người dùng reply được ("ừ gửi rồi" / "hoãn 30p") và brain hiểu ngữ cảnh. One-shot rời sẽ sinh ra message mà brain chính không biết → mở chat ra brain ngơ ngác khi bị reply.
- One-shot/model rẻ (Haiku) **tạm chưa làm** — chỉ cân nhắc sau nếu đo thấy nhắc dày và token brain quá cao. Đừng tối ưu sớm.

### 4.5a Vòng đời task & xử lý quá hạn
Quy tắc hai tầng áp cho cả vòng đời: **hành động xác định = nút = 0 token; ngôn ngữ tự do = chat = brain.**

- **Nút ngay trên bong bóng nhắc (0 token):** `[Đã xong]` và `[Skip]`. Nhấn → app tự cập nhật `tasks.json` + ghi ledger, KHÔNG gọi brain. Dùng cho ~90% trường hợp "ừ xong / thôi bỏ". Lý do không cần brain: đây là hành động xác định, app biết chính xác set field nào.
- **Nút cũng xuất hiện trong khung chat (không chỉ bong bóng):** khi chat GUI đang mở, lời nhắc hiện trong chat phải kèm **2 nút icon gọn** — ✓ (đã làm → `done`) và ✕ (hủy → `skipped`). Cùng cơ chế 0-token như nút bong bóng (app cập nhật trực tiếp). Lý do: lúc chat mở, đó là chỗ người dùng đang nhìn, không nên bắt họ tìm bong bóng.
- **Deadline mới / ghi chú tiến độ → click vào chat (có thể tốn token):** "dời sang thứ 6", "xong 70% còn phần test". Cần brain vì phải *hiểu* ngôn ngữ tự do ("thứ 6" là ngày nào, "70%") → gọi `update_task` / `log_progress`. Đổi lịch KHÔNG có nút — luôn qua chat.
- **Brain KHÔNG tự đóng task thay người dùng.** Chỉ task nhắc-hành-động nhẹ (uống nước, nghỉ mắt, nghỉ giải lao) thì nhắc xong tự `complete` được, vì chúng là nhắc một lần. Task công việc thật (gửi báo cáo, fix bug...) → brain chỉ nhắc, PHẢI chờ người dùng xác nhận bằng nút (✓/✕) hoặc nói trong chat. Không được tự suy diễn là đã xong.
- **Trạng thái task:** `active` → `done` (đã xong) / `skipped` (bỏ qua) / đổi `deadline` (về lại active, reset `lastNudgedAt` theo mốc mới).
- **Complete/skip KHÔNG xóa ngay — phương án B (đã chốt):** bấm ✓/✕ chỉ đổi `status` thành `done`/`skipped`, task **vẫn nằm trong `tasks.json` tới hết ngày** (cho phép xem "hôm nay đã xong gì" + lỡ tay còn sửa được). **Tới wrap-up cuối ngày** mới gom hết task `done`/`skipped` → ghi sang `ledger.jsonl` → `delete_task` khỏi `tasks.json`. Nhờ vậy file không phình mà vẫn giữ lịch sử, và ranh giới dọn trùng với mốc compact (4.6).
- **`delete_task(id)` dùng khi nào:** (a) wrap-up cuối ngày dọn task done/skipped (ghi ledger TRƯỚC khi delete); (b) xóa task tạo nhầm/rác (không cần ledger). Brain tự quyết có ghi ledger trước khi gọi delete.
- **Task quá hạn mà người dùng KHÔNG bấm gì → nhắc lại giãn dần (phương án A):** chu kỳ giãn dần (vd 1h → 3h → sáng/khi-mở-máy hôm sau), KHÔNG nhắc đều đặn. Vẫn chịu trần số lần nhắc/ngày cho mỗi task (vài lần, không spam).

### 4.5c Nguồn sự thật task & quan hệ với cleanup chat
Nguyên tắc nền: **`tasks.json` + ReminderScheduler là nguồn sự thật, SỐNG ĐỘC LẬP với chat log.** Việc theo dõi task quá hạn KHÔNG được phụ thuộc trí nhớ của brain hay việc người dùng phải nhớ hỏi.

- **App = người gác cổng, không bao giờ quên.** ReminderScheduler đọc `tasks.json` mỗi tick, không phụ thuộc chat. Task quá hạn → cứ nhắc lại giãn dần (4.5a/A) tới khi `status` đổi. Đây là tầng đảm bảo chính: dù chat đã bị cleanup/compact, task vẫn được theo dõi vì nó nằm ở file.
- **Brain = người đối thoại, ĐƯỢC PHÉP quên.** Brain KHÔNG tự nhớ task nào quá hạn — khi cần thì gọi `list_tasks` đọc thẳng từ file (tool, không phải trí nhớ). Nhờ vậy cleanup chat làm brain mất ngữ cảnh hội thoại nhưng KHÔNG mất task.
- **Ai nhắc người dùng đóng task quá hạn (user KHÔNG phải chủ động hỏi):**
  1. App tự nhắc giãn dần (0 token) — tầng chính.
  2. Brain chủ động tại mốc tự nhiên (morning brief / wrap-up): gọi `list_tasks`, thấy task quá hạn chưa đóng → hỏi "mấy task này xong chưa?". Chủ động từ brain, không đợi user hỏi.
- **Cleanup/load chat cũ KHÔNG đụng `tasks.json`.** Hai thứ tách rời: cleanup chat chỉ dọn hội thoại. Khi load lại (sau cleanup/mở lại app), brain KHÔNG khôi phục task từ chat cũ — luôn `list_tasks` lấy trạng thái hiện tại từ file trước khi vào việc. Chat cũ chỉ để người dùng xem lại lịch sử trò chuyện.

### 4.5b Trigger cho tổng hợp cần-brain (brief, wrap-up)
Không dùng một giờ cố định cho mọi thứ — chọn trigger theo bản chात từng việc:

- **Morning brief = sự kiện "mở máy / hoạt động lần đầu trong ngày", KHÔNG theo giờ cứng.** Người dùng có thể bắt đầu làm lúc sáng, trưa hay chiều → brief vào lần đầu tương tác trong ngày, bất kể mấy giờ. Cần cờ "đã brief ngày YYYY-MM-DD chưa" (lưu ngày brief cuối) để mở/đóng máy nhiều lần không brief lại. **Chỉ brief nếu có việc** (task/ deadline/ session dở); không có gì thì im.
- **End-of-day wrap-up ≈ 17h30–18h, nhưng học dần "giờ sống" của người dùng.** Mặc định quanh 17h30–18h và chỉ bắn khi người dùng còn active (không bắn lúc máy đã ngủ). Theo thời gian, ghi vào ledger mỗi ngày: giờ mở máy đầu ngày + giờ hoạt động cuối cùng (lần cuối gõ chat / session busy / máy còn thức). Lấy trung bình vài ngày gần nhất → dời wrap-up về sát giờ-về-thường-lệ, và bám activity thực (máy sắp ngủ / lâu không tương tác) thay vì giờ máy móc. **Tiến hoá:** mấy ngày đầu dùng mặc định, tích luỹ ~1 tuần ledger rồi mới tự điều chỉnh (tránh đoán sai sớm).
- **Trigger theo điều kiện tích luỹ (trong ngày):** nhiều task quá hạn dồn → gom một brief "mấy việc đang trễ"; vài session Claude cùng xong → "mấy repo xong rồi, xem qua không?". Không theo đồng hồ.
- Mọi trigger brain đều đi qua cùng **throttle + DND + cờ "đã làm hôm nay chưa"** → nhiều nguồn kích hoạt cũng không bắn trùng.

### 4.6 Giữ context brain sạch bằng ledger + clear đầu ngày
Vì nhắc cần-AI resume brain chính, phải giữ lịch sử chat **ngắn** để mỗi lần resume không đắt. Mô hình: **nhớ qua ledger khi cần, KHÔNG giữ chat log cũ.**

- **Ledger là trí nhớ dài hạn DUY NHẤT; chat log chỉ là bộ nhớ ngắn hạn, bỏ được.** Task hiện tại ở `tasks.json`; `~/.deskbuddy/ledger.jsonl` giữ sự kiện/ quyết định đáng nhớ (cam kết, incident, nhắc đã bắn + phản hồi, giờ mở máy/ giờ về). Brain KHÔNG "thấy" quá khứ qua chat — mà **tra cứu** qua `read_ledger(filter)` + `list_tasks` khi cần.
- **Hệ quả: ledger phải đủ GIÀU để tra cứu có nghĩa.** Vì là nguồn nhớ duy nhất, lúc ghi phải đủ ngữ cảnh — không chỉ "task done" mà "task X done ~17h trong lúc làm Y". Ghi sơ sài → sau tra ra vô dụng.
- **Quy tắc vàng:** ghi ledger **ngay lúc sự kiện xảy ra**, không đợi. Nhờ vậy clear chat gần như không mất gì — ledger đã đầy đủ.
- **Cơ chế clear = B (tự quản) có hỗ trợ từ A (auto-compact):**
  - **Trong ngày:** để **auto-compact sẵn của Claude Code** lo van an toàn chống tràn context. Không đụng tay.
  - **Đầu ngày (lần mở máy / tương tác đầu tiên trong ngày):** **clear chat có kiểm soát** → brain bắt đầu phiên SẠCH → `read_ledger` + `list_tasks` lấy context hôm qua → dựng **morning brief**. Một mốc làm cả hai việc (clear + brief), khớp với trigger brief ở 4.5b.
- **Vì sao đầu ngày, KHÔNG phải cuối ngày:** cuối ngày clear rủi ro (việc còn dở, máy sắp ngủ, tối có thể quay lại làm thêm, wrap-up có thể chưa chạy kịp). Qua đêm là ranh giới ngày tự nhiên — hôm qua đã khép hẳn; sáng mở máy clear rồi brief là sạch nhất.
- **Điều kiện an toàn trước khi clear:** quét nhanh phiên cũ (hôm qua) xem có sự kiện nào CHƯA kịp vào ledger (lỡ tối qua máy tắt đột ngột, wrap-up không chạy) → ghi nốt rồi mới clear. Đảm bảo clear không bao giờ mất dữ liệu.
- Ngày mới brain **không cần nhớ hôm qua sẵn trong đầu** — chỉ cần biết đường tra (ledger + tasks). Đúng tinh thần "nhớ khi cần".
  - Clear đầu ngày: bỏ TOÀN BỘ chat hôm trước (sau khi đã chắt ledger). Không cố giữ lượt cũ — cần gì tra ledger.
  - Auto-compact trong ngày (van an toàn): giữ vài lượt gần nhất, bỏ chit-chat đã xong + output tool dài (giữ kết luận, bỏ raw).

### 4.7 Hiển thị & log token
- Lời nhắc (dù tầng app hay tầng brain) hiện ra như một `ChatMessage role=assistant` trong `AppModel.chat` → bong bóng + nằm trong lịch sử chat. Người dùng không cần biết (và không cần biết) nó sinh từ tầng nào.
- **Log token riêng cho proactive (bắt buộc từ đầu):** mỗi lần tầng brain chạy, ghi một dòng `~/.deskbuddy/usage.jsonl`: `{ ts, scenario: "reminder|brief|standup", model, inputTokens, outputTokens }` (lấy từ event `result` của stream-json). Panel hiện một dòng nhỏ: *"Hôm nay: nhắc 8 lần, ~1.2k token"* để thấy proactive có ngốn token lén không.

### 4.8 Focus / wellbeing (nhẹ, độc lập — làm sau cùng)
- `FocusTimer` — Pomodoro: bật focus → nhân vật "ngủ"/im; hết phiên → nhắc nghỉ. Hoàn toàn tầng app, 0 token.
- Dùng lại dữ liệu đã có: foreground/busy liên tục quá lâu → nhắc uống nước, nghỉ mắt.

### 4.9 Tiêu chí xong Phase 2
- [ ] "nhắc tôi X lúc 15h" (chat với nhân vật) → brain gọi `add_task`, đúng 15h nhân vật nhắc.
- [ ] Nhắc deadline thường → tầng app dựng câu, **không tốn token** (kiểm bằng usage.jsonl không tăng).
- [ ] Task quá hạn chưa xong → nhắc giãn dần (A), có throttle, không spam.
- [ ] Bong bóng nhắc có nút `[Đã xong]` / `[Skip]` → nhấn cập nhật task + ghi ledger, **0 token** (usage.jsonl không tăng).
- [ ] Báo deadline mới / tiến độ qua chat → brain gọi `update_task`/`log_progress`, nhắc theo mốc mới.
- [ ] Morning brief → bắn vào **lần tương tác đầu trong ngày** (bất kể giờ), chỉ khi có việc, không brief lại trong ngày.
- [ ] Morning brief / standup → đi qua brain chính, message nằm trong lịch sử chat, reply được và brain hiểu ngữ cảnh.
- [ ] Wrap-up bắn quanh 17h30–18h khi còn active; ledger ghi giờ mở máy đầu ngày + giờ hoạt động cuối (nền cho "học giờ sống").
- [ ] Bật focus 25 phút → hết giờ nhắc nghỉ.
- [ ] Nhiều nhắc cùng lúc → gom một bong bóng. Do Not Disturb → im hoàn toàn.
- [ ] Ledger ghi đúng lúc sự kiện xảy ra; sau compact brain vẫn trả lời đúng về task/ incident cũ (qua `read_ledger`).
- [ ] Panel hiện số lần nhắc + token proactive trong ngày.

## 5. Phase 2 cũ (HOÃN) — Đọc Outlook

> Hoãn 2026-11-28, xem lý do ở đầu Phase 2. Giữ lại mô tả để sau quay lại.

### 5.1 Nguyên tắc
- **Chỉ đọc.** Không click, không gõ phím vào Outlook trong chế độ tự động.
- Chỉ lưu metadata (subject, sender, thời gian, snippet ≤ 500 ký tự). Ảnh chụp lưu tạm trong `~/.deskbuddy/cache/`, xoá ngay sau khi parse.
- `~/.deskbuddy/` **không được** nằm trong thư mục đồng bộ cloud (iCloud, Dropbox...).

### 5.2 Cách 1 — Screenshot + vision (cách chính)
- Tìm cửa sổ Outlook qua `SCShareableContent` (bundle id `com.microsoft.Outlook`). Chụp **đúng cửa sổ đó**, không chụp toàn màn hình. Cửa sổ bị che vẫn chụp được.
- Cần quyền **Screen Recording**: lần đầu chạy thì hướng dẫn người dùng bật trong System Settings.
- Gửi ảnh lên Claude qua proxy với prompt yêu cầu trả **JSON đúng schema**:
  ```swift
  struct MailMeta: Codable { let subject, sender, receivedAt, snippet: String; let unread: Bool? }
  struct CalEvent: Codable { let title, start, end: String; let location, organizer, joinLink: String? }
  ```
  Decode bằng `JSONDecoder`, lỗi thì retry 1 lần.
- **So sánh hash ảnh với lần chụp trước**: không đổi thì không gọi AI.
- Tần suất: calendar 15 phút/lần, inbox 5 phút/lần (chỉ gọi AI khi ảnh đổi), cộng nút "Sync now".
- Người dùng cần để Outlook mở sẵn ở view tương ứng. Nếu chỉ có một cửa sổ Outlook thì hướng dẫn mở thêm cửa sổ thứ hai (một cho Calendar, một cho Mail).

### 5.3 Cách 2 — Accessibility API (thử song song)
- `AXUIElementCreateApplication(pid)`, duyệt cây UI để đọc text của danh sách mail / calendar. Cần quyền **Accessibility**.
- Nếu đọc ổn định thì dùng làm nguồn chính (nhanh, chính xác, không tốn token), còn screenshot giữ lại làm fallback.

### 5.4 Hành vi
- Còn 10 phút là tới cuộc họp → bubble *"10' nữa họp 'Sprint review' — có link Teams"* + nút mở link.
- Email mới từ người trong danh sách VIP hoặc có từ khoá gấp → `attention`.

### 5.5 Tiêu chí xong (Outlook — khi quay lại)
- [ ] Tab "Hôm nay" hiện đúng lịch như Outlook.
- [ ] Nhắc họp đúng giờ.
- [ ] Tab "Inbox" hiện các email gần nhất.
- [ ] Outlook đang đóng → không crash, hiện "Outlook chưa mở".

## 6. Phase 3 — Lớp AI nâng cao

> Phần nào phụ thuộc dữ liệu Outlook (rút action item từ email, meeting prep, follow-up) chỉ làm được sau khi Phase 2 cũ (Outlook, mục 5) được mở lại. Các tính năng không phụ thuộc Outlook — morning brief (phần session Claude), end-of-day standup — đã phần lớn thuộc Phase 2 mới (task + ledger + scheduler).

### 6.1 Dùng main session cho mọi việc AI
- Mọi tính năng dưới đây do **main session** (xem Phase 1.5) thực hiện: app chỉ cần gửi prompt đúng lúc (theo lịch) hoặc người dùng tự hỏi trong chat.
- Riêng việc đọc ảnh chụp Outlook (mục 5) cũng có thể giao cho main session (đưa đường dẫn ảnh cho nó đọc), hoặc gọi một lệnh `claude -p` riêng chỉ để parse ảnh, để không làm rối lịch sử chat.
- Không log nội dung email. Có tuỳ chọn che số điện thoại, số tài khoản... trước khi gửi.

### 6.2 Tính năng (làm theo thứ tự ưu tiên)
1. **Morning brief** (lần mở máy đầu tiên trong ngày, hoặc 8:30): lịch hôm nay, email cần trả lời, session Claude còn dở. _(Phần session Claude + task làm được ngay ở Phase 2 mới; phần email chờ Outlook.)_
2. **Rút action item từ email**: `{needsReply, deadline, actionItems[]}` → đưa vào task store. _(Chờ Outlook.)_
3. **Meeting prep**: 15 phút trước họp, tóm tắt email liên quan. _(Chờ Outlook.)_
4. **Follow-up**: email đã gửi chưa có phản hồi sau N ngày → nhắc. _(Chờ Outlook.)_
5. **End-of-day log**: tổng hợp session Claude trong ngày + `git log --since=midnight` các repo đó → bản nháp standup. _(Làm được ngay, gắn với wrap-up cuối ngày ở Phase 2 mới 4.4/4.6.)_
6. **Chat với nhân vật**: đã có từ Phase 1.5 (main session). Ở phase này chỉ cần bổ sung tool dữ liệu Outlook để hỏi được kiểu *"Chiều nay tôi rảnh lúc nào?"*. _(Chờ Outlook.)_

### 6.3 Tiêu chí xong Phase 3
- [ ] Brief gọn trong khoảng một màn hình, đúng dữ liệu.
- [ ] Proxy lỗi → app vẫn chạy, chỉ báo nhẹ.

## 7. Phase 4 — Mở rộng (chưa làm)
- **Hành vi pet có hồn** (đi dạo, ngáp nhắc nghỉ, ăn mừng merge/push, mang giấy về, streak/level, phụ kiện theo giờ) → tài liệu riêng: [BEHAVIORS.md](BEHAVIORS.md). Phụ thuộc Phase 1 + 1.5; phần phụ kiện-sắp-họp cần Phase 2 (Outlook, đang hoãn).
- Gợi ý giao task tiếp theo khi một session xong.
- Đọc Teams bằng cùng cơ chế như Outlook.
- Push-to-talk (Speech framework, chạy on-device).
- Nhiều skin nhân vật.

## 8. Yêu cầu chung
- Hết mỗi phase thì dừng, tóm tắt những gì đã làm và cách test.
- **Không analytics, không crash reporting, không auto-updater, không tải asset từ mạng**; tính năng cần mạng thì được gọi (DECISIONS mục 2, cập nhật 2026-12-02). `NoNetworkTests` chặn SDK telemetry/auto-update.
- Hạn chế package Swift bên thứ ba. Nếu cần dùng thì nêu lý do cho người dùng trước.
- Unit test cho: state machine, merge `settings.json`, decode JSON từ AI.
- README: build, cấp quyền (Screen Recording, Accessibility), install/uninstall hooks.
